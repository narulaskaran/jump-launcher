using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace Jump;

// A taskbar icon that exists only while Caffeine is on. Dispose removes it.
internal sealed class Tray : IDisposable
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct IconData
    {
        public int Size; public nint Window; public uint Id, Flags, Callback; public nint Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string InfoTitle;
        public uint InfoFlags; public Guid Item; public nint BalloonIcon;
    }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern bool Shell_NotifyIconW(uint message, ref IconData data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int RegisterWindowMessageW(string name);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern nint FindWindowW(string? type, string? title);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(nint window);
    [DllImport("user32.dll")] static extern int GetSystemMetricsForDpi(int index, uint dpi);
    [DllImport("user32.dll")] static extern nint CreateIcon(nint instance, int width, int height, byte planes, byte bits, byte[] mask, byte[] pixels);
    [DllImport("user32.dll")] static extern bool DestroyIcon(nint icon);
    [DllImport("user32.dll")] static extern nint CreatePopupMenu();
    [DllImport("user32.dll")] static extern bool DestroyMenu(nint menu);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool AppendMenuW(nint menu, uint flags, nint id, string? text);
    [DllImport("user32.dll")] static extern int TrackPopupMenuEx(nint menu, uint flags, int x, int y, nint window, nint area);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll")] static extern bool PostMessageW(nint window, uint message, nint w, nint l);

    const int Clicked = 0x8001;
    static readonly int TaskbarCreated = RegisterWindowMessageW("TaskbarCreated");
    // Message-only windows miss the taskbar and theme broadcasts, so this is a hidden top-level window.
    readonly HwndSource window = new(new HwndSourceParameters("Jump Caffeine") { WindowStyle = unchecked((int)0x80000000), ExtendedWindowStyle = 0x80 });
    readonly Func<IEnumerable<(string Title, Action? Run)>> menu;
    string tip = "";
    nint icon;
    bool added, open;

    public Tray(Func<IEnumerable<(string Title, Action? Run)>> menu)
    {
        this.menu = menu;
        window.AddHook(OnMessage);
    }

    public void Show(string text)
    {
        tip = text;
        var old = icon;
        var dpi = GetDpiForWindow(FindWindowW("Shell_TrayWnd", null));
        var size = GetSystemMetricsForDpi(49, dpi == 0 ? 96 : dpi);
        var light = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "SystemUsesLightTheme", 0) is 1;
        icon = CreateIcon(0, size, size, 1, 32, new byte[(size + 15) / 16 * 2 * size], Draw(size, light));
        var data = Data();
        if (added) Shell_NotifyIconW(1, ref data);
        // Without a taskbar this fails, and TaskbarCreated tries again.
        else if (added = Shell_NotifyIconW(0, ref data)) Shell_NotifyIconW(4, ref data);
        if (old != 0) DestroyIcon(old);
    }

    IconData Data() => new()
    {
        Size = Marshal.SizeOf<IconData>(), Window = window.Handle, Id = 1, Flags = 0x87, Callback = Clicked,
        Icon = icon, Tip = tip, Info = "", InfoTitle = "", Version = 4
    };

    // Straight-alpha BGRA. Dark on a light taskbar and white on a dark one.
    internal static byte[] Draw(int size, bool light)
    {
        var glyph = new FormattedText("\uEC32", CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
            new Typeface("Segoe MDL2 Assets"), size, light ? Brushes.Black : Brushes.White, 1);
        var visual = new DrawingVisual();
        using (var context = visual.RenderOpen()) context.DrawText(glyph, new Point((size - glyph.Width) / 2, (size - glyph.Height) / 2));
        var bitmap = new RenderTargetBitmap(size, size, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        var pixels = new byte[size * size * 4];
        new FormatConvertedBitmap(bitmap, PixelFormats.Bgra32, null, 0).CopyPixels(pixels, size * 4, 0);
        return pixels;
    }

    nint OnMessage(nint hwnd, int message, nint w, nint l, ref bool handled)
    {
        if (message == TaskbarCreated) { added = false; Show(tip); }
        // Theme or display scale may have changed.
        else if (message == 0x7e || message == 0x1a && l != 0 && Marshal.PtrToStringUni(l) == "ImmersiveColorSet") Show(tip);
        // Left click, keyboard or right click. Run later, because a command may dispose this window.
        else if (message == Clicked && ((int)l & 0xffff) is 0x400 or 0x401 or 0x7b)
            Dispatcher.CurrentDispatcher.InvokeAsync(() => Open((short)w, (short)(w >> 16)));
        return 0;
    }

    void Open(int x, int y)
    {
        if (open || window.IsDisposed) return;
        open = true;
        var rows = menu().ToList();
        var popup = CreatePopupMenu();
        int chosen;
        try
        {
            for (int i = 0; i < rows.Count; i++) AppendMenuW(popup, rows[i].Run == null ? 1u : 0, i + 1, rows[i].Title);
            // Windows closes the menu on an outside click only when its owner is in front.
            SetForegroundWindow(window.Handle);
            chosen = TrackPopupMenuEx(popup, 0x1a2, x, y, window.Handle, 0);
            if (!window.IsDisposed) PostMessageW(window.Handle, 0, 0, 0);
        }
        finally { DestroyMenu(popup); open = false; }
        if (chosen > 0) rows[chosen - 1].Run?.Invoke();
    }

    public void Dispose()
    {
        if (window.IsDisposed) return;
        var data = Data();
        if (added) Shell_NotifyIconW(2, ref data);
        window.Dispose();
        if (icon != 0) DestroyIcon(icon);
    }
}
