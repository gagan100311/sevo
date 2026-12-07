using Microsoft.UI.Xaml;

namespace OpWin;

/// Recent tasks, read from the core. Mirrors Apps/OpMac WorkspaceView.
public sealed partial class WorkspaceWindow : Window
{
    public WorkspaceWindow()
    {
        InitializeComponent();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(960, 640));
    }

    public void Reload()
    {
        var reply = CoreBridge.Recent();
        if (!reply.Ok)
        {
            Status.Text = reply.Error ?? "Could not read tasks.";
            return;
        }
        Tasks.ItemsSource = reply["tasks"].EnumerateArray().Select(TaskItem.From).ToList();
    }
}
