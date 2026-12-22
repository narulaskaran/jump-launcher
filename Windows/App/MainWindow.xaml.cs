using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Globalization;
using Jump.Core;
using Microsoft.Win32;

namespace Jump;

internal record Item(string Title, string Detail, string Glyph, Action Run, string? Path = null, ImageSource? Icon = null, bool Stay = false);

public partial class MainWindow : Window
{
    readonly Apps apps;
    readonly Modules modules;
    const string Pref = @"Software\JumpLauncher";
    bool minimal = Registry.GetValue(@"HKEY_CURRENT_USER\" + Pref, "Minimal", 0) is 1;
    bool settings, updating;
    Item? target;
    string previous = "";
    static bool restart;
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(nint hwnd);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(nint h, int attr, ref int value, int size);
    [DllImport("dwmapi.dll")] static extern int DwmExtendFrameIntoClientArea(nint h, ref ThicknessNative m);
    [StructLayout(LayoutKind.Sequential)] struct ThicknessNative { public int left, right, top, bottom; }
    [STAThread]
    public static void Main(string[] args)
    {
        using var gate = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\JumpLauncher.Show", out bool created);
        if (!created) { gate.Set(); return; }
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var w = new MainWindow(true);
        app.MainWindow = w;
        var listener = ThreadPool.RegisterWaitForSingleObject(gate, (_, _) => w.Dispatcher.InvokeAsync(w.Toggle), null, -1, false);
        if (!args.Contains("--background")) w.Toggle();
        app.Run();
        listener.Unregister(null);
        gate.Dispose();
        if (restart) Process.Start(Environment.ProcessPath!);
    }
    public MainWindow(bool active = false, bool preview = false)
    {
        InitializeComponent();
        modules = new Modules(Refresh, preview);
        apps = preview ? new Apps(Refresh, Array.Empty<(string Title, string Id, string? Target)>()) : new Apps(Refresh);
        query.TextChanged += (_, _) => Update();
        results.SelectionChanged += (_, _) => Hints();
        results.PreviewMouseLeftButtonUp += (_, e) =>
        {
            if (ItemsControl.ContainerFromElement(results, e.OriginalSource as DependencyObject) is ListBoxItem row && row.Content is Item item) Run(item);
        };
        gear.Click += (_, _) => Open(null);
        PreviewKeyDown += Keys;
        Deactivated += (_, _) => { if (IsVisible) Hide(); };
        Closed += (_, _) => modules.Dispose();
        SourceInitialized += (_, _) => StylePanel();
        if (active)
        {
            new WindowInteropHelper(this).EnsureHandle();
            Bridge.Start(() => Dispatcher.InvokeAsync(Toggle));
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
    void Toggle()
    {
        if (IsVisible) { Hide(); return; }
        settings = false; target = null; query.Clear(); Update();
        var area = SystemParameters.WorkArea;
        Width = Math.Min(640, area.Width - 24);
        Left = area.Left + (area.Width - Width) / 2;
        Top = area.Top + Math.Max(12, Math.Min(area.Height * .24, area.Height - 490));
        Show(); FocusPanel();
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
        yield return new("Reload applications", "Refresh index", "\uE72C", apps.Reload);
        yield return new("Open scripts folder", "PowerShell", "\uE8B7", () => modules.Search("scripts folder").First().Run());
        yield return new("Restart Jump", "Relaunch", "\uE777", () => { restart = true; Application.Current.Shutdown(); });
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
            .Where(x => x.Title is not ("Jump Settings" or "Quit Jump" or "Restart Jump" or "Reload applications") || x.Title.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();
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
            var rows = (settings ? Settings() : target != null ? apps.Actions(target) : Search(q)).Where(x => !settings && target == null || x.Title.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();
            results.ItemsSource = rows;
            results.SelectedIndex = rows.Count == 0 ? -1 : Math.Max(0, rows.FindIndex(x => x.Title == selected));
            if (results.SelectedItem != null) results.ScrollIntoView(results.SelectedItem);
            notice.Text = q.Length == 0 ? "Finding applications…" : "No matches. Try another name or command.";
            notice.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            Hints();
        }
        finally { updating = false; }
    }
    void Hints()
    {
        var item = results.SelectedItem as Item;
        var q = query.Text;
        ghost.Text = q.Length == 0 ? (settings ? "Search settings" : target != null ? "Search actions" : "Search apps and commands") : item != null && item.Title.StartsWith(q, StringComparison.OrdinalIgnoreCase) && item.Title.Length > q.Length ? q + item.Title[q.Length..] : "";
        status.Text = settings ? "Jump settings" : target?.Title ?? "Jump";
        keys.Text = (item?.Path != null ? "Ctrl K   Actions      " : "") + (settings || target != null ? "Esc   Back      " : "") + "Enter   Select";
    }
    void Open(Item? app)
    {
        if (!settings && target == null) previous = query.Text;
        settings = app == null; target = app; query.Clear(); Update(); query.Focus();
    }
    void Run(Item item)
    {
        try { if (!item.Stay) Hide(); item.Run(); if (item.Stay) { Update(true); query.Focus(); } }
        catch (Exception ex) { MessageBox.Show(ex.Message, "Jump", MessageBoxButton.OK, MessageBoxImage.Warning); }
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
            case Key.K when Keyboard.Modifiers == ModifierKeys.Control && item?.Path != null: Open(item); break;
            case Key.OemComma when Keyboard.Modifiers == ModifierKeys.Control: Open(null); break;
            case Key.Enter: if (item != null) Run(item); break;
            case Key.Down:
            case Key.Up:
                int n = results.Items.Count;
                if (n > 0) { results.SelectedIndex = (results.SelectedIndex + n + (e.Key == Key.Down ? 1 : -1)) % n; results.ScrollIntoView(results.SelectedItem); }
                break;
            case Key.Tab:
            case Key.Right when query.CaretIndex == query.Text.Length && query.SelectionLength == 0:
                if (item != null && query.Text.Length > 0 && ghost.Text.Length > query.Text.Length) { query.Text = item.Title; query.CaretIndex = query.Text.Length; } else if (e.Key == Key.Right) e.Handled = false; break;
            default: e.Handled = false; break;
        }
    }
}
