using System.Text.Json;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using VirtualKey = Windows.System.VirtualKey;

namespace OpWin;

/// The task window (mirrors Apps/OpMac TaskCenter): the request, then progress, a confirmation card
/// when the safety engine wants approval, and the result with Undo. Everything shown comes from the
/// core (op_task_state); the window only reports how the user answered.
internal sealed class TaskWindow : Window
{
    private readonly StackPanel _column;
    private readonly DispatcherQueueTimer _timer;
    private string? _taskId;
    private string _lastJson = "";
    private bool _closed;
    /// The card voice was told about (its step id), so it hears once when it shows and once when it goes.
    private string? _voiceCard;

    /// Push-to-talk: told when a card shows or closes and when the task ends, so a spoken request
    /// gets a spoken reply and a Level 2 card can be answered by voice.
    internal VoiceController? Voice { get; set; }

    public event Action? Changed;
    /// "See in Recovery", or Undo found files changed since: open Recovery at this task.
    public event Action<string>? OpenRecovery;

    /// A task is planning or waiting for an answer.
    public bool IsBusy { get; private set; }
    public bool HasRun => _taskId is not null;

    public TaskWindow()
    {
        _column = Ui.Setup(this, "Sevo Task", 620, 520);
        _timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        _timer.Interval = TimeSpan.FromMilliseconds(150);
        _timer.Tick += (_, _) => Poll();
        // Closing hides the window, so "Last Task" can bring it back with its result and Undo.
        AppWindow.Closing += (sender, e) => { e.Cancel = true; sender.Hide(); };
        Closed += (_, _) => { _closed = true; _timer.Stop(); };
        RenderEmpty();
    }

    public bool IsClosed => _closed;

    /// Plans and runs `request` in the task folder, and shows the window. `spoken`: it came from voice.
    public void Start(string request, bool spoken = false, bool local = false)
    {
        if (IsBusy)
        {
            Ui.Activate(this);
            if (spoken) Voice?.RequestFailed("Sevo is still on the last task.");
            return;
        }
        var reply = CoreBridge.TaskStart(request, spoken: spoken, local: local);
        if (!reply.Ok)
        {
            RenderError(request, reply.Error ?? "Could not start the task.");
            Ui.Activate(this);
            if (spoken) Voice?.RequestFailed(reply.Error ?? "Could not start the task.");
            return;
        }
        _voiceCard = null;
        _taskId = reply["task"].Str("id");
        IsBusy = true;
        Render(reply["task"]);
        _timer.Start();
        Ui.Activate(this);
    }

    private void Poll()
    {
        if (_taskId is null) { _timer.Stop(); return; }
        var reply = CoreBridge.TaskState(_taskId);
        if (!reply.Ok) { _timer.Stop(); return; }
        var json = reply["task"].GetRawText();
        if (json == _lastJson) return;
        Render(reply["task"]);
    }

    private void Render(JsonElement task)
    {
        _lastJson = task.GetRawText();
        var phase = task.Str("phase");
        var wasBusy = IsBusy;
        IsBusy = phase is "loadingModel" or "planning" or "confirming";
        if (!IsBusy) _timer.Stop();
        if (wasBusy != IsBusy) Changed?.Invoke();
        TellVoice(task, phase, finished: wasBusy && !IsBusy);

        _column.Children.Clear();
        Header(task.Str("request") ?? "", task.Str("folder") ?? "");
        switch (phase)
        {
            case "loadingModel": _column.Children.Add(Progress("Loading the model…")); break;
            case "planning": _column.Children.Add(Progress("Working on it…")); break;
            case "confirming":
                if (task.Obj("card") is { } card) _column.Children.Add(ConfirmationCard(card));
                break;
            default:
                if (task.Obj("outcome") is { } outcome) _column.Children.Add(ResultCard(task, outcome, phase == "undone"));
                break;
        }
        Footer();
    }

    private void TellVoice(JsonElement task, string? phase, bool finished)
    {
        if (Voice is null || _taskId is null) return;
        var card = phase == "confirming" ? task.Obj("card")?.Str("stepId") : null;
        if (card != _voiceCard)
        {
            if (_voiceCard is not null) Voice.CardClosed();
            _voiceCard = card;
            if (card is not null) Voice.CardShown(_taskId);
        }
        if (finished && phase == "done") Voice.TaskFinished(_taskId);
    }

    /// After a spoken answer to the card: picks the run up again.
    public void Resume()
    {
        if (_taskId is null) return;
        Poll();
        if (IsBusy) _timer.Start();
    }

    /// A line from voice ("This one needs a click on the card…") above the card.
    public void ShowVoiceNote(string text)
    {
        _column.Children.Insert(Math.Min(2, _column.Children.Count), Ui.Text(text, color: Ui.Coral));
        Ui.Activate(this);
    }

    private void RenderEmpty()
    {
        _column.Children.Clear();
        _column.Children.Add(Ui.Text($"No task yet. Press {Native.TrayHost.ShortcutLabel} and type a request.", color: Ui.Grey));
        Footer();
    }

    private void RenderError(string request, string error)
    {
        _column.Children.Clear();
        Header(request, TaskFolder.Current() ?? "");
        _column.Children.Add(Ui.Text(error, color: Ui.Red));
        Footer();
    }

    private void Header(string request, string folder)
    {
        var header = new StackPanel { Spacing = 2 };
        header.Children.Add(Ui.Text(request, 18, select: true));
        header.Children.Add(Ui.Caption($"In {folder}"));
        _column.Children.Add(header);
        _column.Children.Add(new Border { Height = 1, Background = Ui.Plate });
    }

    private static UIElement Progress(string text) => Ui.Row(Ui.Spinner(), Ui.Text(text, color: Ui.Grey));

    private void Footer()
    {
        var folder = TaskFolder.Current();
        var change = Ui.Button("Change…", async () =>
        {
            if (await TaskFolder.Choose(this) is not null && !IsBusy) { if (_taskId is null) RenderEmpty(); else Poll(); }
        });
        change.IsEnabled = !IsBusy;
        _column.Children.Add(Ui.Row(Ui.Caption($"Task folder: {(folder is null ? "not set" : Path.GetFileName(folder.TrimEnd('\\')))}"), change));
    }

    // MARK: Confirmation card

    private UIElement ConfirmationCard(JsonElement card)
    {
        var level = card.TryGetProperty("riskLevel", out var l) ? l.GetInt32() : 2;
        var clickOnly = card.Bool("clickOnly");
        var body = new StackPanel { Spacing = 10 };
        body.Children.Add(Ui.Text($"{card.Str("title")}?", 16, bold: true));
        foreach (var group in card.Arr("groups"))
        {
            var g = new StackPanel { Spacing = 2 };
            g.Children.Add(Ui.Text($"{group.Str("label")} ({group.GetProperty("count").GetInt32()})", bold: true));
            foreach (var sample in group.Arr("samples")) g.Children.Add(Ui.Mono(sample.GetString() ?? ""));
            var more = group.GetProperty("more").GetInt32();
            if (more > 0) g.Children.Add(Ui.Caption($"and {more} more"));
            body.Children.Add(g);
        }
        foreach (var c in card.Arr("consequences")) body.Children.Add(Ui.Text("• " + c.GetString()));
        var sources = card.Arr("untrustedSources").Select(s => s.GetString()).ToList();
        if (sources.Count > 0)
        {
            body.Children.Add(Ui.Row(Ui.Icon("", Ui.Amber),
                Ui.Text($"Part of this came from content Sevo read ({string.Join(", ", sources)}), not from you. Check it before you confirm.", color: Ui.Amber)));
        }
        var irreversible = card.Bool("irreversible");
        body.Children.Add(Ui.Text(card.Str("recoveryText") ?? "", color: irreversible ? Ui.Red : Ui.Grey));

        var cancel = Ui.Button("Cancel", () => Answer(false, byClick: true));
        cancel.KeyboardAccelerators.Add(new KeyboardAccelerator { Key = VirtualKey.Escape });
        UIElement confirm;
        if (clickOnly)
        {
            // Level 3: only a pointer tap on the card counts. A Border raises Tapped for mouse, pen and
            // touch only (never for Enter or Space) and takes no keyboard focus. The core also refuses
            // anything but a click for this card.
            var tap = new Border
            {
                Background = Ui.Red, CornerRadius = new CornerRadius(4), Padding = new Thickness(16, 6, 16, 6),
                Child = Ui.Text("Confirm", bold: true, wrap: false),
            };
            tap.Tapped += (_, e) =>
            {
                if (e.PointerDeviceType is PointerDeviceType.Mouse or PointerDeviceType.Pen or PointerDeviceType.Touch)
                    Answer(true, byClick: true);
            };
            confirm = tap;
            body.Children.Add(Ui.Caption("Click Confirm to go ahead. The keyboard can't confirm this step."));
        }
        else
        {
            var button = Ui.Button("Confirm", () => Answer(true, byClick: true), accent: true);
            var enter = new KeyboardAccelerator { Key = VirtualKey.Enter };
            enter.Invoked += (_, e) => { e.Handled = true; Answer(true, byClick: false); };
            button.KeyboardAccelerators.Add(enter);
            confirm = button;
        }
        var buttons = Ui.Row(cancel, confirm);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        body.Children.Add(buttons);
        return Ui.Card(body, level >= 3 ? Ui.Red : Ui.Coral);
    }

    private void Answer(bool approve, bool byClick)
    {
        if (_taskId is null) return;
        var reply = CoreBridge.TaskAnswer(_taskId, approve, byClick);
        if (!reply.Ok)
        {
            _column.Children.Insert(Math.Min(2, _column.Children.Count), Ui.Text(reply.Error ?? "Could not send the answer.", color: Ui.Red));
            return;
        }
        Render(reply["task"]);
        _timer.Start();
    }

    /// After a restore from Recovery: re-read the task, if it is the one shown.
    public void Refresh(string taskId)
    {
        if (_taskId != taskId) return;
        var reply = CoreBridge.TaskState(taskId);
        if (reply.Ok) Render(reply["task"]);
    }

    // MARK: Result card

    private UIElement ResultCard(JsonElement task, JsonElement outcome, bool undone)
    {
        var body = new StackPanel { Spacing = 10 };
        if (outcome.Str("error") is { } error) body.Children.Add(Ui.Text(error, color: Ui.Red, select: true));
        if (outcome.Str("answer") is { } answer) body.Children.Add(Ui.Text(answer, select: true));
        var sources = outcome.Arr("sources").ToList();
        if (sources.Count > 0)
        {
            var list = new StackPanel { Spacing = 4 };
            list.Children.Add(Ui.Caption("Sources"));
            for (var n = 0; n < sources.Count; n++)
            {
                var path = sources[n].Str("path") ?? "";
                var full = Path.IsPathRooted(path) ? path : Path.Combine(task.Str("folder") ?? "", path);
                var show = Ui.Button("Show in Explorer", () => KnowledgeWatcher.ShowInExplorer(full));
                list.Children.Add(Ui.Split(Ui.Text($"[{n + 1}] {sources[n].Str("label")}", wrap: false), show));
            }
            body.Children.Add(list);
        }
        foreach (var step in outcome.Arr("steps"))
        {
            var status = step.Str("status");
            var (glyph, color) = status switch
            {
                "ran" => ("", Ui.Green),
                "declined" or "notRun" => ("", Ui.Grey),
                _ => ("", Ui.Red),
            };
            var lines = new StackPanel { Spacing = 1 };
            lines.Children.Add(Ui.Mono(step.Str("tool") ?? "", new SolidColorBrush(Microsoft.UI.Colors.White)));
            if (step.Str("detail") is { } detail) lines.Children.Add(Ui.Caption(detail));
            body.Children.Add(Ui.Row(Ui.Icon(glyph, color), lines));
        }
        if (outcome.Str("deterministic") is not null) body.Children.Add(Ui.Caption("Done on this PC without the model."));
        else if (task.Str("networkModel") is { } networkModel) body.Children.Add(Ui.Caption($"Planned with {networkModel} on your network."));
        // No silent fallback: an unreachable network model stops the task and offers this instead.
        if (outcome.Str("error") is not null && task.Str("networkModel") is not null && LocalModelInstalled())
        {
            var request = task.Str("request") ?? "";
            var local = Ui.Button("Run on this PC instead", () => Start(request, local: true));
            local.HorizontalAlignment = HorizontalAlignment.Right;
            body.Children.Add(local);
        }
        if (task.Str("undoText") is { } undoText) body.Children.Add(Ui.Text(undoText));
        var buttons = Ui.Row();
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        if (task.Str("id") is { } id) buttons.Children.Add(Ui.Button("See in Recovery", () => OpenRecovery?.Invoke(id)));
        if (outcome.Bool("canUndo") && !undone)
        {
            var undoing = task.Bool("undoing");
            var undo = Ui.Button(undoing ? "Undoing…" : "Undo", Undo);
            undo.IsEnabled = !undoing;
            buttons.Children.Add(undo);
        }
        body.Children.Add(buttons);
        return Ui.Card(body);
    }

    private static bool LocalModelInstalled() =>
        CoreBridge.Models() is { Ok: true } m && m.Root.Arr("models").Any(x => x.Bool("installed"));

    private void Undo()
    {
        if (_taskId is null) return;
        var reply = CoreBridge.TaskUndo(_taskId);
        if (reply.Ok)
        {
            Render(reply["task"]);
            // A file changed since the task: the user chooses per file in Recovery.
            if (reply["task"].Bool("needsRecovery")) OpenRecovery?.Invoke(_taskId);
        }
        else _column.Children.Insert(Math.Min(2, _column.Children.Count), Ui.Text(reply.Error ?? "Could not undo.", color: Ui.Red));
        Changed?.Invoke();
    }
}

/// The folder Sevo plans and changes files in (the `taskFolder` setting). Documents until the user picks another.
internal static class TaskFolder
{
    public static string? Current()
    {
        var reply = CoreBridge.SettingGet("taskFolder");
        var value = reply.Ok && reply.Root.TryGetProperty("value", out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
        return string.IsNullOrEmpty(value) ? null : value;
    }

    /// At launch: Documents when nothing is set yet, as on the Mac.
    public static void EnsureDefault()
    {
        if (Current() is not null) return;
        var documents = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
        if (Directory.Exists(documents)) CoreBridge.SettingSet("taskFolder", documents);
    }

    public static async Task<string?> Choose(Window owner)
    {
        var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.DocumentsLibrary };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(owner));
        var folder = await picker.PickSingleFolderAsync();
        if (folder is null) return null;
        var reply = CoreBridge.SettingSet("taskFolder", folder.Path);
        return reply.Ok ? folder.Path : null;
    }
}
