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

internal sealed class Modules : IDisposable
{
    private static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Jump", "History");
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
            var status = awake ? until is DateTime end ? $"On until {end:g}" : "On indefinitely" : "Off";
            if (arg == "" || q == "keep awake")
                yield return new(awake ? "Turn off Caffeine" : "Turn on Caffeine", status + "  ·  Try caffeine 30m or caffeine 2h", "\uE706", () => SetAwake(!awake));
            else if (arg is "off" or "stop") yield return new("Turn off Caffeine", status, "\uE706", () => SetAwake(false));
            else if (arg is "on" or "forever" or "indefinite" or "inf" or "∞")
                yield return new("Keep awake indefinitely", status, "\uE706", () => SetAwake(true));
            else
            {
                var m = Regex.Match(arg, @"^(\d*\.?\d+)\s*(m|min|minutes?|h|hrs?|hours?)?$");
                if (double.TryParse(m.Groups[1].Value, CultureInfo.InvariantCulture, out var n) &&
                    (n /= m.Groups[2].Value.StartsWith('m') ? 60 : 1) is >= (1d / 3600) and <= 168)
                    yield return new($"Keep awake for {n * 60:0.##} minutes", status, "\uE706", () => SetAwake(true, TimeSpan.FromHours(n)));
            }
        }
        if (Matches("dark mode")) yield return new("Dark mode", "Windows and apps", "\uE708", () => Theme(false));
        if (Matches("light mode")) yield return new("Light mode", "Windows and apps", "\uE706", () => Theme(true));

        if ((q.StartsWith("clear") || q.StartsWith("clipboard clear")) && Matches("clear clipboard history clipboard clear") && ClipboardEnabled)
            yield return new("Clear Jump clipboard history", "Delete all saved copies", "\uE74D", () =>
            {
                if (MessageBox.Show("Delete all Jump clipboard history?", "Jump", MessageBoxButton.YesNo) == MessageBoxResult.Yes) Clear();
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
                    if (MessageBox.Show(ClipboardEnabled ? "Disable history and delete all saved copies?" :
                    "Save future text and image copies on this PC for up to 30 days? Sensitive data may be captured. Jump skips copies marked private.",
                    "Jump clipboard history", MessageBoxButton.YesNo) == MessageBoxResult.Yes) ClipboardEnabled = !ClipboardEnabled;
                });
        }

        if (Matches("scripts folder")) yield return new("Open scripts folder", "Add trusted PowerShell .ps1 files", "\uE8B7", () =>
        {
            Directory.CreateDirectory(Scripts);
            Process.Start(new ProcessStartInfo(Scripts) { UseShellExecute = true });
        });
        foreach (var script in ReadScripts())
            if (parts[0] is "script" or "scripts" ? script.Title.Contains(arg, StringComparison.OrdinalIgnoreCase) : Matches(script.Title))
                yield return new(script.Title, script.Detail, "\uE756", () => RunScript(script));
    }

    [DllImport("kernel32.dll")] private static extern uint SetThreadExecutionState(uint flags);
    private void SetAwake(bool on, TimeSpan? duration = null)
    {
        if (SetThreadExecutionState(on ? 0x80000003 : 0x80000000) == 0) return;
        expiry.Stop();
        awake = on;
        until = duration is TimeSpan span ? DateTime.Now.Add(span) : null;
        if (duration.HasValue) { expiry.Interval = duration.Value; expiry.Start(); }
        refresh();
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern nint SendMessageTimeout(nint window, uint message, nint param, string data, uint flags, uint timeout, out nint result);
    private void Theme(bool light)
    {
        using var key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        foreach (var name in new[] { "AppsUseLightTheme", "SystemUsesLightTheme" }) key.SetValue(name, light ? 1 : 0);
        SendMessageTimeout(0xffff, 0x1a, 0, "ImmersiveColorSet", 2, 100, out _);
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
            history.Add((f.FullName, image ? $"Image  ·  {f.LastWriteTime:g}" : Preview(Read(f.FullName)), image));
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
                    var m = Regex.Match(line, @"^\s*#\s*@jump\.(title|subtitle|mode|arg[1-9])\s+(.+)$");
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

    internal static async Task<string> Drain(StreamReader stream)
    {
        var result = new StringBuilder();
        var buffer = new char[4096];
        int n;
        while ((n = await stream.ReadAsync(buffer).ConfigureAwait(false)) > 0)
            result.Append(buffer, 0, Math.Min(n, 8192 - result.Length));
        return result.ToString();
    }

    internal ProcessStartInfo? PrepareScript(Script script, Func<string, string> prompt, Func<string, bool> confirm)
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
        foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-File", script.File }) info.ArgumentList.Add(arg);
        foreach (var label in script.Labels)
        {
            string value = prompt(label);
            if (value.Length == 0 && !label.StartsWith('?')) return null;
            info.ArgumentList.Add(value);
        }
        return confirm(script.File) ? info : null;
    }

    private async void RunScript(Script script)
    {
        try
        {
            var info = PrepareScript(script,
                label => Microsoft.VisualBasic.Interaction.InputBox(label.TrimStart('?') + (label.StartsWith('?') ? " (optional)" : ""), script.Title),
                file => MessageBox.Show($"Run this PowerShell script?\n\n{file}", "Jump", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes);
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
                MessageBox.Show(output.Length == 0 ? $"Exit code {process.ExitCode}" : output, script.Title);
        }
        catch (Exception ex) { MessageBox.Show(ex.Message, "Jump scripts"); }
    }

    public void Dispose()
    {
        expiry.Stop();
        if (awake) SetThreadExecutionState(0x80000000);
        StopListening();
    }
}
