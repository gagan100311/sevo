using System.Text.Json;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OpWin;

/// The Windows models (llama.cpp GGUF entries of the catalogue) with Download, progress and Cancel.
/// Shared by Settings and the first run. A download starts only after the licence dialog's
/// "Accept Licence and Download"; the core checks every file's SHA-256 and goes through the
/// network gate (Offline blocks it, Network Activity shows it).
internal sealed class ModelsPanel
{
    private readonly Window _owner;
    private readonly bool _defaultOnly;
    private readonly DispatcherQueueTimer _timer;
    public StackPanel View { get; } = new() { Spacing = 10 };
    public event Action? Changed;

    public ModelsPanel(Window owner, bool defaultOnly)
    {
        _owner = owner;
        _defaultOnly = defaultOnly;
        _timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        _timer.Interval = TimeSpan.FromMilliseconds(500);
        _timer.Tick += (_, _) => Refresh();
        owner.Closed += (_, _) => _timer.Stop();
        Refresh();
    }

    public bool DefaultInstalled { get; private set; }
    /// Any model is ready, such as the one the full installer ships with the app.
    public bool AnyInstalled { get; private set; }

    public void Refresh()
    {
        View.Children.Clear();
        var reply = CoreBridge.Models();
        if (!reply.Ok) { View.Children.Add(Ui.Text(reply.Error ?? "Could not read the models.", color: Ui.Red)); return; }
        var offline = CoreBridge.NetworkState() is { Ok: true } n && n.Root.Bool("offline");
        var running = false;
        var models = reply.Root.Arr("models").ToList();
        DefaultInstalled = models.Any(m => m.Bool("isDefault") && m.Bool("installed"));
        AnyInstalled = models.Any(m => m.Bool("installed"));
        if (models.Count == 0) View.Children.Add(Ui.Text("The model catalogue is missing from the app folder. Reinstall Sevo.", color: Ui.Red));
        foreach (var model in models.Where(m => !_defaultOnly || m.Bool("isDefault")))
        {
            var download = model.Obj("download");
            var isRunning = download is { } d && d.Bool("running");
            running |= isRunning;
            var installed = model.Bool("installed") && !isRunning;
            var name = model.Str("name") + (model.Bool("isDefault") ? " (default)" : "");
            var bytes = model.GetProperty("bytes").GetInt64();
            UIElement action;
            if (installed && !model.Bool("bundled") && !_defaultOnly)
                action = Ui.Row(Ui.Icon("", Ui.Green), Ui.Text("Downloaded and verified", color: Ui.Green, wrap: false),
                                Ui.Button("Delete…", () => _ = Delete(model)));
            else if (installed) action = Ui.Row(Ui.Icon("", Ui.Green), Ui.Text("Downloaded and verified", color: Ui.Green, wrap: false));
            else if (isRunning) action = Ui.Button("Cancel", () => { CoreBridge.ModelCancel(model.Str("id")!); Refresh(); });
            else
            {
                var button = Ui.Button(download is null ? "Download…" : "Try Again…", () => _ = Download(model), accent: true);
                button.IsEnabled = !offline;
                action = button;
            }
            var lines = new StackPanel { Spacing = 4 };
            lines.Children.Add(Ui.Split(Ui.Text($"{name}", bold: true), action));
            lines.Children.Add(Ui.Caption($"{Ui.Gb(bytes)} · {model.Str("licence")} · {model.Str("source")}"));
            if (download is { } state)
            {
                if (isRunning) lines.Children.Add(new ProgressBar { Maximum = 1, Value = state.GetProperty("fraction").GetDouble() });
                lines.Children.Add(Ui.Caption(state.Str("text") ?? "", state.Str("text")?.StartsWith("Stopped") == true ? Ui.Red : null));
            }
            View.Children.Add(Ui.Card(lines));
        }
        var installedModels = models.Where(m => m.Bool("installed")).ToList();
        if (!_defaultOnly && installedModels.Count > 1)
        {
            var active = reply.Root.Str("active");
            var picker = new ComboBox
            {
                Header = "Planner model",
                ItemsSource = installedModels.Select(m => m.Str("name")).ToList(),
                SelectedIndex = Math.Max(0, installedModels.FindIndex(m => m.Str("id") == active)),
            };
            picker.SelectionChanged += (_, _) =>
            {
                if (picker.SelectedIndex < 0) return;
                var id = installedModels[picker.SelectedIndex].Str("id")!;
                if (id == active) return;
                CoreBridge.SettingSet("plannerModel", id);
                Changed?.Invoke();
            };
            View.Children.Add(picker);
        }
        if (offline)
        {
            View.Children.Add(Ui.Row(Ui.Caption("Offline is on, so Sevo will not use the network."),
                Ui.Button("Turn Off Offline", () => { CoreBridge.SetOffline(false); Refresh(); Changed?.Invoke(); })));
        }
        if (running) _timer.Start(); else _timer.Stop();
    }

    private async Task Delete(JsonElement model)
    {
        var body = $"Its files are removed from this PC ({Ui.Gb(model.GetProperty("bytes").GetInt64())}). You can download it again later.";
        if (!await Ui.Confirm(_owner, $"Delete {model.Str("name")}?", body, "Delete")) return;
        var reply = CoreBridge.ModelDelete(model.Str("id")!);
        Refresh();
        if (!reply.Ok) View.Children.Insert(0, Ui.Text(reply.Error ?? "Could not delete the model.", color: Ui.Red));
        Changed?.Invoke();
    }

    private async Task Download(JsonElement model)
    {
        var body = $"Licence: {model.Str("licence")} ({model.Str("licenceURL")})\n" +
                   $"Source: {model.Str("source")}\n" +
                   $"Size: {Ui.Gb(model.GetProperty("bytes").GetInt64())}. Every file is checked against its SHA-256 fingerprint before use, " +
                   "and each request appears in Network Activity.";
        if (!await Ui.Confirm(_owner, $"Download {model.Str("name")}?", body, "Accept Licence and Download")) return;
        var reply = CoreBridge.ModelDownload(model.Str("id")!, licenceAccepted: true);
        if (!reply.Ok) View.Children.Insert(0, Ui.Text(reply.Error ?? "Could not start the download.", color: Ui.Red));
        else Refresh();
        Changed?.Invoke();
    }
}
