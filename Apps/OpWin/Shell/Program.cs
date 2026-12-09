using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;

namespace OpWin;

public static class Program
{
    /// Flags:
    ///   --self-test [report.json]  calls the Swift core without starting any UI, then exits 0 or 1.
    ///   --measure-open [N]         opens and closes the warm Quick Panel N times, prints JSON, exits.
    ///   --show-panel               opens the Quick Panel at launch (screenshots).
    ///   --data-dir PATH            uses PATH instead of %LOCALAPPDATA%\Sevo (tests, CI).
    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Contains("--self-test"))
        {
            return SelfTest.Run(args);
        }

        using var single = new Mutex(true, @"Local\Op.Windows.Shell", out var first);
        if (!first && !args.Contains("--measure-open"))
        {
            // Already running: the hotkey and tray icon belong to the first instance.
            return 0;
        }

        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(_ignored =>
        {
            var context = new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread());
            SynchronizationContext.SetSynchronizationContext(context);
            _ = new App(args);
        });
        return Environment.ExitCode;
    }

    internal static string? Option(string[] args, string name)
    {
        var index = Array.IndexOf(args, name);
        return index >= 0 && index + 1 < args.Length && !args[index + 1].StartsWith("--") ? args[index + 1] : null;
    }

    internal static string DataDirectory(string[] args) =>
        Option(args, "--data-dir")
        ?? MoveLegacyFolderIfNeeded(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Sevo"));

    /// Before the product was named Sevo, the data folder was called "Op". Alpha installs from
    /// then keep their tasks, settings and downloaded models by moving that folder once.
    internal const string LegacyDataFolderName = "Op";

    internal static string MoveLegacyFolderIfNeeded(string folder)
    {
        var legacy = Path.Combine(Path.GetDirectoryName(folder)!, LegacyDataFolderName);
        if (Directory.Exists(legacy) && !Directory.Exists(folder))
        {
            try
            {
                Directory.Move(legacy, folder);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                System.Diagnostics.Debug.WriteLine($"Sevo: could not move the old data folder {legacy}: {e.Message}");
            }
        }
        return folder;
    }
}
