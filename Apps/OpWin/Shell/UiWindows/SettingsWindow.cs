using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Win32;

namespace OpWin;

/// Settings (mirrors Apps/OpMac SettingsView): task folder, knowledge, models, voice, Offline, start at sign-in, updates.
internal sealed class SettingsWindow : Window
{
    private readonly StackPanel _column;
    public event Action? OpenNetworkActivity;
    public event Action? OpenRecovery;

    public SettingsWindow()
    {
        _column = Ui.Setup(this, "Sevo Settings", 680, 760);
        Build();
    }

    private void Build()
    {
        _column.Children.Clear();
        _column.Children.Add(Ui.Heading("Settings"));

        // Tasks
        _column.Children.Add(Ui.Section("Tasks"));
        var folder = TaskFolder.Current() ?? "Not set";
        _column.Children.Add(Ui.Split(Ui.Text(folder, color: Ui.Grey, wrap: false),
            Ui.Button("Change…", async () => { if (await TaskFolder.Choose(this) is not null) Build(); })));
        _column.Children.Add(Ui.Caption("Sevo plans and changes files only inside this folder. Changes go through the safety engine, " +
                                        "and most can be undone from the result. Items you move to the trash go to Sevo's own Trash folder " +
                                        "in your data folder, so Undo can put them back."));

        // Knowledge
        _column.Children.Add(Ui.Section("Knowledge"));
        _column.Children.Add(new KnowledgePanel(this).View);

        // Models
        _column.Children.Add(Ui.Section("Models"));
        var models = new ModelsPanel(this, defaultOnly: false);
        models.Changed += Build;
        _column.Children.Add(models.View);

        // Voice
        _column.Children.Add(Ui.Section("Voice"));
        var voice = new VoicePanel(this);
        voice.Changed += Build;
        _column.Children.Add(voice.View);

        // Network
        _column.Children.Add(Ui.Section("Network"));
        var offline = new ToggleSwitch
        {
            Header = "Offline",
            OnContent = "On: Sevo makes no network requests",
            OffContent = "Off: only model downloads (and web lookup, when you use it) go out",
            IsOn = CoreBridge.NetworkState() is { Ok: true } n && n.Root.Bool("offline"),
        };
        offline.Toggled += (_, _) => { CoreBridge.SetOffline(offline.IsOn); models.Refresh(); };
        _column.Children.Add(offline);
        _column.Children.Add(Ui.Button("Network Activity…", () => OpenNetworkActivity?.Invoke()));

        // Recovery
        _column.Children.Add(Ui.Section("Recovery"));
        _column.Children.Add(RecoveryWindow.RetentionControls(this, Build));
        _column.Children.Add(Ui.Button("Open Recovery…", () => OpenRecovery?.Invoke()));

        // Startup
        _column.Children.Add(Ui.Section("Startup"));
        var startup = new ToggleSwitch { Header = "Start Sevo when I sign in", IsOn = StartupEntry.IsOn };
        startup.Toggled += (_, _) => StartupEntry.Set(startup.IsOn);
        _column.Children.Add(startup);
    }
}

/// "Start when I sign in": the same per-user Run entry the installer's option writes.
internal static class StartupEntry
{
    private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string Name = "Sevo";

    public static bool IsOn
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(Key);
            return key?.GetValue(Name) is string;
        }
    }

    public static void Set(bool on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(Key);
        if (on) key.SetValue(Name, $"\"{Environment.ProcessPath}\"");
        else key.DeleteValue(Name, throwOnMissingValue: false);
    }
}
