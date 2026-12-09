using System.Text.Json;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace OpWin;

/// Small builders for the code-only windows (task, settings, network activity, first run), so they
/// share one look: dark Mica window, Coral accents, cards on a faint plate.
internal static class Ui
{
    public static readonly SolidColorBrush Coral = new(ColorHelper.FromArgb(0xFF, 0xEC, 0x69, 0x57));
    public static readonly SolidColorBrush Red = new(ColorHelper.FromArgb(0xFF, 0xDC, 0x35, 0x35));
    public static readonly SolidColorBrush Green = new(ColorHelper.FromArgb(0xFF, 0x4C, 0xC2, 0x6E));
    public static readonly SolidColorBrush Amber = new(ColorHelper.FromArgb(0xFF, 0xF2, 0xA6, 0x3B));
    public static readonly SolidColorBrush Grey = new(ColorHelper.FromArgb(0xFF, 0xA3, 0xA3, 0xA3));
    public static readonly SolidColorBrush Plate = new(ColorHelper.FromArgb(0x14, 0xFF, 0xFF, 0xFF));

    /// Sets up a window: title, icon, size, Mica, dark theme, and content in a scrollable padded column.
    public static StackPanel Setup(Window window, string title, int width, int height, bool scroll = true)
    {
        window.Title = title;
        window.SystemBackdrop = new MicaBackdrop();
        window.AppWindow.Resize(new Windows.Graphics.SizeInt32(width, height));
        AppIconFile.Apply(window.AppWindow);
        var column = new StackPanel { Spacing = 14, Padding = new Thickness(24) };
        FrameworkElement root = scroll ? new ScrollViewer { Content = column } : column;
        root.RequestedTheme = ElementTheme.Dark;
        window.Content = root;
        return column;
    }

    public static TextBlock Text(string text, double size = 14, SolidColorBrush? color = null, bool bold = false, bool wrap = true,
        bool select = false) => new()
    {
        Text = text,
        FontSize = size,
        Foreground = color ?? new SolidColorBrush(Colors.White),
        FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
        TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
        TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis,
        IsTextSelectionEnabled = select,
    };

    public static TextBlock Heading(string text) => Text(text, 20, bold: true);
    public static TextBlock Section(string text) => Text(text, 15, bold: true);
    public static TextBlock Caption(string text, SolidColorBrush? color = null) => Text(text, 12, color ?? Grey);
    public static TextBlock Mono(string text, SolidColorBrush? color = null) => new()
    {
        Text = text, FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 13,
        Foreground = color ?? Grey, TextWrapping = TextWrapping.Wrap,
    };

    /// A rounded plate around `content`.
    public static Border Card(UIElement content, Brush? border = null) => new()
    {
        Child = content,
        Background = Plate,
        CornerRadius = new CornerRadius(10),
        Padding = new Thickness(14),
        BorderBrush = border,
        BorderThickness = new Thickness(border is null ? 0 : 1),
    };

    public static Button Button(string label, Action onClick, bool accent = false)
    {
        var button = new Button { Content = label };
        if (accent && Application.Current.Resources.TryGetValue("AccentButtonStyle", out var style))
        {
            button.Style = (Style)style;
        }
        button.Click += (_, _) => onClick();
        return button;
    }

    public static StackPanel Row(params UIElement[] children)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        foreach (var c in children) row.Children.Add(c);
        return row;
    }

    /// A row with `left` stretched and `right` at the end.
    public static Grid Split(UIElement left, UIElement right)
    {
        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.Children.Add(left);
        if (right is FrameworkElement fe) { fe.VerticalAlignment = VerticalAlignment.Center; }
        Grid.SetColumn((FrameworkElement)right, 1);
        grid.Children.Add(right);
        return grid;
    }

    public static ProgressRing Spinner() => new() { IsActive = true, Width = 18, Height = 18 };

    /// Segoe Fluent Icons glyph.
    public static FontIcon Icon(string glyph, SolidColorBrush color, double size = 16) => new()
    {
        Glyph = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = size, Foreground = color,
    };

    public static string Gb(long bytes) => $"{bytes / 1e9:0.0} GB";

    public static string? Str(this JsonElement e, string key) =>
        e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    public static bool Bool(this JsonElement e, string key) =>
        e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.True;

    public static JsonElement? Obj(this JsonElement e, string key) =>
        e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Object ? v : null;

    public static IEnumerable<JsonElement> Arr(this JsonElement e, string key) =>
        e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Array ? v.EnumerateArray() : [];

    /// Shows a dialog over `window`; true when the primary button was pressed.
    public static async Task<bool> Confirm(Window window, string title, string body, string primary, string close = "Cancel")
    {
        var dialog = new ContentDialog
        {
            Title = title,
            Content = new TextBlock { Text = body, TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = primary,
            CloseButtonText = close,
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = window.Content.XamlRoot,
            RequestedTheme = ElementTheme.Dark,
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    public static void Activate(Window window)
    {
        window.AppWindow.Show();
        window.Activate();
        Native.Win32.SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(window));
    }
}
