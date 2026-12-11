using System.Text.Json;
using Microsoft.UI.Dispatching;
using OpWin.Native;

namespace OpWin;

/// Push-to-talk on Windows (mirrors Apps/OpMac VoiceCenter). The core's VoiceSession decides what
/// each key, click, transcript and card means; this class only feeds it events and performs the
/// effects it returns: open the panel, open or close the microphone, speak, show a hint.
///
/// Hold Ctrl+Alt+Space to talk, release to send. A short tap still opens or closes the panel, and
/// the microphone never opens for a tap (the core opens it only once the hold passes 300 ms).
/// RegisterHotKey reports only the press, so the release is seen by polling the Space key.
internal sealed class VoiceController
{
    private readonly QuickPanelWindow _panel;
    private readonly Func<TaskWindow?> _task;
    private readonly DispatcherQueue _ui;
    private readonly DispatcherQueueTimer _ticker;
    private readonly MicCapture _mic = new();
    private readonly SystemVoice _voice = new();
    private bool _shortcutHeld;
    private bool _panelWasVisible;
    private bool _pressStoppedSpeech;
    private string _state = "idle";

    public VoiceController(QuickPanelWindow panel, Func<TaskWindow?> task)
    {
        _panel = panel;
        _task = task;
        _ui = DispatcherQueue.GetForCurrentThread();
        _ticker = _ui.CreateTimer();
        _ticker.Interval = TimeSpan.FromMilliseconds(20);
        _ticker.Tick += (_, _) => Tick();
        _voice.Finished += () => _ui.TryEnqueue(() => Send("speechFinished"));
        _mic.Level += level => _ui.TryEnqueue(() => _panel.SetVoiceLevel(level));
    }

    private static long Now => Environment.TickCount64;

    public bool IsListening => _state == "listening";

    /// The global shortcut went down (WM_HOTKEY).
    public void ShortcutDown()
    {
        _panelWasVisible = _panel.IsVisible;
        _pressStoppedSpeech = _state == "speaking";
        _shortcutHeld = true;
        Send("shortcutDown", Now);
        _ticker.Start();
    }

    public void MicClicked()
    {
        Send("micClicked", Now);
        _ticker.Start();
    }

    /// Escape in the panel. True when voice used it (stopped listening or speaking).
    public bool Escape() => Send("escape") > 0;

    public void TypedRequestStarted() => Send("typedRequestStarted");
    public void CardShown(string taskId) => Send("confirmationShown", taskId: taskId);
    public void CardClosed() => Send("confirmationClosed");
    public void TaskFinished(string taskId) => Send("taskFinished", taskId: taskId);

    /// A request that never became a task (no folder, say): the message is read out if replies are spoken.
    public void RequestFailed(string message)
    {
        var reply = CoreBridge.VoiceEvent("{\"type\":\"taskFinished\",\"failed\":true,\"answer\":"
            + JsonSerializer.Serialize(message, BridgeJson.Default.String) + "}");
        if (reply.Ok) Perform(reply);
    }

    private void Tick()
    {
        if (_shortcutHeld && (Win32.GetAsyncKeyState((int)Win32.VK_SPACE) & 0x8000) == 0)
        {
            _shortcutHeld = false;
            Send("shortcutUp", Now);
        }
        Send("tick", Now);
        if (!_shortcutHeld && _state is not ("pressed" or "listening")) _ticker.Stop();
    }

    /// Sends one event and performs the effects. Returns how many effects there were.
    private int Send(string type, long? ms = null, string? taskId = null)
    {
        var reply = CoreBridge.VoiceEvent(type, ms, taskId);
        if (!reply.Ok) return 0;
        return Perform(reply);
    }

    private int Perform(CoreBridge.Reply reply)
    {
        _state = reply.Root.Str("state") ?? _state;
        var effects = reply.Root.Arr("effects").ToList();
        foreach (var effect in effects) Perform(effect);
        _panel.SetListening(_state == "listening", _state == "transcribing");
        return effects.Count;
    }

    private void Perform(JsonElement effect)
    {
        switch (effect.Str("type"))
        {
            case "openPanel":
                if (!_panel.IsVisible) _panel.Show(QuickPanelWindow.Trigger.HotKey);
                break;
            case "startCapture":
                if (!_mic.Start()) Send("micUnavailable");
                break;
            case "stopCapture":
                _mic.Stop(); // flushes the last buffers to the core first
                if (effect.Bool("send")) Transcribe();
                break;
            case "submitRequest":
                _panel.SubmitSpoken(effect.Str("text") ?? "");
                break;
            case "speak":
                _voice.Speak(effect.Str("text") ?? "");
                break;
            case "stopSpeaking":
                _voice.Stop();
                break;
            case "approved" or "declined":
                _task()?.Resume();
                break;
            case "hint":
                var text = effect.Str("text") ?? "";
                if (_task() is { IsBusy: true } task && !_panel.IsVisible) task.ShowVoiceNote(text);
                else _panel.ShowVoiceHint(text);
                break;
            case "tap":
                // As before voice: a tap toggles the panel. A tap that only stopped speech leaves it.
                if (_panelWasVisible && !_pressStoppedSpeech) _panel.Hide();
                break;
        }
    }

    /// whisper.cpp runs on a worker thread; its effects come back to the UI thread.
    private void Transcribe()
    {
        Task.Run(() =>
        {
            var reply = CoreBridge.VoiceTranscribe();
            _ui.TryEnqueue(() => { if (reply.Ok) Perform(reply); });
        });
    }
}
