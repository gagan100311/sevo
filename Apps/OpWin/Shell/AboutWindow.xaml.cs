using Microsoft.UI.Xaml;

namespace OpWin;

/// Licence notices for everything shipped with the app (THIRD_PARTY_NOTICES.md and
/// LICENSE, copied next to OpWin.exe by scripts/build.ps1), led by the end-user terms
/// (TERMS.txt, which scripts/package.ps1 adds to release builds). Mirrors the Mac app's window.
public sealed partial class AboutWindow : Window
{
    public AboutWindow()
    {
        InitializeComponent();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(900, 700));
        AppIconFile.Apply(AppWindow);

        var info = CoreBridge.Info();
        VersionText.Text = info.Ok
            ? $"Core bridge {info["info"].GetProperty("bridge").GetString()} · licensed under the Mozilla Public License 2.0"
            : "Licensed under the Mozilla Public License 2.0";
        var terms = File.Exists(Path.Combine(AppContext.BaseDirectory, "TERMS.txt"))
            ? Load("TERMS.txt", "") + "\n\n"
            : "";
        NoticesText.Text = terms + Load("THIRD_PARTY_NOTICES.md", "Third-party notices file is missing from this build.")
            + "\n\n" + Load("LICENSE", "LICENSE file is missing from this build.");
    }

    private static string Load(string name, string fallback)
    {
        var path = Path.Combine(AppContext.BaseDirectory, name);
        if (!File.Exists(path)) return fallback;
        // Markdown code fences add nothing in a plain monospace view.
        var lines = File.ReadAllLines(path).Where(line => !line.TrimStart().StartsWith("```"));
        return string.Join("\n", lines);
    }
}
