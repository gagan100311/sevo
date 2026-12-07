using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using OpWin.Native;
using Windows.System;
using Windows.UI.Core;
using WinRT.Interop;

namespace OpWin;

/// The Quick Panel: a floating "Search or Ask" pill with a scope list below it,
/// mirroring Apps/OpMac QuickPanel. Created once at launch and kept warm.
public sealed partial class QuickPanelWindow : Window
{
    public enum Trigger { HotKey, Menu, Benchmark }

    /// What the request is about. Chosen with a click or Ctrl+1 to Ctrl+4.
    /// Not stored with the task yet, as on the Mac.
    private enum Scope { Applications, Files, Actions, Clipboard }

    private static readonly (Scope Scope, string Title, string Glyph)[] Scopes =
    [
        (Scope.Applications, "Applications", ""),
        (Scope.Files, "Files", ""),
        (Scope.Actions, "Actions", ""),
        (Scope.Clipboard, "Clipboard", ""),
    ];

    private const double PanelWidth = 680, PanelHeight = 330;

    public event Action? Submitted;
    public double? LastOpenMs { get; private set; }

    private readonly IntPtr _hwnd;
    private readonly List<(Scope Scope, Border Highlight, TextBlock Shortcut)> _rows = [];
    private Scope? _scope;
    private Stopwatch? _opening;
    private bool _quitting;

    public QuickPanelWindow()
    {
        InitializeComponent();
        _hwnd = WindowNative.GetWindowHandle(this);

        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable = false;
        presenter.IsMaximizable = false;
        presenter.IsMinimizable = false;
        presenter.IsAlwaysOnTop = true;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;
        AppWindow.Closing += (_, e) =>
        {
            if (_quitting) return;
            e.Cancel = true; // Keep it warm; closing only hides.
            Hide();
        };
        var round = Win32.DWMWCP_ROUND;
        Win32.DwmSetWindowAttribute(_hwnd, Win32.DWMWA_WINDOW_CORNER_PREFERENCE, ref round, sizeof(int));

        BuildScopeList();
        Activated += OnActivated;
    }

    public bool IsVisible => AppWindow.IsVisible;

    public void Toggle(Trigger trigger)
    {
        if (IsVisible) Hide(); else Show(trigger);
    }

    public void Show(Trigger trigger, Action<double>? completion = null)
    {
        _opening = Stopwatch.StartNew();
        Place();
        AppWindow.Show(true);
        Activate();
        Win32.SetForegroundWindow(_hwnd);
        Input.Focus(FocusState.Programmatic);
        // Measured once focus is set and the frame has been queued, like the Mac's next-runloop measure.
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            if (_opening is null) return;
            var ms = _opening.Elapsed.TotalMilliseconds;
            _opening = null;
            if (trigger != Trigger.Benchmark) LastOpenMs = ms;
            completion?.Invoke(ms);
        });
    }

    public void Hide() => AppWindow.Hide();

    public void CloseForQuit()
    {
        _quitting = true;
        Close();
    }

    /// Centred horizontally, a fifth of the way down the display under the cursor.
    private void Place()
    {
        Win32.GetCursorPos(out var cursor);
        var area = DisplayArea.GetFromPoint(new Windows.Graphics.PointInt32(cursor.X, cursor.Y), DisplayAreaFallback.Primary);
        var scale = Win32.GetDpiForWindow(_hwnd) / 96.0;
        int w = (int)(PanelWidth * scale), h = (int)(PanelHeight * scale);
        var work = area.WorkArea;
        AppWindow.MoveAndResize(new Windows.Graphics.RectInt32(
            work.X + (work.Width - w) / 2,
            work.Y + (int)(work.Height * 0.2),
            w, h));
    }

    private void OnActivated(object sender, WindowActivatedEventArgs e)
    {
        if (e.WindowActivationState == WindowActivationState.Deactivated && IsVisible && _opening is null)
        {
            Hide();
        }
    }

    private void BuildScopeList()
    {
        foreach (var (scope, title, glyph) in Scopes)
        {
            var index = (int)scope + 1;
            var highlight = new Border
            {
                CornerRadius = new CornerRadius(14),
                BorderThickness = new Thickness(1),
                Background = (Brush)Application.Current.Resources["OpRowHighlight"],
                BorderBrush = (Brush)Application.Current.Resources["OpRowHighlightBorder"],
                Opacity = 0,
            };
            var shortcut = new TextBlock
            {
                Text = $"Ctrl+{index}",
                FontSize = 15,
                Foreground = (Brush)Application.Current.Resources["OpGreyBrush"],
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 0, 22, 0),
            };
            var content = new Grid { Height = 48 };
            content.Children.Add(highlight);
            content.Children.Add(new FontIcon
            {
                Glyph = glyph,
                FontSize = 18,
                Foreground = (Brush)Application.Current.Resources["OpCoralBrush"],
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(22, 0, 0, 0),
            });
            content.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 17,
                FontWeight = Microsoft.UI.Text.FontWeights.Medium,
                Foreground = new SolidColorBrush(Colors.White),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(72, 0, 0, 0),
            });
            content.Children.Add(shortcut);

            var button = new Button
            {
                Content = content,
                Padding = new Thickness(0),
                BorderThickness = new Thickness(0),
                Background = new SolidColorBrush(Colors.Transparent),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                IsTabStop = false,
            };
            AutomationProperties.SetName(button, $"{title}, Control {index}");
            button.Click += (_, _) => ToggleScope(scope);
            ScopeList.Children.Add(button);
            _rows.Add((scope, highlight, shortcut));
        }
    }

    private void ToggleScope(Scope next)
    {
        _scope = _scope == next ? null : next;
        foreach (var (scope, highlight, shortcut) in _rows)
        {
            var selected = scope == _scope;
            highlight.Opacity = selected ? 1 : 0;
            shortcut.Foreground = selected
                ? new SolidColorBrush(Colors.White)
                : (Brush)Application.Current.Resources["OpGreyBrush"];
        }
        Input.PlaceholderText = _scope is { } s ? $"Search {Scopes[(int)s].Title}" : "Search or Ask";
        Input.Focus(FocusState.Programmatic);
    }

    private static bool IsDown(VirtualKey key) =>
        InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    /// Enter submits, Shift+Enter adds a line, Esc closes, Ctrl+1..4 picks a scope.
    private void OnPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter when !IsDown(VirtualKey.Shift):
                e.Handled = true;
                Submit();
                break;
            case VirtualKey.Escape:
                e.Handled = true;
                Hide();
                break;
            case >= VirtualKey.Number1 and <= VirtualKey.Number4 when IsDown(VirtualKey.Control):
                e.Handled = true;
                ToggleScope((Scope)(e.Key - VirtualKey.Number1));
                break;
        }
    }

    private void Submit()
    {
        var text = Input.Text;
        if (string.IsNullOrWhiteSpace(text)) return;
        var reply = CoreBridge.Submit(text);
        if (!reply.Ok)
        {
            Input.PlaceholderText = reply.Error ?? "Could not save the request";
            return;
        }
        Input.Text = "";
        if (_scope is { } s) ToggleScope(s);
        Hide();
        Submitted?.Invoke();
    }
}
