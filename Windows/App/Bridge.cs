using System;
namespace Jump;

using System.Windows.Automation;
using System.Runtime.InteropServices;
using System.Threading;
internal static class Bridge
{
    delegate IntPtr Hook(int n, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int type, Hook cb, IntPtr mod, int tid);
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string? s);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int n, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int k);
    [DllImport("user32.dll")] static extern void keybd_event(byte k, byte scan, int flags, IntPtr extra);

    [DllImport("user32.dll")] static extern IntPtr FindWindow(string c, string? title);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(System.Drawing.Point p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr w, int flags);
    static Hook kb = Keyboard, mouse = Mouse;
    static bool space, click;
    static volatile System.Windows.Rect[] buttons = new System.Windows.Rect[0];
    static bool Down(int k) { return GetAsyncKeyState(k) < 0; }
    static void Key(byte k, int f) { keybd_event(k, 0, f, (IntPtr)785612); }
    // A launcher started at login may lack foreground permission. Mask Alt to avoid menu activation.
    internal static void ActivateLauncher() { Key(18, 0); Key(232, 0); Key(232, 2); Key(18, 2); }
    static Action? toggle;

    static IntPtr Keyboard(int n, IntPtr w, IntPtr l)
    {
        if (n >= 0)
        {
            int k = Marshal.ReadInt32(l); bool up = (Marshal.ReadInt32(l, 8) & 128) != 0;
            if (Marshal.ReadIntPtr(l, 16) == (IntPtr)785612) return CallNextHookEx(IntPtr.Zero, n, w, l);
            // Mask the Windows key release so a solo tap does not open Start. The marker prevents recursion.
            if ((k == 91 || k == 92) && up) { Key(232, 0); Key(232, 2); Key((byte)k, 3); return (IntPtr)1; }
            if (k == 32)
            {
                if (space) { if (up) space = false; return (IntPtr)1; }
                if (!up && (Down(91) || Down(92)) && !Down(16) && !Down(17) && !Down(18)) { space = true; toggle?.Invoke(); return (IntPtr)1; }
            }
        }
        return CallNextHookEx(IntPtr.Zero, n, w, l);
    }
    static IntPtr Mouse(int n, IntPtr w, IntPtr l)
    {
        if (n >= 0 && (int)w == 514 && click) { click = false; toggle?.Invoke(); return (IntPtr)1; }
        if (n >= 0 && (int)w == 513)
        {
            int x = Marshal.ReadInt32(l), y = Marshal.ReadInt32(l, 4);
            foreach (var r in buttons) if (r.Contains(x, y) && GetAncestor(WindowFromPoint(new System.Drawing.Point(x, y)), 2) == FindWindow("Shell_TrayWnd", null)) { click = true; return (IntPtr)1; }
        }
        return CallNextHookEx(IntPtr.Zero, n, w, l);
    }
    // UI Automation runs off the input thread. Recheck the tray window before swallowing a click.
    static void Locate()
    {
        while (true)
        {
            try
            {
                var bar = AutomationElement.FromHandle(FindWindow("Shell_TrayWnd", null));
                var b = bar.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "StartButton"));
                buttons = new[] { b.Current.BoundingRectangle };
            }
            catch { buttons = new System.Windows.Rect[0]; }
            Thread.Sleep(5000);
        }
    }
    public static void Start(Action action)
    {
        toggle = action;
        new Thread(Locate) { IsBackground = true }.Start();
        var mod = GetModuleHandle(null);
        if (SetWindowsHookEx(13, kb, mod, 0) == IntPtr.Zero || SetWindowsHookEx(14, mouse, mod, 0) == IntPtr.Zero)
            throw new InvalidOperationException("Could not register Jump shortcuts.");
    }
}
