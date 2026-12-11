using System.Collections.Concurrent;
using System.Diagnostics;
using Windows.System.Power;

namespace OpWin;

/// Watches the indexed folders (FileSystemWatcher, which uses ReadDirectoryChangesW) and tells the
/// core which paths changed; the core merges them per folder and rescans about 2 seconds later.
/// Events only say where to look. A lost buffer re-indexes the whole folder. Also forwards power
/// changes (Battery Saver, battery level) so the core can pause indexing.
internal sealed class KnowledgeWatcher
{
    public static KnowledgeWatcher Shared { get; } = new();

    private readonly object _lock = new();
    private readonly List<FileSystemWatcher> _watchers = [];
    private readonly ConcurrentDictionary<string, byte> _pending = new();
    private readonly System.Threading.Timer _flush;
    private bool _started;

    private KnowledgeWatcher()
    {
        _flush = new System.Threading.Timer(_ => Flush(), null, Timeout.Infinite, Timeout.Infinite);
    }

    public void Start()
    {
        if (_started) return;
        _started = true;
        PowerManager.EnergySaverStatusChanged += (_, _) => CoreBridge.KnowledgePowerChanged();
        PowerManager.PowerSupplyStatusChanged += (_, _) => CoreBridge.KnowledgePowerChanged();
        PowerManager.RemainingChargePercentChanged += (_, _) => CoreBridge.KnowledgePowerChanged();
        Refresh();
    }

    /// Re-reads the folder list from the core: call after adding, removing, pausing or resuming one.
    public void Refresh()
    {
        var state = CoreBridge.KnowledgeState();
        var folders = state.Ok
            ? state.Root.Arr("folders").Where(f => f.Str("state") == "active").Select(f => f.Str("path") ?? "")
                .Where(Directory.Exists).ToList()
            : [];
        lock (_lock)
        {
            foreach (var w in _watchers) w.Dispose();
            _watchers.Clear();
            foreach (var folder in folders)
            {
                try
                {
                    var w = new FileSystemWatcher(folder)
                    {
                        IncludeSubdirectories = true,
                        NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size,
                        InternalBufferSize = 64 * 1024,
                    };
                    w.Changed += (_, e) => Note(e.FullPath);
                    w.Created += (_, e) => Note(e.FullPath);
                    w.Deleted += (_, e) => Note(e.FullPath);
                    w.Renamed += (_, e) => { Note(e.OldFullPath); Note(e.FullPath); };
                    var root = folder;
                    w.Error += (_, _) => CoreBridge.KnowledgeReindex(root);
                    w.EnableRaisingEvents = true;
                    _watchers.Add(w);
                }
                catch (Exception e) when (e is ArgumentException or IOException or UnauthorizedAccessException)
                {
                    // The folder went away or can't be watched; the 6-hourly scan still covers it.
                }
            }
        }
    }

    private void Note(string path)
    {
        _pending[path] = 0;
        _flush.Change(500, Timeout.Infinite);
    }

    private void Flush()
    {
        var paths = _pending.Keys.ToList();
        foreach (var p in paths) _pending.TryRemove(p, out _);
        if (paths.Count > 0) CoreBridge.KnowledgeChanged(paths);
    }

    public static void ShowInExplorer(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) return;
        Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = false });
    }
}
