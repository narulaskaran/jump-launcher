using System.Runtime.InteropServices;

namespace Jump;

// Low-level hooks delay input for the whole desktop, so they get their own thread
// that never waits for rendering, garbage from the UI, or a dialog.
internal static class Bridge
{
    delegate nint Hook(int n, nint w, nint l);
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct Message { public nint Window; public uint Id; public nint W, L; public uint Time; public Point At; }
    [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint Size, Time; }
    [DllImport("user32.dll", SetLastError = true)] static extern nint SetWindowsHookEx(int type, Hook cb, nint mod, int tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(nint hook);
    [DllImport("kernel32.dll")] static extern nint GetModuleHandle(string? s);
    [DllImport("user32.dll")] static extern nint CallNextHookEx(nint h, int n, nint w, nint l);
    [DllImport("user32.dll")] static extern int GetMessage(out Message m, nint hwnd, uint min, uint max);
    [DllImport("user32.dll")] static extern nint SetTimer(nint hwnd, nint id, uint ms, nint callback);
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LastInput info);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int k);
    [DllImport("user32.dll")] static extern void keybd_event(byte k, byte scan, int flags, nint extra);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern nint FindWindowEx(nint parent, nint after, string c, string? title);
    [DllImport("user32.dll")] static extern bool GetWindowRect(nint hwnd, out Rect r);
    [DllImport("user32.dll")] static extern nint WindowFromPoint(Point p);
    [DllImport("user32.dll")] static extern nint GetAncestor(nint w, int flags);

    const nint Marker = 785612;
    const long StaleRepeat = 1500;
    static readonly Hook keyboardHook = Keyboard, mouseHook = Mouse;
    static nint keyboard, mouse;
    static bool space, click;
    static long spaceSeen;
    static uint renewed;
    static Action? toggle;
    static bool Down(int k) => GetAsyncKeyState(k) < 0;
    static void Key(byte k, int f) => keybd_event(k, 0, f, Marker);
    // A launcher started at login may lack foreground permission. Mask Alt to avoid menu activation.
    internal static void ActivateLauncher() { Key(18, 0); Key(232, 0); Key(232, 2); Key(18, 2); }

    static nint Keyboard(int n, nint w, nint l)
    {
        if (n >= 0)
        {
            int k = Marshal.ReadInt32(l); bool up = (Marshal.ReadInt32(l, 8) & 128) != 0;
            if (Marshal.ReadIntPtr(l, 16) == Marker) return CallNextHookEx(0, n, w, l);
            // Mask the Windows key release so a solo tap does not open Start. The marker prevents recursion.
            if (k is 91 or 92 && up) { Key(232, 0); Key(232, 2); Key((byte)k, 3); return 1; }
            if (k == 32)
            {
                long now = Environment.TickCount64;
                // A release swallowed by the lock screen or an elevated window must not eat a later space.
                if (space && now - spaceSeen > StaleRepeat) space = false;
                if (space) { spaceSeen = now; if (up) space = false; return 1; }
                if (!up && (Down(91) || Down(92)) && !Down(16) && !Down(17) && !Down(18)) { space = true; spaceSeen = now; toggle?.Invoke(); return 1; }
            }
        }
        return CallNextHookEx(0, n, w, l);
    }

    static nint Mouse(int n, nint w, nint l)
    {
        if (n >= 0)
        {
            if (w == 514 && click) { click = false; toggle?.Invoke(); return 1; }
            if (w == 513)
            {
                click = false;
                if (OnStart(new Point { X = Marshal.ReadInt32(l), Y = Marshal.ReadInt32(l, 4) })) { click = true; return 1; }
            }
        }
        return CallNextHookEx(0, n, w, l);
    }

    // Explorer keeps a "Start" child aligned with the visible button. Without it, clicks pass through.
    static bool OnStart(Point p)
    {
        nint tray = FindWindowEx(0, 0, "Shell_TrayWnd", null), start = tray == 0 ? 0 : FindWindowEx(tray, 0, "Start", null);
        return start != 0 && GetWindowRect(start, out var r) && p.X >= r.Left && p.X < r.Right && p.Y >= r.Top && p.Y < r.Bottom
            && GetAncestor(WindowFromPoint(p), 2) == tray;
    }

    static bool Install()
    {
        if (keyboard != 0) UnhookWindowsHookEx(keyboard);
        if (mouse != 0) UnhookWindowsHookEx(mouse);
        var mod = GetModuleHandle(null);
        keyboard = SetWindowsHookEx(13, keyboardHook, mod, 0);
        mouse = SetWindowsHookEx(14, mouseHook, mod, 0);
        return keyboard != 0 && mouse != 0;
    }

    public static void Start(Action action)
    {
        toggle = action;
        using var ready = new ManualResetEventSlim();
        bool installed = false;
        new Thread(() =>
        {
            installed = Install();
            ready.Set();
            if (!installed) return;
            SetTimer(0, 0, 15000, 0);
            while (GetMessage(out var message, 0, 0, 0) > 0)
            {
                // Windows can remove either hook without notice, and one still working hides that the other is gone.
                // Renew both whenever there was input since the last check, but never halfway through a handled press.
                var last = new LastInput { Size = 8 };
                if (message.Id != 0x113 || space || click || !GetLastInputInfo(ref last) || last.Time == renewed) continue;
                renewed = last.Time;
                if (!Install()) { renewed = 0; Program.Log("hooks", "Could not restore shortcuts. Retrying."); }
            }
        }, 256 * 1024)
        { IsBackground = true, Name = "Jump input", Priority = ThreadPriority.Highest }.Start();
        ready.Wait();
        if (!installed) throw new InvalidOperationException("Could not register Jump shortcuts.");
    }
}
