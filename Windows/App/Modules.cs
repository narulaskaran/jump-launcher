using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace Jump;

internal sealed partial class Modules : IDisposable
{
    private static readonly string Root = Path.Combine(Program.Data, "History");
    private readonly bool preview;
    private bool simulatedClipboard;
    private readonly bool customScripts;
    private readonly string Scripts = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config", "jump", "scripts");
    private const string Preference = @"Software\Jump\Launcher";
    private readonly Action refresh;
    private readonly DispatcherTimer expiry = new();
    private readonly DispatcherTimer retention = new() { Interval = TimeSpan.FromHours(1) };
    private HwndSource? listener;
    private bool awake;
    private DateTime? until;
    private Tray? tray;
    private string? clipboardError;
    private readonly List<(string File, string Preview, bool Image)> history = [];

    public Modules(Action refresh, bool preview = false, string? scriptDirectory = null)
    {
        this.refresh = refresh;
        this.preview = preview;
        customScripts = scriptDirectory != null;
        if (scriptDirectory != null) Scripts = Path.GetFullPath(scriptDirectory);
        expiry.Tick += (_, _) => SetAwake(false);
        retention.Tick += (_, _) => Guard(Trim);
        if (!preview && Registry.GetValue(@"HKEY_CURRENT_USER\" + Preference, "Clipboard", 0) is 1)
            Guard(StartListening);
    }

    public IEnumerable<Item> Search(string query)
    {
        var q = query.Trim().ToLowerInvariant();
        if (q.Length == 0) yield break;
        var parts = q.Split(' ', 2, StringSplitOptions.RemoveEmptyEntries);
        var arg = parts.Length == 2 ? parts[1].Trim() : "";
        bool Matches(string keywords) => keywords.Contains(q, StringComparison.OrdinalIgnoreCase);

        if (Matches("caffeine keep awake") || parts[0] is "caffeine" or "awake")
        {
            var status = AwakeStatus;
            if (arg == "" || q == "keep awake")
                yield return new(awake ? "Turn off Caffeine" : "Turn on Caffeine", status + "  ·  Tab to set a duration", "\uE706", () => SetAwake(!awake),
                    Options: new("Caffeine", "Try 45m or 1h 30m", "Enter a time from 1m to 168h, such as 45m, 1.5h or 1h 30m.", Durations));
            else if (arg is "off" or "stop") yield return new("Turn off Caffeine", status, "\uE706", () => SetAwake(false));
            else if (arg is "on" or "forever" or "indefinite" or "inf" or "∞")
                yield return new("Keep awake indefinitely", status, "\uE706", () => SetAwake(true));
            else if (Timed(arg) is Item timed) yield return timed;
        }
        if (Matches("dark mode")) yield return new("Dark mode", "Windows and apps", "\uE708", () => Theme(false));
        if (Matches("light mode")) yield return new("Light mode", "Windows and apps", "\uE706", () => Theme(true));

        // Match from the start of a name only, so a loose match never puts these under Enter.
        bool Named(params string[] names) => q.Length > 2 && names.Any(x => x.StartsWith(q));
        if (Named("restart computer", "restart pc", "reboot")) yield return new("Restart computer", "Asks first", "\uE777", Power.Restart);
        if (Named("shut down computer", "shutdown", "power off", "turn off computer")) yield return new("Shut down computer", "Asks first", "\uE7E8", Power.ShutDown);
        if (Named("sign out", "log out", "logout", "log off")) yield return new("Sign out", "Asks first", "\uF3B1", Power.SignOut);
        if (Named("sleep", "suspend")) yield return new("Sleep", "Keeps apps open", "\uE708", Power.Sleep);
        if (Named("lock computer", "lock screen")) yield return new("Lock", "Keeps apps running", "\uE72E", Power.Lock);

        if ((q.StartsWith("clear") || q.StartsWith("clipboard clear")) && Matches("clear clipboard history clipboard clear") && ClipboardEnabled)
            yield return new("Clear Jump clipboard history", "Delete all saved copies", "\uE74D", () =>
            {
                if (Dialog.Ask("Delete all Jump clipboard history?")) Clear();
            });
        if (parts[0] is "clip" or "clipboard" || q == "history")
        {
            var filter = arg == "history" ? "" : arg;
            foreach (var e in history.Where(e => e.Preview.Contains(filter, StringComparison.OrdinalIgnoreCase)).Take(100))
                yield return new(e.Preview, "Clipboard  ·  Enter to copy", e.Image ? "\uEB9F" : "\uE8C8", () => Restore(e.File, e.Image));
            yield return new(ClipboardEnabled ? "Disable clipboard history" : "Enable clipboard history",
                clipboardError ?? (ClipboardEnabled ? "Deletes all saved copies" : "Encrypted  ·  100 items  ·  30 days"), "\uE77F",
                () =>
                {
                    if (Dialog.Ask(ClipboardEnabled ? "Disable history and delete all saved copies?" :
                    "Save future text and image copies on this PC for up to 30 days? Sensitive data may be captured. Jump skips copies marked private.",
                    "Jump clipboard history")) ClipboardEnabled = !ClipboardEnabled;
                });
        }

        if (Matches("scripts folder")) yield return new("Open scripts folder", "Add trusted PowerShell .ps1 files", "\uE8B7", () =>
        {
            Directory.CreateDirectory(Scripts);
            Process.Start(new ProcessStartInfo(Scripts) { UseShellExecute = true });
        });
        foreach (var script in ScriptList())
            if (parts[0] is "script" or "scripts" ? script.Title.Contains(arg, StringComparison.OrdinalIgnoreCase) : Matches(script.Title))
                yield return new(script.Title, script.Detail, "\uE756", () => RunScript(script));
    }

    // A bare number means hours, as on macOS.
    private Item? Timed(string text)
    {
        var m = Duration().Match(text);
        double Part(string name) => double.TryParse(m.Groups[name].Value, CultureInfo.InvariantCulture, out var n) ? n : 0;
        var minutes = Math.Round(Part("h") * 60 + Part("m"));
        if (minutes is < 1 or > 168 * 60) return null;
        string Count(double value, string unit) => value == 0 ? "" : $" {value} {unit}{(value == 1 ? "" : "s")}";
        return new($"Keep awake for{Count(Math.Floor(minutes / 60), "hour")}{Count(minutes % 60, "minute")}",
            "Until " + Clock(DateTime.Now.AddMinutes(minutes)), "\uE706", () => SetAwake(true, TimeSpan.FromMinutes(minutes)));
    }

    // Rows behind Tab on the Caffeine command. Typing a time replaces the presets.
    private IEnumerable<Item> Durations(string query)
    {
        var q = query.Trim().ToLowerInvariant();
        if (Timed(q) is Item typed) return [typed];
        if (q.Any(char.IsDigit)) return [];
        List<Item> rows = [.. new[] { "30m", "1h", "2h", "4h" }.Select(x => Timed(x)!),
            new Item("Keep awake indefinitely", "Until you turn it off", "\uE706", () => SetAwake(true))];
        if (awake) rows.Add(new Item("Turn off Caffeine", AwakeStatus, "\uE706", () => SetAwake(false)));
        return rows.Where(x => x.Title.Contains(q, StringComparison.OrdinalIgnoreCase));
    }

    [DllImport("kernel32.dll")] private static extern uint SetThreadExecutionState(uint flags);
    private void SetAwake(bool on, TimeSpan? duration = null)
    {
        if (SetThreadExecutionState(on ? 0x80000003 : 0x80000000) == 0) return;
        expiry.Stop();
        awake = on;
        until = duration is TimeSpan span ? DateTime.Now.Add(span) : null;
        if (duration.HasValue) { expiry.Interval = duration.Value; expiry.Start(); }
        if (!on) { tray?.Dispose(); tray = null; }
        else if (!preview) (tray ??= new Tray(TrayMenu)).Show("Caffeine  ·  " + AwakeStatus);
        refresh();
    }

    private static string Clock(DateTime time) => time.ToString(time.Date == DateTime.Today ? "t" : "g");
    private string AwakeStatus => !awake ? "Off" : until is DateTime end ? "On until " + Clock(end) : "On indefinitely";

    internal IEnumerable<(string Title, Action? Run)> TrayMenu()
    {
        yield return ("Caffeine  ·  " + AwakeStatus, null);
        if (until is DateTime end) yield return ("Extend 30 minutes", () => SetAwake(true, end - DateTime.Now + TimeSpan.FromMinutes(30)));
        yield return ("Turn off", () => SetAwake(false));
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern nint SendMessageTimeout(nint window, uint message, nint param, string data, uint flags, uint timeout, out nint result);
    private void Theme(bool light)
    {
        using var key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        foreach (var name in new[] { "AppsUseLightTheme", "SystemUsesLightTheme" }) key.SetValue(name, light ? 1 : 0);
        // Every top-level window may take the full timeout, so never broadcast from the UI thread.
        Task.Run(() => SendMessageTimeout(0xffff, 0x1a, 0, "ImmersiveColorSet", 2, 100, out _));
        refresh();
    }

    internal void SetPreviewClipboard()
    {
        if (!preview) throw new InvalidOperationException();
        simulatedClipboard = true;
        history.Add(("", "Synthetic test item", false));
    }

    public bool ClipboardEnabled
    {
        get => simulatedClipboard || listener != null;
        set
        {
            if (preview || value == ClipboardEnabled) return;
            if (value) StartListening(); else StopListening();
            using var key = Registry.CurrentUser.CreateSubKey(Preference);
            key.SetValue("Clipboard", value ? 1 : 0);
            if (!value) Clear();
            refresh();
        }
    }

    [DllImport("user32.dll")] private static extern bool AddClipboardFormatListener(nint hwnd);
    [DllImport("user32.dll")] private static extern bool RemoveClipboardFormatListener(nint hwnd);
    private void Guard(Action action)
    {
        try { action(); clipboardError = null; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or COMException or CryptographicException or InvalidOperationException or ArgumentException or NotSupportedException)
        { clipboardError = "Clipboard unavailable  ·  " + e.GetType().Name; }
    }

    private void StartListening()
    {
        Directory.CreateDirectory(Root);
        Trim();
        var source = new HwndSource(new HwndSourceParameters("Jump clipboard") { ParentWindow = -3, WindowStyle = 0 });
        source.AddHook(OnMessage);
        if (!AddClipboardFormatListener(source.Handle)) { source.Dispose(); throw new InvalidOperationException("Cannot monitor clipboard"); }
        listener = source;
        retention.Start();
    }

    private void StopListening()
    {
        retention.Stop();
        if (listener != null) { RemoveClipboardFormatListener(listener.Handle); listener.Dispose(); listener = null; }
        history.Clear();
    }

    private nint OnMessage(nint hwnd, int message, nint w, nint l, ref bool handled)
    {
        if (message == 0x31d) Dispatcher.CurrentDispatcher.InvokeAsync(() => { if (ClipboardEnabled) Guard(Capture); });
        return 0;
    }

    private static byte[] Read(string file) => Transform(File.ReadAllBytes(file), false);
    private static string Preview(byte[] data)
    {
        var text = Encoding.UTF8.GetString(data).ReplaceLineEndings(" ").Trim();
        return text.Length > 100 ? text[..100] + "…" : text;
    }
    private static IEnumerable<FileInfo> Entries() => new DirectoryInfo(Root).EnumerateFiles("*.jumpclip").OrderByDescending(f => f.LastWriteTimeUtc);
    private void Clear()
    {
        if (preview) return;
        history.Clear();
        foreach (var f in Entries()) f.Delete();
        refresh();
    }

    private void Trim()
    {
        var i = 0;
        history.Clear();
        foreach (var f in Entries())
        {
            if (f.LastWriteTimeUtc < DateTime.UtcNow.AddDays(-30) || ++i > 100) { f.Delete(); continue; }
            bool image = f.Name.EndsWith(".png.jumpclip");
            // One damaged copy must not disable the remaining history.
            try { history.Add((f.FullName, image ? $"Image  ·  {f.LastWriteTime:g}" : Preview(Read(f.FullName)), image)); }
            catch (Exception e) when (e is CryptographicException or IOException or UnauthorizedAccessException) { Program.Log("clipboard", $"Skipped {f.Name}: {e.Message}"); }
        }
    }

    private void Capture()
    {
        var data = Clipboard.GetDataObject();
        if (data == null || new[] { "ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory", "Clipboard Viewer Ignore", "DisableClipboardHistory", "ClipboardHistoryDisabled" }.Any(f => data.GetDataPresent(f, false))) return;
        byte[] bytes;
        bool image = false;
        if (data.GetData(DataFormats.UnicodeText) is string text && !string.IsNullOrWhiteSpace(text) && text.Length <= 131072)
            bytes = Encoding.UTF8.GetBytes(text);
        else if (Clipboard.GetImage() is BitmapSource bitmap && (long)bitmap.PixelWidth * bitmap.PixelHeight <= 8_000_000)
        {
            using var stream = new MemoryStream();
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(bitmap));
            encoder.Save(stream);
            if (stream.Length > 4_000_000) return;
            bytes = stream.ToArray();
            image = true;
        }
        else return;
        if (history.Count > 0 && history[0].Image == image && Read(history[0].File).AsSpan().SequenceEqual(bytes)) return;
        var path = Path.Combine(Root, Guid.NewGuid().ToString("N") + (image ? ".png" : ".txt") + ".jumpclip");
        var cipher = Transform(bytes, true);
        File.WriteAllBytes(path + ".tmp", cipher);
        File.Move(path + ".tmp", path);
        history.Insert(0, (path, image ? $"Image  ·  {DateTime.Now:g}" : Preview(bytes), image));
        if (history.Count > 100) { File.Delete(history[^1].File); history.RemoveAt(history.Count - 1); }
    }

    private static void Restore(string file, bool image)
    {
        var bytes = Read(file);
        if (!image) Clipboard.SetText(Encoding.UTF8.GetString(bytes));
        else
        {
            using var stream = new MemoryStream(bytes);
            Clipboard.SetImage(BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad));
        }
    }
    internal static byte[] Transform(byte[] data, bool protect) => protect
        ? ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser)
        : ProtectedData.Unprotect(data, null, DataProtectionScope.CurrentUser);

    internal record Script(string Title, string Detail, string File, string[] Labels, bool Silent);
    private bool TrustedLocation(string path) => new[] { Scripts, Path.GetDirectoryName(Scripts)!, path }
        .All(p => !File.GetAttributes(p).HasFlag(FileAttributes.ReparsePoint));

    private List<Script>? scripts;
    private DateTime scriptsStamp;
    public void ForgetScripts() => scripts = null;
    // The panel forgets the list each time it opens. While typing, only added or removed files trigger a read.
    private List<Script> ScriptList()
    {
        var stamp = Directory.GetLastWriteTimeUtc(Scripts);
        if (scripts == null || stamp != scriptsStamp) (scripts, scriptsStamp) = (ReadScripts(), stamp);
        return scripts;
    }

    internal List<Script> ReadScripts()
    {
        List<Script> list = [];
        if ((preview && !customScripts) || !Directory.Exists(Scripts)) return list;
        try
        {
            foreach (var path in Directory.EnumerateFiles(Scripts, "*.ps1").Take(100))
            {
                if (!TrustedLocation(path)) continue;
                var meta = new Dictionary<string, string>();
                foreach (var line in File.ReadLines(path).Take(30))
                {
                    var m = Header().Match(line);
                    if (m.Success) meta[m.Groups[1].Value] = m.Groups[2].Value.Trim();
                }
                list.Add(new(meta.GetValueOrDefault("title", Path.GetFileNameWithoutExtension(path)),
                    meta.GetValueOrDefault("subtitle", "PowerShell  ·  " + Path.GetFileName(path)), path,
                    meta.Where(x => x.Key.StartsWith("arg")).OrderBy(x => x.Key).Select(x => x.Value).ToArray(),
                    meta.GetValueOrDefault("mode") == "silent"));
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { /* unavailable folder */ }
        return list;
    }

    [GeneratedRegex(@"^(?:(?<h>\d*\.?\d+)|(?:(?<h>\d*\.?\d+)\s*(?:h|hrs?|hours?))?\s*(?:(?<m>\d*\.?\d+)\s*(?:m|mins?|minutes?))?)$")] private static partial Regex Duration();
    [GeneratedRegex(@"^\s*#\s*@jump\.(title|subtitle|mode|arg[1-9])\s+(.+)$")] private static partial Regex Header();

    internal static async Task<string> Drain(StreamReader stream)
    {
        var result = new StringBuilder();
        var buffer = new char[4096];
        int n;
        while ((n = await stream.ReadAsync(buffer).ConfigureAwait(false)) > 0)
            result.Append(buffer, 0, Math.Min(n, 8192 - result.Length));
        return result.ToString();
    }

    internal ProcessStartInfo? PrepareScript(Script script, Func<string, string?> prompt, Func<string, bool> confirm)
    {
        var info = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"))
        {
            WorkingDirectory = Scripts,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            RedirectStandardInput = true
        };
        info.Environment.Clear();
        foreach (var name in new[] { "PATH", "SystemRoot", "TEMP", "TMP", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "ProgramFiles", "ProgramData", "PSModulePath" })
            if (Environment.GetEnvironmentVariable(name) is string value) info.Environment[name] = value;
        foreach (var arg in new[] { "-NoProfile", "-NonInteractive" }) info.ArgumentList.Add(arg);
        // A new Windows install blocks every script. Allow local files for this run only, and keep any policy the user chose.
        // Group Policy still wins, and unsigned downloads stay blocked.
        if (!PolicyChosen()) { info.ArgumentList.Add("-ExecutionPolicy"); info.ArgumentList.Add("RemoteSigned"); }
        info.ArgumentList.Add("-File");
        info.ArgumentList.Add(script.File);
        foreach (var label in script.Labels)
        {
            string? value = prompt(label);
            if (value == null || value.Length == 0 && !label.StartsWith('?')) return null;
            info.ArgumentList.Add(value);
        }
        return confirm(script.File) ? info : null;
    }

    private static bool PolicyChosen() => new[] { "HKEY_CURRENT_USER", "HKEY_LOCAL_MACHINE" }.Any(root =>
        Registry.GetValue(root + @"\Software\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell", "ExecutionPolicy", null) is string);

    private async void RunScript(Script script)
    {
        try
        {
            var info = PrepareScript(script,
                label => Prompt.Ask(label.TrimStart('?') + (label.StartsWith('?') ? " (optional)" : ""), script.Title),
                file => Dialog.Ask($"Run this PowerShell script?\n\n{file}"));
            if (info == null) return;
            if (!TrustedLocation(script.File)) throw new IOException("Linked scripts are not allowed.");
            using var process = Process.Start(info) ?? throw new IOException("Unable to launch PowerShell.");
            process.StandardInput.Close();
            var stdout = Drain(process.StandardOutput);
            var stderr = Drain(process.StandardError);
            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(2));
            try { await process.WaitForExitAsync(timeout.Token); }
            catch (OperationCanceledException) { process.Kill(entireProcessTree: true); throw new TimeoutException("Script stopped after two minutes."); }
            var output = (await stdout + "\n" + await stderr).Trim();
            if (process.ExitCode != 0 || !script.Silent)
                Dialog.Show(output.Length == 0 ? $"Exit code {process.ExitCode}" : output, script.Title);
        }
        catch (Exception ex) { Dialog.Show(ex.Message, "Jump scripts"); }
    }

    public void Dispose()
    {
        expiry.Stop();
        if (awake) SetThreadExecutionState(0x80000000);
        tray?.Dispose();
        StopListening();
    }
}
