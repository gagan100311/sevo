using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OpWin;

/// The Knowledge section of Settings (mirrors Apps/OpMac KnowledgeSection): indexed folders with
/// status and actions, add folder, pause indexing, index size, skipped files. Polls the core
/// every 2 seconds while the window is open, so indexing progress shows.
internal sealed class KnowledgePanel
{
    private readonly Window _owner;
    private readonly StackPanel _panel = new() { Spacing = 10 };
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(2) };
    private string _last = "";
    private bool _showSkipped;

    public UIElement View => _panel;

    public KnowledgePanel(Window owner)
    {
        _owner = owner;
        _timer.Tick += (_, _) => Refresh();
        _owner.Closed += (_, _) => _timer.Stop();
        Refresh(force: true);
        _timer.Start();
    }

    private void Refresh(bool force = false)
    {
        var reply = CoreBridge.KnowledgeState();
        var json = reply.Ok ? reply.Root.GetRawText() : reply.Error ?? "";
        if (!force && json == _last) return;
        _last = json;
        Build(reply);
    }

    private void Changed()
    {
        KnowledgeWatcher.Shared.Refresh();
        Refresh(force: true);
    }

    private void Build(CoreBridge.Reply reply)
    {
        _panel.Children.Clear();
        _panel.Children.Add(Ui.Caption("Ask about the files in folders you choose. Sevo indexes their names and text, and the text of PDFs. " +
                                       "The index stays on this PC and is never sent anywhere. Sevo can read these folders but never changes them."));
        if (!reply.Ok)
        {
            _panel.Children.Add(Ui.Text(reply.Error ?? "Knowledge is not available.", color: Ui.Red));
            return;
        }
        var state = reply.Root;
        var folders = state.Arr("folders").ToList();
        if (folders.Count == 0)
        {
            _panel.Children.Add(Ui.Text("No folders indexed.", color: Ui.Grey));
            foreach (var s in state.Arr("suggestions"))
            {
                var path = s.GetString() ?? "";
                _panel.Children.Add(Ui.Split(Ui.Text(Path.GetFileName(path), wrap: false), Ui.Button("Index", () => Add(path))));
            }
        }
        foreach (var f in folders)
        {
            var path = f.Str("path") ?? "";
            var paused = f.Str("state") == "paused";
            var menu = new MenuFlyout();
            menu.Items.Add(Item("Re-index", () => { CoreBridge.KnowledgeReindex(path); Refresh(force: true); }));
            menu.Items.Add(Item(paused ? "Resume" : "Pause", () => { CoreBridge.KnowledgePause(path, !paused); Changed(); }));
            menu.Items.Add(new MenuFlyoutSeparator());
            menu.Items.Add(Item("Remove and delete its index", async () =>
            {
                if (await Ui.Confirm(_owner, "Remove this folder?", $"Sevo deletes its index of {path}. Your files are not touched.", "Remove"))
                {
                    CoreBridge.KnowledgeRemove(path);
                    Changed();
                }
            }));
            var more = new DropDownButton { Content = "…", Flyout = menu };
            var lines = new StackPanel { Spacing = 2 };
            lines.Children.Add(Ui.Text(path, wrap: false));
            lines.Children.Add(Ui.Caption(Status(f)));
            _panel.Children.Add(Ui.Split(lines, more));
        }
        var row = Ui.Row(Ui.Button("Add Folder…", async () => await Pick()));
        if (folders.Count > 0)
        {
            var pause = new ToggleSwitch { Header = null, OnContent = "Indexing paused", OffContent = "Indexing on", IsOn = state.Bool("pausedByUser") };
            pause.Toggled += (_, _) => CoreBridge.KnowledgePauseAll(pause.IsOn);
            row.Children.Add(pause);
        }
        _panel.Children.Add(row);
        if (folders.Count > 0)
        {
            var bytes = state.TryGetProperty("indexBytes", out var b) ? b.GetInt64() : 0;
            _panel.Children.Add(Ui.Caption($"Index size {bytes / 1e6:0.0} MB · {Activity(state)}"));
        }
        var skipped = state.Arr("skipped").ToList();
        if (skipped.Count > 0)
        {
            var toggle = new HyperlinkButton { Content = $"Skipped files ({skipped.Count})" };
            toggle.Click += (_, _) => { _showSkipped = !_showSkipped; Build(reply); };
            _panel.Children.Add(toggle);
            if (_showSkipped)
            {
                foreach (var s in skipped.Take(200))
                {
                    _panel.Children.Add(Ui.Split(Ui.Text(Path.GetFileName(s.Str("path") ?? ""), 13, wrap: false),
                                                 Ui.Caption(s.Str("reason") ?? "")));
                }
            }
        }
    }

    private static MenuFlyoutItem Item(string text, Action action)
    {
        var item = new MenuFlyoutItem { Text = text };
        item.Click += (_, _) => action();
        return item;
    }

    private void Add(string path)
    {
        var reply = CoreBridge.KnowledgeAdd(path);
        if (!reply.Ok) _panel.Children.Add(Ui.Text(reply.Error ?? "Could not add the folder.", color: Ui.Red));
        else Changed();
    }

    private async Task Pick()
    {
        var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.DocumentsLibrary };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(_owner));
        var folder = await picker.PickSingleFolderAsync();
        if (folder is not null) Add(folder.Path);
    }

    private static string Status(JsonElement f)
    {
        var count = f.TryGetProperty("fileCount", out var c) ? c.GetInt32() : 0;
        if (f.Bool("scanning")) return $"Indexing… {count:N0} files so far";
        if (f.Str("state") == "paused") return $"Paused · {count:N0} files";
        if (f.Str("lastScan") is not { } last || !DateTimeOffset.TryParse(last, out var when)) return "Waiting to index";
        return $"{count:N0} files · up to date {when.ToLocalTime():g}";
    }

    private static string Activity(JsonElement state) => (state.Str("activity"), state.Str("pausedReason")) switch
    {
        ("scanning", _) => "Indexing",
        ("paused", "lowPower") => "Paused while Battery Saver is on",
        ("paused", "battery") => "Paused: battery below 20%",
        ("paused", _) => "Paused",
        _ => "Up to date",
    };
}
