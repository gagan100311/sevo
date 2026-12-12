using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OpWin;

/// The Recovery Centre (mirrors Apps/OpMac RecoveryView): past tasks with search and state, the
/// selected task's steps, a restore dialog that lists what will happen and asks about each file
/// that changed since, and retention controls. Every decision is the core's (op_recovery_*).
internal sealed class RecoveryWindow : Window
{
    private readonly TextBox _search = new() { PlaceholderText = "Search tasks and files" };
    private readonly StackPanel _list = new() { Spacing = 4 };
    private readonly StackPanel _detail = new() { Spacing = 12 };
    private readonly TextBlock _footer = Ui.Caption("");
    private string? _selected;
    private string? _lastResult;

    /// A restore finished for this task id (the task window refreshes its result).
    public event Action<string>? Restored;

    public RecoveryWindow()
    {
        Title = "Recovery";
        SystemBackdrop = new Microsoft.UI.Xaml.Media.MicaBackdrop();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1040, 680));
        AppIconFile.Apply(AppWindow);

        var grid = new Grid { Padding = new Thickness(20), ColumnSpacing = 20, RowSpacing = 12, RequestedTheme = ElementTheme.Dark };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(360) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        _search.TextChanged += (_, _) => Reload(_selected);
        grid.Children.Add(_search);
        var listScroll = new ScrollViewer { Content = _list };
        Grid.SetRow(listScroll, 1);
        grid.Children.Add(listScroll);
        var detailScroll = new ScrollViewer { Content = _detail };
        Grid.SetRow(detailScroll, 0);
        Grid.SetRowSpan(detailScroll, 2);
        Grid.SetColumn(detailScroll, 1);
        grid.Children.Add(detailScroll);
        Grid.SetRow(_footer, 2);
        Grid.SetColumnSpan(_footer, 2);
        grid.Children.Add(_footer);
        Content = grid;
    }

    public void Reload(string? select = null)
    {
        _selected = select ?? _selected;
        _list.Children.Clear();
        var reply = CoreBridge.RecoveryTasks(_search.Text);
        if (!reply.Ok) { _list.Children.Add(Ui.Text(reply.Error ?? "Could not read the history.", color: Ui.Red)); return; }
        var tasks = reply["tasks"].EnumerateArray().ToList();
        if (tasks.Count == 0) _list.Children.Add(Ui.Caption(string.IsNullOrEmpty(_search.Text) ? "No tasks yet." : "No tasks match."));
        string? group = null;
        foreach (var t in tasks)
        {
            var g = Group(t);
            if (g != group) { _list.Children.Add(Ui.Caption(g)); group = g; }
            _list.Children.Add(Row(t));
        }
        if (_selected is null && tasks.Count > 0) _selected = tasks[0].Str("id");
        RenderDetail();
        if (CoreBridge.RecoveryRetention() is { Ok: true } r)
        {
            var ret = r["retention"];
            var used = ret.TryGetProperty("bytesInUse", out var b) ? b.GetInt64() : 0;
            _footer.Text = $"Restore copies: {Size(used)} of {ret.GetProperty("gigabytes").GetInt32()} GB · kept {ret.GetProperty("days").GetInt32()} days. " +
                           "Items moved to the trash stay in Sevo's Trash folder until their restore window ends.";
        }
    }

    private static string Group(JsonElement t)
    {
        var when = DateTimeOffset.FromUnixTimeMilliseconds((long)(t.GetProperty("createdAt").GetDouble() * 1000)).ToLocalTime();
        var days = (DateTime.Today - when.Date).TotalDays;
        return days < 1 ? "Today" : days < 2 ? "Yesterday" : days < 7 ? "This week" : "Older";
    }

    private UIElement Row(JsonElement t)
    {
        var id = t.Str("id") ?? "";
        var when = DateTimeOffset.FromUnixTimeMilliseconds((long)(t.GetProperty("createdAt").GetDouble() * 1000)).ToLocalTime();
        var lines = new StackPanel { Spacing = 2 };
        lines.Children.Add(Ui.Text(t.Str("request") ?? "", wrap: false));
        lines.Children.Add(Ui.Caption($"{when:t} · {t.Str("stateText")}", StateColor(t.Str("state"))));
        var button = new Button
        {
            Content = lines,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Background = id == _selected ? Ui.Plate : null,
        };
        button.Click += (_, _) => { _selected = id; _lastResult = null; Reload(id); };
        return button;
    }

    private static Microsoft.UI.Xaml.Media.SolidColorBrush StateColor(string? state) => state switch
    {
        "restorable" or "partlyRestorable" => Ui.Coral,
        "notRestorable" => Ui.Amber,
        _ => Ui.Grey,
    };

    private void RenderDetail()
    {
        _detail.Children.Clear();
        if (_selected is null) { _detail.Children.Add(Ui.Caption("Choose a task to see what it changed.")); return; }
        var reply = CoreBridge.RecoveryTask(_selected);
        if (!reply.Ok) { _detail.Children.Add(Ui.Text(reply.Error ?? "Could not read the task.", color: Ui.Red)); return; }
        var t = reply["task"];
        var id = t.Str("id") ?? "";
        var when = DateTimeOffset.FromUnixTimeMilliseconds((long)(t.GetProperty("createdAt").GetDouble() * 1000)).ToLocalTime();
        _detail.Children.Add(Ui.Heading(t.Str("request") ?? ""));
        _detail.Children.Add(Ui.Caption($"{when:g} · {t.Str("stateText")}", StateColor(t.Str("state"))));
        if (_lastResult is not null) _detail.Children.Add(Ui.Text(_lastResult));

        var actions = Ui.Row();
        var state = t.Str("state");
        if (state is "restorable" or "partlyRestorable")
            actions.Children.Add(Ui.Button("Restore Task…", () => _ = Restore(id, null, t.Str("request") ?? ""), accent: true));
        var bytes = t.TryGetProperty("journalBytes", out var jb) ? jb.GetInt64() : 0;
        if (bytes > 0 || t.Arr("steps").Any(s => s.Bool("restorableNow")))
        {
            var forget = Ui.Button("Forget Copies…", async () =>
            {
                // Removing restore copies can't be undone: a click on the dialog's button (Level 3).
                if (!await Ui.Confirm(this, "Forget this task's restore copies?",
                        $"Frees {Size(bytes)}. The task can't be restored afterwards, and items it moved to Sevo's Trash are deleted. This can't be undone.",
                        "Forget Copies")) return;
                CoreBridge.RecoveryForget(id);
                Reload(id);
            });
            ToolTipService.SetToolTip(forget, $"Frees {Size(bytes)}. The task can't be restored afterwards, and items it moved to Sevo's Trash are deleted.");
            actions.Children.Add(forget);
        }
        if (actions.Children.Count > 0) _detail.Children.Add(actions);

        var steps = t.Arr("steps").ToList();
        if (steps.Count == 0) _detail.Children.Add(Ui.Caption("This task changed nothing."));
        foreach (var s in steps)
        {
            var body = new StackPanel { Spacing = 4 };
            var title = s.Str("title") ?? "";
            UIElement right = s.Bool("restorableNow")
                ? Ui.Button("Restore This Step…", () => _ = Restore(id, s.Str("stepId"), title))
                : new TextBlock();
            body.Children.Add(Ui.Split(Ui.Section(title), right));
            body.Children.Add(Ui.Caption(s.Str("recoveryText") ?? "", s.Str("recoveryClass") == "irreversible" ? Ui.Amber : null));
            foreach (var sample in s.Arr("samples"))
            {
                var path = sample.GetString() ?? "";
                body.Children.Add(Ui.Split(Ui.Mono(path), File.Exists(path) || Directory.Exists(path)
                    ? Ui.Button("Show in Explorer", () => System.Diagnostics.Process.Start("explorer.exe", $"/select,\"{path}\""))
                    : new TextBlock()));
            }
            var total = s.TryGetProperty("total", out var tt) ? tt.GetInt32() : 0;
            if (total > 5) body.Children.Add(Ui.Caption($"and {total - 5} more"));
            _detail.Children.Add(Ui.Card(body));
        }
    }

    // MARK: Restore

    /// Plans the restore, shows what will happen with a choice for each file that changed since,
    /// then runs it. Nothing is overwritten silently.
    private async Task Restore(string taskId, string? stepId, string title, bool includeLater = false)
    {
        var planReply = CoreBridge.RecoveryPlan(taskId, stepId, includeLater);
        if (!planReply.Ok) { _lastResult = planReply.Error; RenderDetail(); return; }
        var plan = planReply["plan"];
        var items = plan.Arr("items").ToList();
        if (items.Count == 0) { _lastResult = "Nothing left to restore."; RenderDetail(); return; }

        var choices = new Dictionary<string, string>();
        var content = new StackPanel { Spacing = 10, MaxWidth = 520 };
        var later = items.SelectMany(i => i.Arr("laterSteps")).Select(l => l.Str("taskId") + "/" + l.Str("stepId")).Distinct().Count();
        var wantLater = false;
        if (later > 0 && !includeLater)
        {
            var include = new CheckBox { Content = $"Also restore the {later} later step{(later == 1 ? "" : "s")} that changed the same files (makes this exact)" };
            include.Checked += (_, _) => wantLater = true;
            include.Unchecked += (_, _) => wantLater = false;
            content.Children.Add(include);
        }
        foreach (var item in items.Where(i => i.Str("status") != "ready"))
        {
            var entry = item.Str("entryId") ?? "";
            var name = Path.GetFileName(item.Str("path") ?? "");
            content.Children.Add(Ui.Text($"{name}: {item.Str("reason") ?? "changed since"}", color: Ui.Amber));
            var options = item.Arr("choices").Select(c => c.GetString() ?? "").ToList();
            if (options.Count <= 1) { content.Children.Add(Ui.Caption("It will be left as it is.")); continue; }
            var radios = new RadioButtons();
            foreach (var o in options) radios.Items.Add(ChoiceLabel(o, item));
            radios.SelectedIndex = 0;
            choices[entry] = options[0];
            radios.SelectionChanged += (_, _) => { if (radios.SelectedIndex >= 0) choices[entry] = options[radios.SelectedIndex]; };
            content.Children.Add(radios);
        }
        foreach (var item in items.Where(i => i.Str("status") == "ready"))
            content.Children.Add(Ui.Text(ReadyText(item), 13));
        content.Children.Add(Ui.Caption("You can restore this restore later if you change your mind."));

        var dialog = new ContentDialog
        {
            Title = $"Restore “{title}”?",
            Content = new ScrollViewer { Content = content, MaxHeight = 420 },
            PrimaryButtonText = "Restore",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = Content.XamlRoot,
            RequestedTheme = ElementTheme.Dark,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        if (wantLater) { await Restore(taskId, stepId, title, includeLater: true); return; }

        var reply = CoreBridge.RecoveryRestore(taskId, plan, choices);
        _lastResult = reply.Ok ? reply["result"].Str("text") : reply.Error ?? "Could not restore.";
        Restored?.Invoke(taskId);
        Reload(taskId);
    }

    private static string ChoiceLabel(string choice, JsonElement item) => choice switch
    {
        "keepCurrent" => "Keep the current file",
        "restoreAsCopy" => $"Restore as a copy ({Path.GetFileName(item.Str("copyPath") ?? "copy")})",
        "moveToTrash" => "Move it to Sevo's Trash",
        _ => choice,
    };

    private static string ReadyText(JsonElement item)
    {
        var name = Path.GetFileName(item.Str("path") ?? "");
        return item.Str("action") switch
        {
            "putBack" => $"Put back the earlier version of {name}",
            "moveBack" => $"Move {Path.GetFileName(item.Str("currentPath") ?? name)} back to {item.Str("path")}",
            "removeCreated" => $"Remove {name}, which the task created",
            _ => $"Set {item.Str("path")} back to its earlier value",
        };
    }

    private static string Size(long bytes) => bytes >= 1_000_000_000 ? $"{bytes / 1e9:0.0} GB" : bytes >= 1_000_000 ? $"{bytes / 1e6:0.0} MB" : $"{bytes / 1e3:0} KB";

    // MARK: Retention (also used by Settings)

    /// Keep-for and size pickers, the space in use, and "Clear all copies" behind an on-screen confirmation.
    public static UIElement RetentionControls(Window owner, Action changed)
    {
        var panel = new StackPanel { Spacing = 8 };
        var reply = CoreBridge.RecoveryRetention();
        if (!reply.Ok) { panel.Children.Add(Ui.Caption(reply.Error ?? "Recovery is not available.")); return panel; }
        var r = reply["retention"];
        var dayChoices = r.Arr("dayChoices").Select(d => d.GetInt32()).ToList();
        var gbChoices = r.Arr("gigabyteChoices").Select(g => g.GetInt32()).ToList();
        int days = r.GetProperty("days").GetInt32(), gb = r.GetProperty("gigabytes").GetInt32();
        var used = r.TryGetProperty("bytesInUse", out var b) ? b.GetInt64() : 0;
        var daysBox = new ComboBox { Header = "Keep restore copies for", ItemsSource = dayChoices.Select(d => $"{d} days").ToList(), SelectedIndex = dayChoices.IndexOf(days) };
        var gbBox = new ComboBox { Header = "Use at most", ItemsSource = gbChoices.Select(g => $"{g} GB").ToList(), SelectedIndex = gbChoices.IndexOf(gb) };
        void Save()
        {
            if (daysBox.SelectedIndex < 0 || gbBox.SelectedIndex < 0) return;
            CoreBridge.SetRecoveryRetention(dayChoices[daysBox.SelectedIndex], gbChoices[gbBox.SelectedIndex]);
        }
        daysBox.SelectionChanged += (_, _) => Save();
        gbBox.SelectionChanged += (_, _) => Save();
        panel.Children.Add(Ui.Row(daysBox, gbBox));
        panel.Children.Add(Ui.Split(Ui.Caption($"In use: {Size(used)}. Oldest copies go first when either limit is reached; " +
                                               "tasks stay in the history after their copies are gone."),
            Ui.Button("Clear All Copies…", async () =>
            {
                // Level 3: a click on the dialog's button.
                if (await Ui.Confirm(owner, "Remove all restore copies?",
                        $"{Size(used)}. Past tasks can't be restored after this, and items they moved to Sevo's Trash are deleted. This can't be undone.",
                        "Remove All Copies"))
                {
                    CoreBridge.RecoveryForget("");
                    changed();
                }
            })));
        panel.Children.Add(Ui.Split(Ui.Caption("Tasks and their receipts are kept for a year."),
            Ui.Button("Clear History…", async () =>
            {
                if (await Ui.Confirm(owner, "Clear the task history?",
                        "Removes every past task, its receipts and its restore copies, and empties Sevo's Trash of items those tasks moved. " +
                        "Nothing can be restored afterwards. This can't be undone.", "Clear History"))
                {
                    CoreBridge.RecoveryClearHistory();
                    changed();
                }
            })));
        return panel;
    }
}
