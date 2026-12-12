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
    private TaskWindow? _task;
    private SettingsWindow? _settings;
    private NetworkWindow? _network;
    private RecoveryWindow? _recovery;
    private FirstRunWindow? _firstRun;
    private VoiceController? _voice;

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
        CoreBridge.Configure();
        TaskFolder.EnsureDefault();
        KnowledgeWatcher.Shared.Start();

        // Built once and kept hidden, so opening it is a show, not a build.
        _panel = new QuickPanelWindow();
        _panel.Submitted += RunTask;
        _voice = new VoiceController(_panel, () => _task);
        _panel.Voice = _voice;

        _tray = new TrayHost();
        _tray.OpenQuickPanel += () => _panel.Toggle(QuickPanelWindow.Trigger.Menu);
        // Hold to talk, tap to open or close the panel (the core tells a tap from a hold).
        _tray.HotKeyPressed += () => _voice.ShortcutDown();
        _tray.OpenWorkspace += ShowWorkspace;
        _tray.OpenAbout += ShowAbout;
        _tray.OpenLastTask += () => { if (_task is not null) Ui.Activate(_task); };
        _tray.HasLastTask = () => _task?.HasRun == true;
        _tray.OpenSettings += ShowSettings;
        _tray.OpenNetworkActivity += ShowNetwork;
        _tray.OpenRecovery += () => ShowRecovery(null);
        _tray.OpenFirstRun += ShowFirstRun;
        _tray.CheckForUpdates += Updater.CheckNow;
        _tray.HasUpdater = () => Updater.IsAvailable;
        _tray.Quit += Quit;
        _tray.LastOpenMs = () => _panel.LastOpenMs;
        _tray.Start();

        if (_args.Contains("--show-panel"))
        {
            _panel.Show(QuickPanelWindow.Trigger.Menu); // For screenshots.
        }

        // Headless runs (benchmark, screenshot) skip the welcome window.
        if (!_args.Any(a => a.StartsWith("--")) && FirstRunWindow.ShouldShow())
        {
            ShowFirstRun();
        }

        // Installed release builds only; headless runs (self-test, benchmark) never check.
        if (!_args.Any(a => a.StartsWith("--")))
        {
            Updater.ShutdownRequested += Quit;
            Updater.Start();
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

    /// Runs a Quick Panel request: the task window plans it, asks for confirmation when the core wants
    /// one, and shows the result with Undo.
    private void RunTask(string request, bool spoken)
    {
        if (_task is null || _task.IsClosed)
        {
            _task = new TaskWindow { Voice = _voice };
            _task.Changed += () => { _workspace?.Reload(); _recovery?.Reload(); };
            _task.OpenRecovery += ShowRecovery;
        }
        _task.Start(request, spoken);
        _workspace?.Reload();
    }

    private void ShowSettings()
    {
        if (_settings is null)
        {
            _settings = new SettingsWindow();
            _settings.OpenNetworkActivity += ShowNetwork;
            _settings.OpenRecovery += () => ShowRecovery(null);
            _settings.Closed += (_, _) => _settings = null;
        }
        Ui.Activate(_settings);
    }

    private void ShowNetwork()
    {
        if (_network is null)
        {
            _network = new NetworkWindow();
            _network.Closed += (_, _) => _network = null;
        }
        _network.Reload();
        Ui.Activate(_network);
    }

    /// The Recovery Centre; `taskId` selects a task (from the task window's "See in Recovery").
    private void ShowRecovery(string? taskId)
    {
        if (_recovery is null)
        {
            _recovery = new RecoveryWindow();
            _recovery.Closed += (_, _) => _recovery = null;
            _recovery.Restored += id => _task?.Refresh(id);
        }
        _recovery.Reload(taskId);
        Ui.Activate(_recovery);
    }

    private void ShowFirstRun()
    {
        if (_firstRun is null)
        {
            _firstRun = new FirstRunWindow();
            _firstRun.Closed += (_, _) => _firstRun = null;
        }
        Ui.Activate(_firstRun);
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
        Updater.Stop();
        // Closing windows plus Application.Exit() stalled in headless CI runs with the trimmed Windows App SDK
        // packages; nothing is left to save (the core writes each task as it is submitted).
        Environment.Exit(0);
    }
}
