using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Jump;

internal static class Prompt
{
    // Returns null when cancelled, which is different from leaving an optional value empty.
    internal static string? Ask(string label, string title)
    {
        var box = new TextBox { FontSize = 15, Padding = new Thickness(8, 6, 8, 6), Margin = new Thickness(0, 8, 0, 16), MaxLength = 4096 };
        System.Windows.Automation.AutomationProperties.SetName(box, label);
        var run = new Button { Content = "Continue", IsDefault = true, MinWidth = 88, Padding = new Thickness(12, 5, 12, 5) };
        var cancel = new Button { Content = "Cancel", IsCancel = true, MinWidth = 88, Padding = new Thickness(12, 5, 12, 5), Margin = new Thickness(8, 0, 0, 0) };
        var window = new Window
        {
            Title = title, Width = 420, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize, Topmost = true,
            WindowStartupLocation = WindowStartupLocation.CenterScreen, FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI"),
            Content = new StackPanel
            {
                Margin = new Thickness(18),
                Children = { new TextBlock { Text = label, FontSize = 14, TextWrapping = TextWrapping.Wrap }, box,
                    new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Children = { run, cancel } } }
            }
        };
        run.Click += (_, _) => window.DialogResult = true;
        window.Loaded += (_, _) => { window.Activate(); box.Focus(); };
        return window.ShowDialog() == true ? box.Text : null;
    }
}
