using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;

namespace Jump;

internal static class Program
{
    internal static readonly string Data = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Jump");
    internal static bool Restart;
    static string exit = "Quit requested";

    [STAThread]
    public static int Main(string[] args)
    {
        // The shell loads dozens of extensions to list apps. A short-lived child keeps them out of the launcher.
        if (args is ["--index", var output]) return Indexer.Run(output);
        if (args is ["--elevate", var app, var owner]) return Elevate(app, nint.Parse(owner));
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log("fatal", e.ExceptionObject);
        Launch(args);
        if (Restart) Process.Start(Environment.ProcessPath!)?.Dispose();
        return 0;
    }

    // Waits for the administrator prompt here, so the launcher stays responsive and free of shell extensions.
    static int Elevate(string app, nint owner)
    {
        try
        {
            // Windows reports failures over the owner, which also keeps the prompt in front.
            Process.Start(new ProcessStartInfo(app) { UseShellExecute = true, Verb = "runas", ErrorDialog = true, ErrorDialogParentHandle = owner })?.Dispose();
            return 0;
        }
        catch (System.ComponentModel.Win32Exception e)
        {
            if (e.NativeErrorCode != 1223) Log("elevate", e); // 1223 is a declined prompt.
            return 1;
        }
    }

    // Separate from Main so the indexer never loads WPF.
    static void Launch(string[] args)
    {
        using var gate = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\JumpLauncher.Show", out bool created);
        if (!created) { gate.Set(); return; }
        // A small, briefly visible panel does not justify a resident Direct3D device and driver heap.
        RenderOptions.ProcessRenderMode = RenderMode.SoftwareOnly;
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        app.SessionEnding += (_, e) => exit = "Windows " + e.ReasonSessionEnding;
        app.DispatcherUnhandledException += (_, e) => { Log("ui", e.Exception); e.Handled = true; };
        // A leftover file means the last run was ended from outside or crashed. Its time is the last known sign of life.
        var running = Path.Combine(Data, "running");
        Track(() =>
        {
            if (File.Exists(running)) Log("start", $"Previous run ended without exiting. {File.ReadAllText(running)}, last seen {File.GetLastWriteTime(running):s}.");
            Directory.CreateDirectory(Data);
            File.WriteAllText(running, $"Process {Environment.ProcessId}, started {DateTime.Now:s}");
        });
        // Stay on this thread. A pool timer leaves an expired worker's handles behind on every idle tick.
        var alive = new DispatcherTimer { Interval = TimeSpan.FromMinutes(1) };
        alive.Tick += (_, _) => Track(() => File.SetLastWriteTimeUtc(running, DateTime.UtcNow));
        alive.Start();
        var window = new MainWindow(true);
        app.MainWindow = window;
        var listener = ThreadPool.RegisterWaitForSingleObject(gate, (_, _) => window.Dispatcher.InvokeAsync(window.Toggle), null, -1, false);
        if (!args.Contains("--background")) window.Toggle();
        app.Run();
        listener.Unregister(null);
        alive.Stop();
        Track(() => File.Delete(running));
        Log("exit", Restart ? "Restart requested" : exit);
    }

    static void Track(Action action)
    {
        try { action(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    internal static void Log(string area, object? detail)
    {
        try
        {
            var file = Path.Combine(Data, "jump.log");
            Directory.CreateDirectory(Data);
            if (File.Exists(file) && new FileInfo(file).Length > 256 * 1024) File.Move(file, file + ".old", true);
            File.AppendAllText(file, $"{DateTime.Now:s} [{area}] {detail}{Environment.NewLine}");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

// The panel hides before a command runs, so prompts must claim the foreground themselves.
internal static class Dialog
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(nint owner, string text, string caption, uint type);
    const uint Front = 0x10000 | 0x40000;
    internal static void Show(string text, string title = "Jump") => MessageBoxW(0, text, title, Front | 0x40);
    internal static bool Ask(string text, string title = "Jump") => MessageBoxW(0, text, title, Front | 0x4 | 0x30 | 0x100) == 6;
}
