using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using Jump.Core;

namespace Jump;

internal sealed class Apps
{
    private record Usage(double Score, DateTimeOffset LastUsed);
    private static readonly string history = Path.Combine(Program.Data, "usage.json");
    private readonly Dictionary<string, Usage> usage;
    private readonly Dispatcher dispatcher = Dispatcher.CurrentDispatcher;
    private readonly Action refresh;
    private Entry[] entries = [];
    private readonly Catalog? catalog;
    private Task save = Task.CompletedTask;

    public Apps(Action refresh)
    {
        this.refresh = refresh;
        try { usage = JsonSerializer.Deserialize<Dictionary<string, Usage>>(File.ReadAllText(history)) ?? []; }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { usage = []; }
        catalog = new Catalog(Program.Data);
        entries = catalog.Load() ?? [];
        Reload();
    }

    internal Apps(Action refresh, params (string Title, string Id, string? Target, bool Admin)[] fixtures)
    {
        this.refresh = refresh;
        usage = [];
        entries = fixtures.Select(f => new Entry(f.Title, f.Id, f.Target, f.Admin)).ToArray();
    }

    public bool Indexing => catalog?.Busy == true;
    public void ReleaseIcons() => catalog?.ReleaseIcons();

    // New installs appear without a manual reload, at most one background scan per interval.
    public void ReloadIfStale()
    {
        if (catalog != null && DateTime.UtcNow - catalog.Updated > TimeSpan.FromMinutes(10)) Reload();
    }

    public void Reload()
    {
        if (catalog?.Update(found => dispatcher.InvokeAsync(() =>
            {
                if (found != null) entries = found;
                refresh();
            }, DispatcherPriority.Background)) == true) refresh();
    }

    private double Rank(string id, DateTimeOffset now) =>
        usage.TryGetValue(id, out var last) && last != null
            ? Engine.Rank(last.Score, (now - last.LastUsed).TotalSeconds) : 0;

    public IEnumerable<Item> Search(string query)
    {
        var now = DateTimeOffset.UtcNow;
        query = query.Trim();
        var matches = new List<(Entry App, double Score)>();
        foreach (var app in entries)
        {
            var rank = Rank(app.Id, now);
            if (query.Length == 0) matches.Add((app, rank));
            else if (Engine.Score(query, app.Title) is int score)
                matches.Add((app, score + Engine.Boost(rank)));
        }
        foreach (var (app, _) in matches.OrderByDescending(m => m.Score)
                    .ThenBy(m => m.App.Title, StringComparer.CurrentCultureIgnoreCase))
            yield return new Item(app.Title, "Application", "\uECAA", () => Open(app), app.Path, catalog == null ? null : () => catalog.Icon(app.Icon));
    }

    private void Open(Entry app)
    {
        try
        {
            Start("explorer.exe", app.Path);
            Record(app);
        }
        catch (Exception e) { Report(e.Message); }
    }

    // Raised once Windows has started an app as administrator.
    public event Action? Elevated;

    // The panel stays open until the prompt is answered. Without a foreground owner Windows can leave it in the taskbar.
    private async void Elevate(Entry app)
    {
        try
        {
            var info = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false };
            info.ArgumentList.Add("--elevate");
            info.ArgumentList.Add(app.Path);
            info.ArgumentList.Add(new WindowInteropHelper(Application.Current.MainWindow).Handle.ToString());
            using var child = Process.Start(info)!;
            await child.WaitForExitAsync();
            if (child.ExitCode != 0) return;
            Elevated?.Invoke();
            Record(app);
        }
        catch (Exception e) { Report(e.Message); }
    }

    private void Record(Entry app)
    {
        var now = DateTimeOffset.UtcNow;
        usage[app.Id] = new Usage(Rank(app.Id, now) + 1, now);
        var snapshot = JsonSerializer.Serialize(usage);
        save = save.ContinueWith(_ =>
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(history)!);
                File.WriteAllText(history + ".tmp", snapshot);
                File.Move(history + ".tmp", history, true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            { Trace.TraceWarning("Jump usage: {0}", e.Message); }
        }, TaskScheduler.Default);
    }

    private static void Start(string program, params string[] args)
    {
        var info = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), program));
        foreach (var arg in args) info.ArgumentList.Add(arg);
        Process.Start(info)?.Dispose();
    }

    public Item? AdminAction(Item item) => Actions(item).FirstOrDefault(x => x.Title == "Run as administrator");

    public IEnumerable<Item> Actions(Item item)
    {
        var app = entries.FirstOrDefault(x => x.Path == item.Path);
        if (app == null) yield break;
        yield return new("Open", app.Title, "\uE8A7", () => Open(app));
        if (app.Admin) yield return new("Run as administrator", "Ctrl + Shift + Enter", "\uE7EF", () => Elevate(app), Stay: true);
        if (app.Target != null)
            yield return new("Reveal in File Explorer", app.Title, "\uE8DA", () =>
                Start("explorer.exe", "/select,", app.Target));
        yield return new("Copy Path", app.Title, "\uE8C8", () => Clipboard.SetText(app.Target ?? app.Path));
        if (!CanManage(app)) yield break;
        yield return new("Quit", app.Title, "\uE8BB", () => Close(app));
        yield return new("Restart", app.Title, "\uE777", () => Close(app, restart: true));
        yield return new("Force Quit…", app.Title, "\uE7BA", () => Close(app, force: true));
    }

    private static bool CanManage(Entry app)
    {
        if (app.Target == null) return app.Id.Contains('!') && !app.Id.StartsWith("windows.", StringComparison.OrdinalIgnoreCase);
        // Never terminate a shared host or the shell on behalf of a shortcut.
        string win = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        if (app.Target.StartsWith(win + "\\", StringComparison.OrdinalIgnoreCase)) return false;
        return Path.GetExtension(app.Target).Equals(".exe", StringComparison.OrdinalIgnoreCase)
            && Path.GetFileNameWithoutExtension(app.Target).ToLowerInvariant() is not
                ("explorer" or "cmd" or "python" or "pythonw" or "java" or "javaw" or "node" or "pwsh" or "powershell" or "dotnet");
    }

    private static void Report(string message) => Dialog.Show(message);

    private async void Close(Entry app, bool restart = false, bool force = false)
    {
        if (force && !Dialog.Ask($"Force quit {app.Title}? Unsaved changes may be lost.")) return;
        try
        {
            var count = await Task.Run(() =>
            {
                int matched = 0;
                if (app.Target == null && !force)
                {
                    // Store app windows belong to a shared frame host, so find them by app identity.
                    var frames = StoreWindows.For(app.Id);
                    foreach (var frame in frames) StoreWindows.Close(frame);
                    if (frames.Count > 0)
                    {
                        if (restart && !SpinWait.SpinUntil(() => frames.TrueForAll(f => !StoreWindows.IsOpen(f)), 6000))
                            throw new InvalidOperationException($"{app.Title} is still running. Finish closing it before relaunching.");
                        return frames.Count;
                    }
                }
                foreach (var p in Process.GetProcesses())
                {
                    using (p)
                    {
                        try
                        {
                            if (p.Id == Environment.ProcessId || p.MainWindowHandle == IntPtr.Zero && !(force && app.Target == null)) continue;
                            if (app.Target != null)
                            {
                                if (!string.Equals(p.MainModule?.FileName, app.Target, StringComparison.OrdinalIgnoreCase)) continue;
                            }
                            else
                            {
                                uint length = 256;
                                var id = new StringBuilder((int)length);
                                if (GetApplicationUserModelId(p.Handle, ref length, id) != 0 || id.ToString() != app.Id) continue;
                            }
                        }
                        catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception)
                        { continue; }
                        matched++;
                        if (force) p.Kill();
                        else if (!p.CloseMainWindow()) throw new InvalidOperationException($"Cannot close {app.Title} right now.");
                        if (restart && !p.WaitForExit(6000))
                            throw new InvalidOperationException($"{app.Title} is still running. Finish closing it before relaunching.");
                    }
                }
                return matched;
            });
            if (restart) Open(app);
            else if (count == 0) Report($"No open window found for {app.Title}.");
        }
        catch (Exception e) { Report(e.Message); }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int GetApplicationUserModelId(IntPtr process, ref uint length, StringBuilder id);
}
