using Microsoft.UI.Xaml;
using OpWin.Native;

namespace OpWin;

public partial class App : Application
{
    private readonly string[] _args;
    private TrayHost? _tray;
    private QuickPanelWindow? _panel;
    private WorkspaceWindow? _workspace;
    private AboutWindow? _about;

    public static string? StoreError { get; private set; }

    public App(string[] args)
    {
        _args = args;
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs e)
    {
        var open = CoreBridge.Open(Program.DataDirectory(_args));
        if (!open.Ok)
        {
            StoreError = open.Error;
        }

        // Built once and kept hidden, so opening it is a show, not a build.
        _panel = new QuickPanelWindow();
        _panel.Submitted += () => _workspace?.Reload();

        _tray = new TrayHost();
        _tray.OpenQuickPanel += () => _panel.Toggle(QuickPanelWindow.Trigger.Menu);
        _tray.HotKeyPressed += () => _panel.Toggle(QuickPanelWindow.Trigger.HotKey);
        _tray.OpenWorkspace += ShowWorkspace;
        _tray.OpenAbout += ShowAbout;
        _tray.Quit += Quit;
        _tray.LastOpenMs = () => _panel.LastOpenMs;
        _tray.Start();

        if (_args.Contains("--show-panel"))
        {
            _panel.Show(QuickPanelWindow.Trigger.Menu); // For screenshots.
        }

        if (_args.Contains("--measure-open"))
        {
            LatencyBenchmark.Run(_panel, int.TryParse(Program.Option(_args, "--measure-open"), out var n) ? n : 20, Quit);
        }
    }

    private void ShowWorkspace()
    {
        if (_workspace is null)
        {
            _workspace = new WorkspaceWindow();
            _workspace.Closed += (_, _) => _workspace = null;
        }
        _workspace.Reload();
        _workspace.Activate();
    }

    private void ShowAbout()
    {
        if (_about is null)
        {
            _about = new AboutWindow();
            _about.Closed += (_, _) => _about = null;
        }
        _about.Activate();
    }

    private void Quit()
    {
        _tray?.Dispose();
        _panel?.CloseForQuit();
        _workspace?.Close();
        _about?.Close();
        // Application.Exit() stalled in headless CI runs with the trimmed Windows App SDK
        // packages; nothing is left to save (the core writes each task as it is submitted).
        Environment.Exit(0);
    }
}
