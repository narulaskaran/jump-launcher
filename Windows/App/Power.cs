using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

namespace Jump;

// Asks Windows to end or pause the session. Nothing is forced, so apps can still stop to save work.
internal static class Power
{
    [DllImport("user32.dll", SetLastError = true)] static extern bool LockWorkStation();
    [DllImport("user32.dll", SetLastError = true)] static extern bool ExitWindowsEx(uint flags, uint reason);
    [DllImport("powrprof.dll", SetLastError = true)] static extern bool SetSuspendState(bool hibernate, bool force, bool disableWake);

    internal static void Restart() => Confirm("Restart this computer?", () => Shutdown("/r"));
    internal static void ShutDown() => Confirm("Shut down this computer?", () => Shutdown("/s"));
    internal static void SignOut() => Confirm("Sign out of Windows?", () => Check(ExitWindowsEx(0, 0)));
    internal static void Sleep() => Run(() => Check(SetSuspendState(false, false, false)));
    internal static void Lock() => Check(LockWorkStation());

    static void Confirm(string question, Action action)
    {
        if (Dialog.Ask(question + " Save your work first.")) Run(action);
    }

    // These can take seconds, so keep them off the UI thread.
    static void Run(Action action) => Task.Run(() =>
    {
        try { action(); }
        catch (Exception e) { Dialog.Show(e.Message); }
    });

    static void Check(bool done) { if (!done) throw new Win32Exception(); }

    static void Shutdown(string mode)
    {
        // A delay above zero would imply /f and discard unsaved work.
        using var process = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "shutdown.exe"), [mode, "/t", "0"])
        {
            CreateNoWindow = true, RedirectStandardError = true
        })!;
        var error = process.StandardError.ReadToEnd().Trim();
        process.WaitForExit();
        if (process.ExitCode != 0) throw new InvalidOperationException(error.Length > 0 ? error : "Windows refused the request.");
    }
}
