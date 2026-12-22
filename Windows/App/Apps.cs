using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Jump.Core;

namespace Jump;

internal sealed class Apps
{
    private record Entry(string Title, string Id, string? Target, ImageSource? Icon = null)
    {
        public string Path => @"shell:AppsFolder\" + Id;
    }

    private record Usage(double Score, DateTimeOffset LastUsed);
    private static readonly string history = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Jump", "usage.json");
    private readonly Dictionary<string, Usage> usage;
    private readonly Dispatcher dispatcher = Dispatcher.CurrentDispatcher;
    private readonly Action refresh;
    private Entry[] entries = [];
    private int generation;
    private Task save = Task.CompletedTask;

    public Apps(Action refresh)
    {
        this.refresh = refresh;
        try { usage = JsonSerializer.Deserialize<Dictionary<string, Usage>>(File.ReadAllText(history)) ?? []; }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { usage = []; }
        Reload();
    }

    internal Apps(Action refresh, params (string Title, string Id, string? Target)[] fixtures)
    {
        this.refresh = refresh;
        usage = [];
        entries = fixtures.Select(f => new Entry(f.Title, f.Id, f.Target)).ToArray();
    }

    public void Reload()
    {
        int version = Interlocked.Increment(ref generation);
        // Windows already merges per-user and common Start shortcuts with packaged apps
        // in AppsFolder. Keep shell COM objects on one STA and publish frozen data only.
        var thread = new Thread(() =>
        {
            try
            {
                var found = Discover();
                Publish(found, version);
                var withIcons = found.ToArray();
                for (int i = 0; i < found.Length; ++i)
                {
                    if (Volatile.Read(ref generation) != version) return;
                    var app = found[i];
                    withIcons[i] = app with { Icon = IconFor(app.Path) ?? IconFor(app.Target) };
                    if (i == 15) Publish(withIcons.ToArray(), version);
                }
                Publish(withIcons, version);
            }
            catch (Exception e) { Trace.TraceWarning("Jump catalog: {0}", e.Message); }
        })
        { IsBackground = true, Name = "Jump app catalog" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
    }

    private void Publish(Entry[] snapshot, int version) => dispatcher.InvokeAsync(() =>
    {
        if (version != generation) return;
        entries = snapshot;
        refresh();
    }, DispatcherPriority.Background);

    private static Entry[] Discover()
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application", true)!)!;
        dynamic folder = shell.NameSpace("shell:AppsFolder");
        dynamic items = folder.Items();
        var found = new Dictionary<string, Entry>(StringComparer.OrdinalIgnoreCase);
        try
        {
            int count = items.Count;
            for (int i = 0; i < count; i++)
            {
                dynamic item = items.Item(i);
                if (item is null) continue;
                try
                {
                    string? title = item.Name;
                    string? id = item.Path;
                    if (string.IsNullOrWhiteSpace(title) || string.IsNullOrWhiteSpace(id)) continue;
                    string? target = item.ExtendedProperty("System.Link.TargetParsingPath") as string;
                    if (target == null || !Path.IsPathFullyQualified(target)) target = null;
                    found.TryAdd(id, new Entry(title, id, target));
                }
                catch (COMException) { /* A stale shortcut must not invalidate the rest. */ }
                finally { Marshal.ReleaseComObject(item); }
            }
        }
        finally
        {
            Marshal.ReleaseComObject(items);
            Marshal.ReleaseComObject(folder);
            Marshal.ReleaseComObject(shell);
        }
        return found.Values.OrderBy(a => a.Title, StringComparer.CurrentCultureIgnoreCase).ToArray();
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
            yield return new Item(app.Title, "Application", "\uECAA", () => Open(app), app.Path, app.Icon);
    }

    private void Open(Entry app)
    {
        try
        {
            Start("explorer.exe", app.Path);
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
        catch (Exception e) { Report(e.Message); }
    }

    private static void Start(string program, params string[] args)
    {
        var info = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), program));
        foreach (var arg in args) info.ArgumentList.Add(arg);
        Process.Start(info)?.Dispose();
    }

    public IEnumerable<Item> Actions(Item item)
    {
        var app = entries.FirstOrDefault(x => x.Path == item.Path);
        if (app == null) yield break;
        yield return new("Open", app.Title, "\uE8A7", () => Open(app));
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

    private static void Report(string message) => MessageBox.Show(message, "Jump", MessageBoxButton.OK, MessageBoxImage.Information);

    private async void Close(Entry app, bool restart = false, bool force = false)
    {
        if (force && MessageBox.Show($"Force quit {app.Title}? Unsaved changes may be lost.",
                "Jump", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try
        {
            var count = await Task.Run(() =>
            {
                int matched = 0;
                foreach (var p in Process.GetProcesses())
                {
                    using (p)
                    {
                        try
                        {
                            if (p.Id == Environment.ProcessId || p.MainWindowHandle == IntPtr.Zero) continue;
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

    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IImageFactory
    {
        [PreserveSig] int GetImage(NativeSize size, uint flags, out IntPtr bitmap);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeSize { public int Width, Height; }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int SHCreateItemFromParsingName(string name, IntPtr bind, ref Guid iid,
        [MarshalAs(UnmanagedType.Interface)] out IImageFactory factory);
    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr obj);

    private static ImageSource? IconFor(string? name)
    {
        if (name == null) return null;
        var iid = typeof(IImageFactory).GUID;
        if (SHCreateItemFromParsingName(name, IntPtr.Zero, ref iid, out var factory) != 0) return null;
        IntPtr h = IntPtr.Zero;
        try
        {
            if (factory.GetImage(new NativeSize { Width = 64, Height = 64 }, 4, out h) != 0 || h == IntPtr.Zero) return null;
            var bitmap = Imaging.CreateBitmapSourceFromHBitmap(h, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
            bitmap.Freeze();
            return bitmap;
        }
        catch (Exception e) when (e is COMException or ArgumentException or NotSupportedException) { return null; }
        finally
        {
            if (h != IntPtr.Zero) DeleteObject(h);
            Marshal.ReleaseComObject(factory);
        }
    }
}
