using System.Runtime.InteropServices;

namespace OpWin.Native;

/// Notification-area icon, its menu, and the global Quick Panel shortcut
/// (Ctrl+Alt+Space). Uses a hidden Win32 window on the UI thread, so callbacks
/// arrive on the UI thread through WinUI's message loop.
///
/// Why Ctrl+Alt+Space: Alt+Space opens every window's system menu and Win+Alt+Space
/// belongs to PowerToys. The Mac edition uses Option+Space.
internal sealed class TrayHost : IDisposable
{
    public event Action? OpenQuickPanel;
    public event Action? HotKeyPressed;
    public event Action? OpenWorkspace;
    public event Action? OpenAbout;
    public event Action? OpenLastTask;
    public event Action? OpenSettings;
    public event Action? OpenNetworkActivity;
    public event Action? OpenRecovery;
    public event Action? OpenFirstRun;
    public event Action? CheckForUpdates;
    /// "Check for Updates…" appears only in builds with the updater.
    public Func<bool>? HasUpdater { get; set; }
    public event Action? Quit;
    /// The menu offers "Last Task" once a task has run since launch.
    public Func<bool>? HasLastTask { get; set; }
    public Func<double?>? LastOpenMs { get; set; }

    public const string ShortcutLabel = "Ctrl+Alt+Space";

    private const int HotKeyId = 0x4F50; // "OP"
    private const uint TrayId = 1;
    private const uint WM_APP_TRAY = Win32.WM_APP + 1;
    private const uint CmdOpen = 1, CmdWorkspace = 2, CmdQuit = 3, CmdAbout = 4, CmdLastTask = 5, CmdSettings = 6,
        CmdNetwork = 7, CmdFirstRun = 8, CmdUpdates = 9, CmdRecovery = 10;

    private static readonly string ClassName = "OpWin.TrayHost." + Environment.ProcessId;
    private readonly Win32.WndProc _proc; // Kept alive for the window's lifetime.
    private readonly uint _taskbarCreated;
    private IntPtr _hwnd;
    private bool _hotKeyRegistered;

    public TrayHost()
    {
        _proc = WindowProc;
        _taskbarCreated = Win32.RegisterWindowMessage("TaskbarCreated");
    }

    public void Start()
    {
        var instance = Win32.GetModuleHandle(null);
        var wc = new Win32.WNDCLASSEX
        {
            cbSize = (uint)Marshal.SizeOf<Win32.WNDCLASSEX>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_proc),
            hInstance = instance,
            lpszClassName = ClassName,
        };
        Win32.RegisterClassEx(ref wc);
        _hwnd = Win32.CreateWindowEx(0, ClassName, "Sevo", 0, 0, 0, 0, 0, IntPtr.Zero, IntPtr.Zero, instance, IntPtr.Zero);

        _hotKeyRegistered = Win32.RegisterHotKey(_hwnd, HotKeyId, Win32.MOD_CONTROL | Win32.MOD_ALT | Win32.MOD_NOREPEAT, Win32.VK_SPACE);
        if (!_hotKeyRegistered)
        {
            System.Diagnostics.Debug.WriteLine($"Sevo: could not register {ShortcutLabel} (error {Marshal.GetLastWin32Error()}); another app may be using it");
        }
        AddIcon();
    }

    private void AddIcon()
    {
        var data = IconData();
        data.uFlags = Win32.NIF_MESSAGE | Win32.NIF_ICON | Win32.NIF_TIP;
        data.uCallbackMessage = WM_APP_TRAY;
        data.hIcon = TrayIcon();
        data.szTip = _hotKeyRegistered ? $"Sevo ({ShortcutLabel})" : "Sevo (shortcut unavailable)";
        Win32.Shell_NotifyIcon(Win32.NIM_ADD, ref data);
        data.uVersion = Win32.NOTIFYICON_VERSION_4;
        Win32.Shell_NotifyIcon(Win32.NIM_SETVERSION, ref data);
    }

    private IntPtr _icon;

    /// The app icon at the small-icon size Windows asks for (scaled for the display), from
    /// AppIcon.ico next to the exe; the stock shield if that file is missing.
    private IntPtr TrayIcon()
    {
        if (_icon != IntPtr.Zero) return _icon;
        var path = Path.Combine(AppContext.BaseDirectory, "AppIcon.ico");
        if (File.Exists(path))
        {
            _icon = Win32.LoadImage(IntPtr.Zero, path, Win32.IMAGE_ICON,
                Win32.GetSystemMetrics(Win32.SM_CXSMICON), Win32.GetSystemMetrics(Win32.SM_CYSMICON), Win32.LR_LOADFROMFILE);
        }
        return _icon != IntPtr.Zero ? _icon : Win32.LoadIcon(IntPtr.Zero, Win32.IDI_SHIELD);
    }

    private Win32.NOTIFYICONDATA IconData() => new()
    {
        cbSize = (uint)Marshal.SizeOf<Win32.NOTIFYICONDATA>(),
        hWnd = _hwnd,
        uID = TrayId,
        szTip = "",
        szInfo = "",
        szInfoTitle = "",
    };

    private IntPtr WindowProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == Win32.WM_HOTKEY && wParam.ToInt32() == HotKeyId)
        {
            HotKeyPressed?.Invoke();
            return IntPtr.Zero;
        }
        if (msg == WM_APP_TRAY)
        {
            // NOTIFYICON_VERSION_4: the event is in the low word of lParam.
            switch ((uint)(lParam.ToInt64() & 0xFFFF))
            {
                case Win32.NIN_SELECT:
                case Win32.NIN_KEYSELECT:
                    OpenQuickPanel?.Invoke();
                    break;
                case Win32.WM_CONTEXTMENU:
                    ShowMenu();
                    break;
            }
            return IntPtr.Zero;
        }
        if (msg == _taskbarCreated)
        {
            AddIcon(); // Explorer restarted.
            return IntPtr.Zero;
        }
        return Win32.DefWindowProc(hwnd, msg, wParam, lParam);
    }

    private void ShowMenu()
    {
        var menu = Win32.CreatePopupMenu();
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdOpen, $"Open Quick Panel\t{ShortcutLabel}");
        if (HasLastTask?.Invoke() == true) Win32.AppendMenu(menu, Win32.MF_STRING, CmdLastTask, "Last Task");
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdWorkspace, "Task Workspace");
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdNetwork, "Network Activity");
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdRecovery, "Recovery…");
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdSettings, "Settings…");
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdFirstRun, "Set Up Sevo…");
        if (HasUpdater?.Invoke() == true) Win32.AppendMenu(menu, Win32.MF_STRING, CmdUpdates, "Check for Updates…");
        Win32.AppendMenu(menu, Win32.MF_SEPARATOR, 0, null);
        if (App.StoreError is { } error)
        {
            Win32.AppendMenu(menu, Win32.MF_STRING | Win32.MF_GRAYED, 0, Truncate(error));
        }
        if (LastOpenMs?.Invoke() is double ms)
        {
            Win32.AppendMenu(menu, Win32.MF_STRING | Win32.MF_GRAYED, 0, $"Last panel open: {ms:0} ms");
        }
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdAbout, "About and Acknowledgements");
        Win32.AppendMenu(menu, Win32.MF_STRING, CmdQuit, "Quit Sevo");

        Win32.GetCursorPos(out var point);
        Win32.SetForegroundWindow(_hwnd); // Lets the menu close when the user clicks elsewhere.
        var command = Win32.TrackPopupMenuEx(menu, Win32.TPM_RETURNCMD | Win32.TPM_RIGHTBUTTON, point.X, point.Y, _hwnd, IntPtr.Zero);
        Win32.DestroyMenu(menu);

        switch (command)
        {
            case CmdOpen: OpenQuickPanel?.Invoke(); break;
            case CmdWorkspace: OpenWorkspace?.Invoke(); break;
            case CmdAbout: OpenAbout?.Invoke(); break;
            case CmdLastTask: OpenLastTask?.Invoke(); break;
            case CmdSettings: OpenSettings?.Invoke(); break;
            case CmdNetwork: OpenNetworkActivity?.Invoke(); break;
            case CmdRecovery: OpenRecovery?.Invoke(); break;
            case CmdFirstRun: OpenFirstRun?.Invoke(); break;
            case CmdUpdates: CheckForUpdates?.Invoke(); break;
            case CmdQuit: Quit?.Invoke(); break;
        }
    }

    private static string Truncate(string text) => text.Length <= 60 ? text : text[..57] + "...";

    public void Dispose()
    {
        if (_hwnd == IntPtr.Zero) return;
        var data = IconData();
        Win32.Shell_NotifyIcon(Win32.NIM_DELETE, ref data);
        if (_hotKeyRegistered) Win32.UnregisterHotKey(_hwnd, HotKeyId);
        Win32.DestroyWindow(_hwnd);
        _hwnd = IntPtr.Zero;
        if (_icon != IntPtr.Zero) Win32.DestroyIcon(_icon);
        _icon = IntPtr.Zero;
    }
}
