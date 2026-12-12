using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Dispatching;
using OpWin.Native;

namespace OpWin;

/// Auto-updates for the Windows edition: WinSparkle 0.9.4, gated by Sevo (Gagan, 2026-12-09), the
/// counterpart of the Mac's Sparkle UpdateController.
///
/// WinSparkle opens its own connections, so its bytes do not pass through NetworkGate. Instead:
/// - WinSparkle never checks on its own (its automatic checks are off); Sevo starts every check, and
///   asks the core first (op_updater_check: the gate's policy, so Offline, HTTPS and the updater's
///   hosts github.com and githubusercontent.com). A refusal is logged as blocked;
/// - every check and every downloaded installer is written to Network Activity, labelled as the
///   updater's;
/// - automatic checks (once a day) start only after the user said yes, asked once on the second
///   launch, as Sparkle does on the Mac; Settings can change it;
/// - the feed and installers are signed with the same EdDSA key as the Mac's Sparkle feed.
/// See docs/network-boundary.md. The updater exists only in installed release builds, which carry
/// updater.json (written by scripts/package.ps1) and WinSparkle.dll next to the exe.
internal static class Updater
{
    private const string Dll = "WinSparkle.dll";
    private const string AutoKey = "updaterAutoCheck";
    private const string LastKey = "updaterLastCheck";
    private const string Purpose = "Check for updates";
    private static readonly TimeSpan Interval = TimeSpan.FromHours(24);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_init();
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_cleanup();
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern void win_sparkle_set_appcast_url([MarshalAs(UnmanagedType.LPStr)] string url);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int win_sparkle_set_eddsa_public_key([MarshalAs(UnmanagedType.LPStr)] string key);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
    private static extern void win_sparkle_set_app_details(string company, string app, string version);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern void win_sparkle_set_registry_path([MarshalAs(UnmanagedType.LPStr)] string path);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern void win_sparkle_set_automatic_check_for_updates(int state);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_check_update_with_ui();
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_check_update_without_ui();

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate void Callback();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int IntCallback();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int InstallerCallback([MarshalAs(UnmanagedType.LPWStr)] string path);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_set_error_callback(Callback cb);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_set_can_shutdown_callback(IntCallback cb);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_set_shutdown_request_callback(Callback cb);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_set_did_find_update_callback(Callback cb);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern void win_sparkle_set_did_not_find_update_callback(Callback cb);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern void win_sparkle_set_user_run_installer_callback(InstallerCallback cb);

    // Kept in fields: WinSparkle calls them from its own thread for the app's lifetime.
    private static readonly Callback OnError = () => Finish("failed", "WinSparkle could not check (network or feed error)");
    private static readonly Callback OnFound = () => Finish("completed", "An update is available");
    private static readonly Callback OnNotFound = () => Finish("completed", "No update");
    private static readonly IntCallback OnCanShutdown = () => 1;
    private static readonly Callback OnShutdown = () => _dispatcher?.TryEnqueue(() => ShutdownRequested?.Invoke());
    private static readonly InstallerCallback OnInstaller = path =>
    {
        // The installer has been downloaded and its EdDSA signature checked; WinSparkle runs it.
        CoreBridge.UpdaterLog("Download update", _feed, "completed", Path.GetFileName(path), 0);
        return 0;
    };

    private static string? _feed;
    private static DispatcherQueue? _dispatcher;
    private static DispatcherQueueTimer? _timer;
    private static readonly object Gate = new();
    private static Stopwatch? _running;

    /// The app quits so the installer can replace its files.
    public static event Action? ShutdownRequested;

    public static bool IsAvailable { get; private set; }
    public static string Version { get; private set; } = "development";
    public static string? LastResult { get; private set; }

    public record Config(string FeedUrl, string PublicKey, string Version, string AppName, string Publisher);

    public static Config? ReadConfig(string folder)
    {
        var file = Path.Combine(folder, "updater.json");
        if (!File.Exists(file) || !File.Exists(Path.Combine(folder, Dll))) return null;
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(file));
            var root = doc.RootElement;
            var feed = root.Str("feedUrl");
            var key = root.Str("publicKey");
            var version = root.Str("version");
            return string.IsNullOrEmpty(feed) || string.IsNullOrEmpty(key) || string.IsNullOrEmpty(version)
                ? null : new Config(feed, key, version, root.Str("appName") ?? "Sevo", root.Str("publisher") ?? "Sevo");
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// Call once on the UI thread after the core opened.
    public static void Start()
    {
        if (IsAvailable) return;
        var config = ReadConfig(AppContext.BaseDirectory);
        if (config is null) return;
        try
        {
            win_sparkle_set_app_details(config.Publisher, config.AppName, config.Version);
            win_sparkle_set_appcast_url(config.FeedUrl);
            if (win_sparkle_set_eddsa_public_key(config.PublicKey) != 1) return;
            win_sparkle_set_registry_path($"Software\\{config.AppName}\\WinSparkle");
            // Sevo starts every check itself (after asking the core), so WinSparkle never does.
            win_sparkle_set_automatic_check_for_updates(0);
            win_sparkle_set_error_callback(OnError);
            win_sparkle_set_did_find_update_callback(OnFound);
            win_sparkle_set_did_not_find_update_callback(OnNotFound);
            win_sparkle_set_can_shutdown_callback(OnCanShutdown);
            win_sparkle_set_shutdown_request_callback(OnShutdown);
            win_sparkle_set_user_run_installer_callback(OnInstaller);
            win_sparkle_init();
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return;
        }
        _feed = config.FeedUrl;
        Version = config.Version;
        IsAvailable = true;
        _dispatcher = DispatcherQueue.GetForCurrentThread();
        _timer = _dispatcher.CreateTimer();
        _timer.Interval = TimeSpan.FromHours(1);
        _timer.Tick += (_, _) => CheckIfDue();
        _timer.Start();
        AskOnceAboutAutomaticChecks();
        CheckIfDue();
    }

    public static void Stop()
    {
        _timer?.Stop();
        if (IsAvailable) win_sparkle_cleanup();
        IsAvailable = false;
    }

    /// Null until the user answered.
    public static bool? AutomaticallyChecks
    {
        get => CoreBridge.SettingGet(AutoKey) is { Ok: true } r ? r.Root.Str("value") switch
        {
            "true" => true,
            "false" => false,
            _ => null,
        } : null;
        set => CoreBridge.SettingSet(AutoKey, value == true ? "true" : "false");
    }

    /// "Check for Updates…": shows WinSparkle's progress window, or says why Sevo will not check.
    public static void CheckNow() => Check(withUi: true);

    private static void CheckIfDue()
    {
        if (AutomaticallyChecks != true) return;
        var last = CoreBridge.SettingGet(LastKey) is { Ok: true } r && DateTimeOffset.TryParse(r.Root.Str("value"), out var t)
            ? t : DateTimeOffset.MinValue;
        if (DateTimeOffset.UtcNow - last >= Interval) Check(withUi: false);
    }

    private static void Check(bool withUi)
    {
        if (!IsAvailable || _feed is null) return;
        var answer = CoreBridge.UpdaterCheck(_feed, Purpose);
        if (!answer.Ok || !answer.Root.Bool("allowed"))
        {
            var text = answer.Ok ? answer.Root.Str("text") ?? "The update check was blocked." : answer.Error ?? "The update check failed.";
            LastResult = "Blocked: " + text;
            if (withUi) Win32.MessageBox(IntPtr.Zero, text, "Check for Updates", Win32.MB_OK | Win32.MB_ICONINFORMATION | Win32.MB_SETFOREGROUND);
            return;
        }
        if (withUi && !System.Net.NetworkInformation.NetworkInterface.GetIsNetworkAvailable())
        {
            Win32.MessageBox(IntPtr.Zero, "This PC isn't connected to the internet. Sevo will check for updates when you're back online.",
                             "Check for Updates", Win32.MB_OK | Win32.MB_ICONINFORMATION | Win32.MB_SETFOREGROUND);
            return;
        }
        lock (Gate) _running = Stopwatch.StartNew();
        CoreBridge.SettingSet(LastKey, DateTimeOffset.UtcNow.ToString("O"));
        if (withUi) win_sparkle_check_update_with_ui();
        else win_sparkle_check_update_without_ui();
    }

    private static void Finish(string outcome, string detail)
    {
        Stopwatch? running;
        lock (Gate) { running = _running; _running = null; }
        if (running is null) return; // One entry per check.
        CoreBridge.UpdaterLog(Purpose, _feed, outcome, detail, running.Elapsed.TotalMilliseconds);
        LastResult = $"{detail} ({DateTime.Now:g})";
    }

    /// Like Sparkle on the Mac: nothing is checked automatically until the user agrees, asked once
    /// on the second launch (the first one belongs to the welcome window).
    private static void AskOnceAboutAutomaticChecks()
    {
        if (AutomaticallyChecks is not null) return;
        var welcomed = CoreBridge.SettingGet("firstRunCompleted") is { Ok: true } r && r.Root.Str("value") == "true";
        if (!welcomed) return;
        _dispatcher?.TryEnqueue(() =>
        {
            var yes = Win32.MessageBox(IntPtr.Zero,
                "Should Sevo check for updates automatically?\n\nOnce a day it asks GitHub whether a newer version exists. " +
                "Nothing about you or your files is sent, Offline stops it, and each check shows in Network Activity. " +
                "You can change this in Settings.",
                "Check for Updates", Win32.MB_YESNO | Win32.MB_ICONQUESTION | Win32.MB_SETFOREGROUND) == Win32.IDYES;
            AutomaticallyChecks = yes;
            if (yes) CheckIfDue();
        });
    }
}
