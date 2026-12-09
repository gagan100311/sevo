using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OpWin;

/// Network Activity (mirrors Apps/OpMac NetworkActivityView): the Offline switch and the app's own
/// request log from the core, newest first, with a filter and JSON export.
internal sealed class NetworkWindow : Window
{
    private readonly StackPanel _list = new() { Spacing = 6 };
    private readonly ComboBox _filter = new() { ItemsSource = new[] { "All", "Blocked", "Failed" }, SelectedIndex = 0 };
    private readonly ToggleSwitch _offline = new() { OnContent = "Offline", OffContent = "Offline" };
    private string _lastJson = "[]";

    public NetworkWindow()
    {
        var column = Ui.Setup(this, "Network Activity", 960, 620);
        _offline.IsOn = CoreBridge.NetworkState() is { Ok: true } n && n.Root.Bool("offline");
        _offline.Toggled += (_, _) => { CoreBridge.SetOffline(_offline.IsOn); Reload(); };
        _filter.SelectionChanged += (_, _) => Reload();
        column.Children.Add(Ui.Split(Ui.Row(_offline, _filter),
            Ui.Row(Ui.Button("Refresh", Reload), Ui.Button("Export…", () => _ = Export()))));
        column.Children.Add(_list);
        column.Children.Add(Ui.Caption("This is a record of the app's own network activity, kept on this PC for 30 days. " +
                                       "It is not proof that no data can leave the PC; see docs/network-boundary.md."));
        Reload();
    }

    public void Reload()
    {
        _list.Children.Clear();
        var filter = (_filter.SelectedItem as string ?? "All").ToLowerInvariant();
        var reply = CoreBridge.NetworkLog(500, filter);
        if (!reply.Ok) { _list.Children.Add(Ui.Text(reply.Error ?? "Could not read the log.", color: Ui.Red)); return; }
        _lastJson = reply["entries"].GetRawText();
        var entries = reply["entries"].EnumerateArray().ToList();
        if (entries.Count == 0) { _list.Children.Add(Ui.Caption("No network activity recorded.")); return; }
        foreach (var e in entries) _list.Children.Add(Row(e));
    }

    private static UIElement Row(JsonElement e)
    {
        var outcome = e.Str("outcome");
        var when = DateTimeOffset.TryParse(e.Str("timestamp"), out var t) ? t.ToLocalTime().ToString("d MMM HH:mm:ss") : "";
        var result = outcome == "completed"
            ? (e.TryGetProperty("status", out var s) && s.ValueKind == JsonValueKind.Number ? s.GetInt32().ToString() : "ok")
            : $"{outcome}: {e.Str("detail")}";
        var grid = new Grid { ColumnSpacing = 12 };
        foreach (var w in new[] { 120, 150, 100, 0, 160, 80 })
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = w == 0 ? new GridLength(1, GridUnitType.Star) : new GridLength(w) });
        void Cell(int col, string text, Microsoft.UI.Xaml.Media.SolidColorBrush? color = null)
        {
            var cell = Ui.Text(text, 12, color, wrap: false);
            Grid.SetColumn(cell, col);
            grid.Children.Add(cell);
        }
        Cell(0, when, Ui.Grey);
        Cell(1, result, outcome == "completed" ? null : Ui.Red);
        Cell(2, e.Str("initiator") ?? "", Ui.Grey);
        Cell(3, e.Str("purpose") ?? "");
        Cell(4, e.Str("host") ?? "", Ui.Grey);
        var received = e.TryGetProperty("bytesReceived", out var b) ? b.GetInt64() : 0;
        Cell(5, received >= 1_000_000 ? $"{received / 1e6:0.0} MB" : $"{received / 1e3:0} KB", Ui.Grey);
        ToolTipService.SetToolTip(grid, $"{e.Str("method")} {e.Str("host")}{e.Str("path")}");
        return grid;
    }

    private async Task Export()
    {
        var picker = new Windows.Storage.Pickers.FileSavePicker { SuggestedFileName = "network-activity" };
        picker.FileTypeChoices.Add("JSON", [".json"]);
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        var file = await picker.PickSaveFileAsync();
        if (file is null) return;
        using var doc = JsonDocument.Parse(_lastJson);
        await File.WriteAllTextAsync(file.Path, JsonSerializer.Serialize(doc.RootElement, BridgeJson.Indented.JsonElement));
    }
}
