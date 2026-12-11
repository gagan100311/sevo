using System.Text.Json;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OpWin;

/// Settings > Voice (mirrors the Mac's VoiceSection): the speech-to-text model (whisper.cpp, downloaded
/// through the network gate like the planner models, with the small voice-activity model alongside),
/// and when Sevo answers out loud.
internal sealed class VoicePanel
{
    private const string ReplyAloudKey = "voiceReplyAloud", SpeechModelKey = "voiceSpeechModel";
    private static readonly (string Value, string Label)[] ReplyChoices =
    [
        ("whenSpoken", "When I speak"),
        ("always", "Always"),
        ("never", "Never"),
    ];

    private readonly Window _owner;
    private readonly DispatcherQueueTimer _timer;
    public StackPanel View { get; } = new() { Spacing = 10 };
    public event Action? Changed;

    public VoicePanel(Window owner)
    {
        _owner = owner;
        _timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        _timer.Interval = TimeSpan.FromMilliseconds(500);
        _timer.Tick += (_, _) => Refresh();
        owner.Closed += (_, _) => _timer.Stop();
        Refresh();
    }

    private static string? Setting(string key)
    {
        var reply = CoreBridge.SettingGet(key);
        return reply.Ok && reply.Root.TryGetProperty("value", out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
    }

    public void Refresh()
    {
        View.Children.Clear();
        View.Children.Add(Ui.Caption($"Hold {Native.TrayHost.ShortcutLabel} and speak, then let go. A short press still opens the Quick Panel. " +
                                     "You can also click the microphone in the panel."));
        var reply = CoreBridge.VoiceModels();
        if (!reply.Ok) { View.Children.Add(Ui.Text(reply.Error ?? "Could not read the speech models.", color: Ui.Red)); return; }
        var offline = CoreBridge.NetworkState() is { Ok: true } n && n.Root.Bool("offline");
        var active = reply.Root.Str("active");
        var running = false;
        foreach (var model in reply.Root.Arr("models"))
        {
            var id = model.Str("id")!;
            var download = model.Obj("download");
            var isRunning = download is { } d && d.Bool("running");
            running |= isRunning;
            var installed = model.Bool("installed") && !isRunning;
            UIElement action;
            if (installed && id == active) action = Ui.Row(Ui.Icon("", Ui.Green), Ui.Text("In use", color: Ui.Green, wrap: false));
            else if (installed) action = Ui.Button("Use", () => { CoreBridge.SettingSet(SpeechModelKey, id); Refresh(); });
            else if (isRunning) action = Ui.Button("Cancel", () => { CoreBridge.ModelCancel(id); Refresh(); });
            else
            {
                var button = Ui.Button(download is null ? "Download…" : "Try Again…", () => _ = Download(model, reply.Root.Str("vad")), accent: true);
                button.IsEnabled = !offline;
                action = button;
            }
            var lines = new StackPanel { Spacing = 4 };
            lines.Children.Add(Ui.Split(Ui.Text(model.Str("name") + (model.Bool("isDefault") ? " (default)" : ""), bold: true), action));
            lines.Children.Add(Ui.Caption($"{Ui.Gb(model.GetProperty("bytes").GetInt64())} · {model.Str("licence")} · {model.Str("source")}"));
            if (download is { } state)
            {
                if (isRunning) lines.Children.Add(new ProgressBar { Maximum = 1, Value = state.GetProperty("fraction").GetDouble() });
                lines.Children.Add(Ui.Caption(state.Str("text") ?? "", state.Str("text")?.StartsWith("Stopped") == true ? Ui.Red : null));
            }
            View.Children.Add(Ui.Card(lines));
        }
        if (!reply.Root.Bool("engine")) View.Children.Add(Ui.Caption("This build has no speech engine.", Ui.Red));

        var replies = new ComboBox { Header = "Answer out loud", MinWidth = 220 };
        var current = Setting(ReplyAloudKey) ?? "whenSpoken";
        foreach (var (value, label) in ReplyChoices)
        {
            replies.Items.Add(new ComboBoxItem { Content = label, Tag = value });
            if (value == current) replies.SelectedIndex = replies.Items.Count - 1;
        }
        replies.SelectionChanged += (_, _) =>
        {
            if (replies.SelectedItem is ComboBoxItem { Tag: string value }) CoreBridge.SettingSet(ReplyAloudKey, value);
        };
        View.Children.Add(replies);
        View.Children.Add(Ui.Caption("Speech is turned into text on this PC. Audio is never saved or sent. Replies use the Windows voice " +
                                     "chosen in Settings > Time & language > Speech. A step that can't be undone always needs a click on the card."));
        if (running) _timer.Start(); else _timer.Stop();
    }

    private async Task Download(JsonElement model, string? vad)
    {
        var body = $"Licence: {model.Str("licence")} ({model.Str("licenceURL")})\n" +
                   $"Source: {model.Str("source")}\n" +
                   $"Size: {Ui.Gb(model.GetProperty("bytes").GetInt64())}. " +
                   (vad is null ? "" : "The small Silero voice-activity model (MIT licence, under 1 MB) comes with it. ") +
                   "Every file is checked against its SHA-256 fingerprint before use, and each request appears in Network Activity.";
        if (!await Ui.Confirm(_owner, $"Download {model.Str("name")}?", body, "Accept Licence and Download")) return;
        var reply = CoreBridge.ModelDownload(model.Str("id")!, licenceAccepted: true);
        if (!reply.Ok) View.Children.Insert(0, Ui.Text(reply.Error ?? "Could not start the download.", color: Ui.Red));
        else Refresh();
        Changed?.Invoke();
    }
}
