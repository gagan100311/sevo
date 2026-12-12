using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace OpWin;

/// The guided first run (mirrors Apps/OpMac FirstRun): what Sevo is, the default model download, and
/// how to open the Quick Panel. Shown at launch until the user finishes or skips it, and again from
/// the tray menu ("Set Up Sevo…").
internal sealed class FirstRunWindow : Window
{
    private const string CompletedKey = "firstRunCompleted";
    private readonly StackPanel _column;
    private readonly ModelsPanel _models;
    private readonly StackPanel _buttons = new() { Orientation = Orientation.Horizontal, Spacing = 10 };

    /// First run is for people without the default model who have not finished or skipped it
    /// (also with the bundled model: it still welcomes them and offers the default as an upgrade).
    public static bool ShouldShow()
    {
        var completed = CoreBridge.SettingGet(CompletedKey) is { Ok: true } r && r.Root.Str("value") == "true";
        if (completed) return false;
        var models = CoreBridge.Models();
        var installed = models.Ok && models.Root.Arr("models").Any(m => m.Bool("isDefault") && m.Bool("installed"));
        return !installed;
    }

    public FirstRunWindow()
    {
        _column = Ui.Setup(this, "Welcome to Sevo", 600, 640);
        var title = new StackPanel { Spacing = 2 };
        title.Children.Add(Ui.Heading("Welcome to Sevo"));
        title.Children.Add(Ui.Text("Sevo does tasks on this PC. Your files and requests stay here.", color: Ui.Grey));
        _column.Children.Add(Ui.Row(Ui.Icon("", Ui.Coral, 34), title));

        _models = new ModelsPanel(this, defaultOnly: true);
        _models.Changed += UpdateButtons;
        // The full installer ships a smaller model (SmolLM3-3B), so Sevo works straight away;
        // the default model is then an optional upgrade.
        if (_models.AnyInstalled && !_models.DefaultInstalled)
            _column.Children.Add(Step(1, "Your model is ready", Ui.Caption("Sevo came with a model that plans tasks and answers questions " +
                "on this PC, with nothing to download. For better results you can download the larger default model now or later in Settings. " +
                "A graphics card helps but isn't needed."), _models.View));
        else
            _column.Children.Add(Step(1, "Download the model", Ui.Caption("Sevo uses it to plan tasks and answer questions. It runs on this PC " +
                "and is downloaded once from Hugging Face. A graphics card helps but isn't needed."), _models.View));
        _column.Children.Add(Step(2, "Open the Quick Panel",
            Ui.Text($"Press {Native.TrayHost.ShortcutLabel} anywhere, type what you need, then press Enter."),
            Ui.Caption("Calculations, dates and unit conversions work now, without the model. Sevo lives in the notification area.")));

        _buttons.HorizontalAlignment = HorizontalAlignment.Right;
        _column.Children.Add(Ui.Split(Ui.Caption("You can download models later in Settings."), _buttons));
        UpdateButtons();
        // The download list refreshes itself while a download runs; keep the buttons in step.
        var timer = DispatcherQueue.CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(1);
        timer.Tick += (_, _) => UpdateButtons();
        timer.Start();
        Closed += (_, _) => timer.Stop();
    }

    private void UpdateButtons()
    {
        _buttons.Children.Clear();
        if (_models.AnyInstalled) _buttons.Children.Add(Ui.Button("Done", Finish, accent: true));
        else _buttons.Children.Add(Ui.Button("Skip for Now", Finish));
    }

    /// Done or Skip: not shown again at launch. A running download carries on (Settings shows it).
    private void Finish()
    {
        CoreBridge.SettingSet(CompletedKey, "true");
        Close();
    }

    private static UIElement Step(int n, string title, params UIElement[] content)
    {
        var badge = new Border
        {
            Width = 28, Height = 28, CornerRadius = new CornerRadius(14),
            Background = new SolidColorBrush(Windows.UI.Color.FromArgb(0x2E, 0xEC, 0x69, 0x57)),
            Child = new TextBlock { Text = n.ToString(), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
            VerticalAlignment = VerticalAlignment.Top,
        };
        var body = new StackPanel { Spacing = 6 };
        body.Children.Add(Ui.Section(title));
        foreach (var c in content) body.Children.Add(c);
        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(badge);
        Grid.SetColumn(body, 1);
        grid.Children.Add(body);
        return grid;
    }
}
