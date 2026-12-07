using Microsoft.UI.Xaml;

namespace OpWin;

/// Recent tasks, read from the core. Mirrors Apps/OpMac WorkspaceView.
public sealed partial class WorkspaceWindow : Window
{
    public WorkspaceWindow()
    {
        InitializeComponent();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(960, 640));
        AppIconFile.Apply(AppWindow);
    }

    public void Reload()
    {
        var reply = CoreBridge.Recent();
        if (!reply.Ok)
        {
            StatusText.Text = reply.Error ?? "Could not read tasks.";
            return;
        }
        TaskList.ItemsSource = reply["tasks"].EnumerateArray().Select(TaskItem.From).ToList();
    }
}
