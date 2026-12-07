using Microsoft.UI.Windowing;

namespace OpWin;

/// Puts the app icon (AppIcon.ico, copied next to the exe) on a window's title bar and
/// taskbar button. Does nothing if the file is missing.
internal static class AppIconFile
{
    public static void Apply(AppWindow window)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "AppIcon.ico");
        if (File.Exists(path)) window.SetIcon(path);
    }
}
