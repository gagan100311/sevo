using System.Text.Json;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OpWin;

/// Settings > Network model (mirrors Apps/OpMac ModelEndpointSection; docs/design/network-model-provider.md).
/// One model server on the user's own network. The core decides everything: private addresses only,
/// the consent line must be ticked to save, "Use for tasks" needs a passing Test, and the key goes to
/// Windows Credential Manager. The shell only shows what op_endpoint_* return.
internal sealed class EndpointPanel
{
    private readonly Window _owner;
    private readonly DispatcherQueue _queue;
    private bool _testing;
    public StackPanel View { get; } = new() { Spacing = 10 };

    public EndpointPanel(Window owner)
    {
        _owner = owner;
        _queue = DispatcherQueue.GetForCurrentThread();
        Refresh();
    }

    private void Refresh(CoreBridge.Reply? reply = null)
    {
        View.Children.Clear();
        var r = reply ?? CoreBridge.EndpointGet();
        if (!r.Ok) { View.Children.Add(Ui.Text(r.Error ?? "Could not read the network model settings.", color: Ui.Red)); }
        if (!r.Ok || r.Root.Obj("endpoint") is not { } state) { return; }
        if (state.Obj("endpoint") is not { } e)
        {
            View.Children.Add(Ui.Caption("Use a bigger model running on a computer you own, such as a NAS, through llama.cpp server, " +
                                         "Ollama or LM Studio. Only addresses on your own network can be used."));
            View.Children.Add(Ui.Button("Add a Model Server…", () => _ = Edit(null)));
            return;
        }

        var lines = new StackPanel { Spacing = 6 };
        lines.Children.Add(Ui.Text(e.Str("name") ?? "", bold: true));
        var address = Ui.Row(Ui.Text(e.Str("baseURL") ?? "", color: Ui.Grey, select: true));
        if (!state.Bool("encrypted")) address.Children.Add(Ui.Text("Not encrypted", 12, Ui.Amber, wrap: false));
        lines.Children.Add(address);
        var model = e.Str("model");
        lines.Children.Add(Ui.Caption("Model: " + (string.IsNullOrEmpty(model) ? "first model the server lists" : model)));
        if (_testing) lines.Children.Add(Ui.Row(Ui.Spinner(), Ui.Caption("Testing…")));
        else if (state.Obj("lastTest") is { } lastTest)
        {
            var passed = lastTest.Bool("passed");
            lines.Children.Add(Ui.Text(lastTest.Str("message") ?? "", 13, passed ? Ui.Green : Ui.Red));
            if (passed && lastTest.Str("serverVersion") is { } version) lines.Children.Add(Ui.Caption(version));
        }

        var use = new ToggleSwitch
        {
            Header = "Use for tasks",
            IsOn = state.Bool("active"),
            IsEnabled = state.Bool("usable") && !_testing,
        };
        use.Toggled += (_, _) => Refresh(CoreBridge.EndpointSetActive(use.IsOn));
        lines.Children.Add(use);
        var host = new Uri(e.Str("baseURL") ?? "http://server").Host;
        lines.Children.Add(Ui.Caption(state.Bool("usable")
            ? $"Tasks send their text, including the contents of files Sevo reads for them, to {host}. Every request is in Network Activity, and Offline blocks it."
            : "Run a test that passes before using this server for tasks."));

        var testButton = Ui.Button("Test", Test);
        testButton.IsEnabled = !_testing;
        lines.Children.Add(Ui.Split(Ui.Row(testButton, Ui.Button("Edit…", () => _ = Edit(e))),
            Ui.Button("Remove", () => Refresh(CoreBridge.EndpointRemove()))));
        View.Children.Add(Ui.Card(lines));
    }

    private void Test()
    {
        _testing = true;
        Refresh();
        Task.Run(() =>
        {
            var reply = CoreBridge.EndpointTest();
            _queue.TryEnqueue(() => { _testing = false; Refresh(reply); });
        });
    }

    private async Task Edit(JsonElement? current)
    {
        var name = new TextBox { Header = "Name", PlaceholderText = "NAS", Text = current?.Str("name") ?? "" };
        var address = new TextBox { Header = "Address", PlaceholderText = "http://192.168.1.20:8080/v1", Text = current?.Str("baseURL") ?? "" };
        var model = new TextBox { Header = "Model", PlaceholderText = "Leave empty to use the first one the server lists", Text = current?.Str("model") ?? "" };
        var key = new PasswordBox { Header = "API key (optional)", PlaceholderText = "Only if the server needs one; leave empty to keep the saved key" };
        var minutes = new NumberBox
        {
            Header = "Wait up to (minutes) for each step", Minimum = 1, Maximum = 30, SmallChange = 1,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline,
            Value = Math.Round((current is { } c && c.TryGetProperty("timeoutSeconds", out var t) ? t.GetDouble() : 300) / 60),
        };
        var tailscale = new CheckBox
        {
            Content = "Allow Tailscale addresses (100.64.0.0/10)",
            IsChecked = current is { } c2 && c2.Bool("allowTailscale"),
        };
        var consent = new CheckBox();
        var consentText = new TextBlock { TextWrapping = TextWrapping.Wrap };
        void UpdateConsent()
        {
            var host = Uri.TryCreate(address.Text.Trim(), UriKind.Absolute, out var u) ? u.Host : "this server";
            consentText.Text = $"Tasks I run with this model send their text, including the contents of files Sevo reads for them, to {host} on my network.";
        }
        UpdateConsent();
        address.TextChanged += (_, _) => UpdateConsent();
        consent.Content = consentText;
        var warning = Ui.Caption("Addresses starting with http:// are not encrypted: others on your network could read what is sent. " +
                                 "An IP address is safer than a name.", Ui.Amber);
        var error = Ui.Text("", 13, Ui.Red);
        var form = new StackPanel { Spacing = 10 };
        foreach (var element in new UIElement[] { name, address, warning, model, key, minutes, tailscale, consent, error }) form.Children.Add(element);

        var dialog = new ContentDialog
        {
            Title = current is null ? "Add a model server" : "Edit model server",
            Content = new ScrollViewer { Content = form },
            PrimaryButtonText = "Save",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = _owner.Content.XamlRoot,
            RequestedTheme = ElementTheme.Dark,
        };
        dialog.PrimaryButtonClick += (_, args) =>
        {
            var reply = CoreBridge.EndpointSave(name.Text, address.Text, model.Text, Math.Max(1, minutes.Value) * 60,
                tailscale.IsChecked == true, string.IsNullOrEmpty(key.Password) ? null : key.Password, consent.IsChecked == true);
            if (!reply.Ok) { error.Text = reply.Error ?? "Could not save."; args.Cancel = true; }
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) Test();
        else Refresh();
    }
}
