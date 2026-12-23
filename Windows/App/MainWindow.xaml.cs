using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Runtime.InteropServices;
using System.Windows.Threading;
using System.Runtime;
using System.Globalization;
using Jump.Core;
using Microsoft.Win32;

namespace Jump;

// A screen behind Tab. Rows receives the typed text.
internal record Options(string Title, string Prompt, string NoMatch, Func<string, IEnumerable<Item>> Rows);

internal record Item(string Title, string Detail, string Glyph, Action Run, string? Path = null, Func<ImageSource?>? Load = null, bool Stay = false, Options? Options = null)
{
    public ImageSource? Icon => Load?.Invoke();
    // UI Automation reads this for list rows.
    public override string ToString() => Title;
}

public partial class MainWindow : Window
{
    readonly Apps apps;
    readonly Modules modules;
    readonly DispatcherTimer idle = new(DispatcherPriority.Background) { Interval = TimeSpan.FromSeconds(2) };
    const string Pref = @"Software\JumpLauncher";
    bool minimal = Registry.GetValue(@"HKEY_CURRENT_USER\" + Pref, "Minimal", 0) is 1;
    bool settings, updating;
    Item? target;
    string previous = "";
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(nint hwnd);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(nint h, int attr, ref int value, int size);
    [DllImport("dwmapi.dll")] static extern int DwmExtendFrameIntoClientArea(nint h, ref ThicknessNative m);
    [StructLayout(LayoutKind.Sequential)] struct ThicknessNative { public int left, right, top, bottom; }
    public MainWindow(bool active = false, bool preview = false)
    {
        InitializeComponent();
        // Decode at the largest size it is ever drawn instead of keeping the full image.
        var image = new System.Windows.Media.Imaging.BitmapImage();
        image.BeginInit(); image.UriSource = new Uri("pack://application:,,,/Jump;component/Jump.png"); image.DecodePixelWidth = 108; image.CacheOption = System.Windows.Media.Imaging.BitmapCacheOption.OnLoad; image.EndInit(); image.Freeze();
        logo.Source = image;
        modules = new Modules(Refresh, preview);
        apps = preview ? new Apps(Refresh, Array.Empty<(string Title, string Id, string? Target, bool Admin)>()) : new Apps(Refresh);
        apps.Elevated += () => { if (IsVisible) Hide(); };
        query.TextChanged += (_, _) => Update();
        results.SelectionChanged += (_, _) => Hints();
        results.PreviewMouseLeftButtonUp += (_, e) =>
        {
            if (ItemsControl.ContainerFromElement(results, e.OriginalSource as DependencyObject) is ListBoxItem row && row.Content is Item item) Run(item);
        };
        gear.Click += (_, _) => Open(null);
        PreviewKeyDown += Keys;
        Deactivated += (_, _) => { if (IsVisible) Hide(); };
        idle.Tick += (_, _) => Reclaim();
        IsVisibleChanged += (_, _) => { idle.Stop(); if (!IsVisible) idle.Start(); };
        Closed += (_, _) => modules.Dispose();
        SourceInitialized += (_, _) => StylePanel();
        if (active)
        {
            new WindowInteropHelper(this).EnsureHandle();
            Bridge.Start(() => Dispatcher.InvokeAsync(Toggle));
            idle.Start();
        }
    }
    void StylePanel()
    {
        var h = new WindowInteropHelper(this).Handle;
        int dark = 1, round = 2, kind = minimal ? 1 : 3;
        DwmSetWindowAttribute(h, 20, ref dark, 4);
        DwmSetWindowAttribute(h, 33, ref round, 4);
        var m = new ThicknessNative { left = -1 };
        DwmExtendFrameIntoClientArea(h, ref m);
        var glass = DwmSetWindowAttribute(h, 38, ref kind, 4) == 0 && !minimal;
        HwndSource.FromHwnd(h)?.CompositionTarget?.BackgroundColor = Colors.Transparent;
        Background = glass ? Brushes.Transparent : new SolidColorBrush(Color.FromRgb(24, 26, 33));
    }
    [DllImport("user32.dll")] static extern nint GetForegroundWindow();
    void FocusPanel()
    {
        var hwnd = new WindowInteropHelper(this).Handle;
        if (GetForegroundWindow() != hwnd && !SetForegroundWindow(hwnd))
        {
            Bridge.ActivateLauncher();
            SetForegroundWindow(hwnd);
        }
        Activate();
        query.Focus();
        Keyboard.Focus(query);
    }
    [DllImport("user32.dll")] static extern nint MonitorFromWindow(nint hwnd, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(nint monitor, ref MonitorInfo info);
    [DllImport("shcore.dll")] static extern int GetDpiForMonitor(nint monitor, int type, out uint x, out uint y);
    [DllImport("user32.dll")] static extern bool SetWindowPos(nint hwnd, nint after, int x, int y, int cx, int cy, uint flags);
    [StructLayout(LayoutKind.Sequential)] struct MonitorInfo { public int Size, L, T, R, B, WorkL, WorkT, WorkR, WorkB, Flags; }
    // Open on the monitor the user is working on, in its physical pixels.
    void Place()
    {
        var monitor = MonitorFromWindow(GetForegroundWindow(), 1);
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        if (!GetMonitorInfo(monitor, ref info) || GetDpiForMonitor(monitor, 0, out var dpi, out _) != 0) return;
        double scale = dpi / 96d, width = (info.WorkR - info.WorkL) / scale, height = (info.WorkB - info.WorkT) / scale;
        Width = Math.Min(640, width - 24);
        SetWindowPos(new WindowInteropHelper(this).Handle, 0, info.WorkL + (int)((width - Width) / 2 * scale),
            info.WorkT + (int)(Math.Max(12, Math.Min(height * .24, height - 490)) * scale), 0, 0, 0x15);
    }
    // Drop rows, icons and garbage once the panel has been closed for a moment.
    void Reclaim()
    {
        idle.Stop();
        if (IsVisible) return;
        results.ItemsSource = null;
        apps.ReleaseIcons();
        UpdateLayout();
        GCSettings.LargeObjectHeapCompactionMode = GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect(2, GCCollectionMode.Aggressive, true, true);
    }
    internal void Toggle()
    {
        if (IsVisible) { Hide(); return; }
        settings = false; target = null; modules.ForgetScripts();
        updating = true; query.Clear(); updating = false; Update();
        Place(); Show(); FocusPanel();
        apps.ReloadIfStale();
        if (SystemParameters.ClientAreaAnimation) surface.BeginAnimation(OpacityProperty, new DoubleAnimation(.6, 1, TimeSpan.FromMilliseconds(100)));
    }
    void Refresh() => Dispatcher.InvokeAsync(() => { if (IsVisible) Update(true); });
    internal IEnumerable<Item> Settings()
    {
        yield return new("Appearance", minimal ? "Minimal" : "Frosted Acrylic", "\uE790", () =>
        {
            minimal = !minimal; using var key = Registry.CurrentUser.CreateSubKey(Pref); key.SetValue("Minimal", minimal ? 1 : 0); StylePanel();
        }, Stay: true);
        foreach (var entry in modules.Search("clipboard history").Where(x => x.Glyph == "\uE77F")) yield return entry;
        yield return new("Reload applications", apps.Indexing ? "Refreshing…" : "Refresh index", "\uE72C", apps.Reload, Stay: true);
        yield return new("Open scripts folder", "PowerShell", "\uE8B7", () => modules.Search("scripts folder").First().Run());
        yield return new("Restart Jump", "Relaunch", "\uE777", () => { Program.Restart = true; Application.Current.Shutdown(); });
        yield return new("Quit Jump", "Until next launch", "\uE8BB", () => Application.Current.Shutdown());
    }
    internal IEnumerable<Item> Search(string q)
    {
        if (q.Length > 0 && Engine.MathResult(q) is string raw)
        {
            string formatted = decimal.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ? value.ToString("#,0.############################", CultureInfo.CurrentCulture) : raw;
            yield return new(formatted, "Copy result", "\uE8EF", () => Clipboard.SetText(formatted));
            if (raw != formatted) yield return new(raw, "Copy raw value", "\uE8C8", () => Clipboard.SetText(raw));
        }
        var appRows = apps.Search(q).ToList();
        if (q.Length == 0) { foreach (var row in appRows) yield return row; yield break; }
        var commands = modules.Search(q).Concat(new[] { new Item("Jump Settings", "Ctrl + ,", "\uE713", () => Open(null), Stay: true) })
            .Concat(Settings().Where(x => x.Title is "Quit Jump" or "Restart Jump" or "Reload applications"))
            .Where(x => x.Title switch
            {
                // Short or partial matches must not put an action that closes Jump under Enter.
                "Quit Jump" or "Restart Jump" => q.Length > 2 && x.Title.StartsWith(q, StringComparison.OrdinalIgnoreCase),
                "Jump Settings" or "Reload applications" => x.Title.Contains(q, StringComparison.OrdinalIgnoreCase),
                _ => true
            }).ToList();
        bool PreferApp(Item a) => a.Title.StartsWith(q, StringComparison.OrdinalIgnoreCase) && !q.Equals("settings", StringComparison.OrdinalIgnoreCase);
        foreach (var row in appRows.Where(PreferApp)) yield return row;
        foreach (var row in commands) yield return row;
        foreach (var row in appRows.Where(a => !PreferApp(a))) yield return row;
    }
    void Update(bool keep = false)
    {
        if (updating) return;
        updating = true;
        try
        {
            var q = query.Text.Trim();
            var selected = keep ? (results.SelectedItem as Item)?.Title : null;
            var rows = (settings ? Settings() : target?.Options != null ? target.Options.Rows(q) : target != null ? apps.Actions(target) : Search(q)).Where(x => !settings && target?.Path == null || x.Title.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();
            results.ItemsSource = rows;
            results.SelectedIndex = rows.Count == 0 ? -1 : Math.Max(0, rows.FindIndex(x => x.Title == selected));
            if (results.SelectedItem != null) results.ScrollIntoView(results.SelectedItem);
            notice.Text = q.Length == 0 ? "Finding applications…" : target?.Options is Options options ? options.NoMatch : "No matches. Try another name or command.";
            notice.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            Hints();
        }
        finally { updating = false; }
    }
    void Hints()
    {
        var item = results.SelectedItem as Item;
        var q = query.Text;
        ghost.Text = q.Length == 0 ? (settings ? "Search settings" : target?.Options != null ? target.Options.Prompt : target != null ? "Search actions" : "Search apps and commands") : target?.Options == null && item != null && item.Title.StartsWith(q, StringComparison.OrdinalIgnoreCase) && item.Title.Length > q.Length ? q + item.Title[q.Length..] : "";
        status.Text = settings ? "Jump settings" : target?.Options?.Title ?? target?.Title ?? "Jump";
        keys.Text = (item?.Path != null ? "Ctrl K   Actions      " : "") + (item?.Options != null ? "Tab   Options      " : "") + (settings || target != null ? "Esc   Back      " : "") + "Enter   Select";
    }
    void Open(Item? app)
    {
        if (!settings && target == null) previous = query.Text;
        settings = app == null; target = app; query.Clear(); Update(); query.Focus();
    }
    void Run(Item item)
    {
        try { if (!item.Stay) Hide(); item.Run(); if (item.Stay) { Update(true); query.Focus(); } }
        catch (Exception ex) { Dialog.Show(ex.Message); }
    }
    void Keys(object sender, KeyEventArgs e)
    {
        var item = results.SelectedItem as Item;
        e.Handled = true;
        switch (e.Key)
        {
            case Key.Escape:
                if (settings || target != null) { settings = false; target = null; query.Text = previous; query.CaretIndex = previous.Length; Update(); query.Focus(); }
                else Hide(); break;
            case Key.K when Keyboard.Modifiers == ModifierKeys.Control && (item?.Path != null || item?.Options != null): Open(item); break;
            case Key.OemComma when Keyboard.Modifiers == ModifierKeys.Control: Open(null); break;
            case Key.Enter when Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && (item?.Path != null || target?.Path != null):
                // Never fall back to a normal launch when the app cannot be elevated.
                if (apps.AdminAction(target ?? item!) is Item admin) Run(admin);
                break;
            case Key.Enter: if (item != null) Run(item); break;
            case Key.Tab when item?.Options != null: Open(item); break;
            case Key.Down:
            case Key.Up:
            case Key.Tab when target?.Options != null:
                int n = results.Items.Count;
                if (n > 0) { results.SelectedIndex = (results.SelectedIndex + n + (e.Key == Key.Up || Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1)) % n; results.ScrollIntoView(results.SelectedItem); }
                break;
            case Key.PageDown:
            case Key.PageUp:
                if (results.Items.Count > 0) { results.SelectedIndex = Math.Clamp(results.SelectedIndex + (e.Key == Key.PageDown ? 7 : -7), 0, results.Items.Count - 1); results.ScrollIntoView(results.SelectedItem); }
                break;
            case Key.Tab:
            case Key.Right when query.CaretIndex == query.Text.Length && query.SelectionLength == 0:
                if (item != null && query.Text.Length > 0 && ghost.Text.Length > query.Text.Length) { query.Text = item.Title; query.CaretIndex = query.Text.Length; } else if (e.Key == Key.Right) e.Handled = false; break;
            default: e.Handled = false; break;
        }
    }
}
