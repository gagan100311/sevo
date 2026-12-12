import Foundation
import OpCore
import OpKnowledge
import OpTools
#if os(Windows)
import WinSDK
#endif

/// Folder knowledge on Windows (bridge 0.7, docs/design/folder-knowledge.md), as the Mac's
/// KnowledgeCenter: the index of the folders the user chose (knowledge.sqlite in the data folder),
/// the background scheduler, and what a task needs to search and read those folders. The shell's
/// FileSystemWatcher calls `changed` with paths; the scan decides what changed.
final class KnowledgeHost: @unchecked Sendable {
    static let shared = KnowledgeHost()

    struct FolderView: Encodable, Sendable {
        let path: String
        let state: String
        let fileCount: Int
        let skippedCount: Int
        /// ISO 8601, nil before the first scan.
        let lastScan: Date?
        let scanning: Bool
    }

    struct SkippedView: Encodable, Sendable {
        let path: String
        let reason: String
    }

    struct State: Encodable, Sendable {
        let ok = true
        let folders: [FolderView]
        let skipped: [SkippedView]
        /// idle, scanning, paused
        let activity: String
        /// byUser, lowPower, battery (when paused)
        let pausedReason: String?
        let pausedByUser: Bool
        let indexBytes: Int64
        /// Documents and Desktop when nothing is indexed (never pre-ticked).
        let suggestions: [String]
    }

    private let lock = NSLock()
    private var service: KnowledgeService?
    private var scheduler: KnowledgeScheduler?
    private var activity: KnowledgeActivity = .idle
    private var pausedByUser = false
    private var home = NSHomeDirectory()

    /// The home folder whose private parts (AppData, .ssh) are never indexed. Tests point it
    /// elsewhere, because Temp is under AppData on Windows.
    static var home = NSHomeDirectory()

    /// Called when the data folder opens. A failure leaves knowledge off; tasks still run.
    func start(dataFolder: URL, home: String = KnowledgeHost.home, power: @escaping @Sendable () -> PowerState = KnowledgeHost.powerState,
               startScheduler: Bool = true) throws {
        stop()
        let service = try KnowledgeService.open(appData: dataFolder.path, home: home)
        let scheduler = KnowledgeScheduler(service: service, power: power,
                                           onActivity: { a in KnowledgeHost.shared.setActivity(a) })
        lock.withLock {
            self.service = service
            self.scheduler = scheduler
            self.home = home
            activity = .idle
            pausedByUser = false
        }
        if startScheduler { scheduler.start() }
    }

    func stop() {
        let old = lock.withLock { () -> KnowledgeScheduler? in
            let old = self.scheduler
            self.scheduler = nil
            self.service = nil
            return old
        }
        old?.stop()
    }

    private func setActivity(_ a: KnowledgeActivity) { lock.withLock { activity = a } }

    private func parts() throws -> (KnowledgeService, KnowledgeScheduler) {
        guard let pair = lock.withLock({ service.flatMap { s in scheduler.map { (s, $0) } } }) else { throw BridgeError.notOpen }
        return pair
    }

    func state() throws -> State {
        let (service, _) = try parts()
        let index = service.index
        let folders = try index.folders()
        let (activity, paused, home) = lock.withLock { (self.activity, pausedByUser, self.home) }
        var scanningPath: String?
        if case .scanning(let p) = activity { scanningPath = p }
        let views = folders.map { f in
            FolderView(path: Self.native(f.path), state: f.state.rawValue, fileCount: f.fileCount, skippedCount: f.skippedCount,
                       lastScan: f.lastScan.map { Date(timeIntervalSince1970: $0) }, scanning: f.path == scanningPath)
        }
        let skipped = try index.skippedFiles(limit: 200).map { SkippedView(path: Self.native($0.path), reason: $0.skipReason ?? "") }
        let (name, reason): (String, String?) = switch activity {
        case .idle: ("idle", nil)
        case .scanning: ("scanning", nil)
        case .paused(let r): ("paused", r.rawValue)
        }
        var suggestions: [String] = []
        if folders.isEmpty {
            let indexed = Set(folders.map(\.path))
            suggestions = ["Documents", "Desktop"].map { (home as NSString).appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: $0) && !indexed.contains(KnowledgePaths.normalize($0)) }
                .map(Self.native)
        }
        return State(folders: views, skipped: skipped, activity: name, pausedReason: reason, pausedByUser: paused,
                     indexBytes: (try? index.sizeOnDisk()) ?? 0, suggestions: suggestions)
    }

    func add(_ path: String) throws -> FolderView {
        let (service, scheduler) = try parts()
        let folder = try service.addFolder(path)
        scheduler.scanSoon(folder.path)
        return FolderView(path: Self.native(folder.path), state: folder.state.rawValue, fileCount: folder.fileCount,
                          skippedCount: folder.skippedCount, lastScan: nil, scanning: false)
    }

    func remove(_ path: String) throws {
        let (service, _) = try parts()
        try service.index.removeFolder(KnowledgePaths.normalize(path))
    }

    func setPaused(_ path: String, _ paused: Bool) throws {
        let (service, scheduler) = try parts()
        let normalized = KnowledgePaths.normalize(path)
        try service.index.setState(paused ? .paused : .active, for: normalized)
        if !paused { scheduler.scanSoon(normalized) }
    }

    func reindex(_ path: String) throws {
        let (_, scheduler) = try parts()
        scheduler.scanSoon(KnowledgePaths.normalize(path))
    }

    func setPausedByUser(_ paused: Bool) throws {
        let (_, scheduler) = try parts()
        lock.withLock { pausedByUser = paused }
        scheduler.setPausedByUser(paused)
    }

    /// From the shell's watchers: each path that changed (files or folders, any depth).
    func changed(_ paths: [String]) throws {
        let (_, scheduler) = try parts()
        for p in paths { scheduler.noteChange(at: KnowledgePaths.normalize(p)) }
    }

    func powerChanged() { lock.withLock { scheduler }?.powerChanged() }

    /// What a task needs: read roots, the planner's "Indexed folders" block, the tool, the index.
    struct TaskSupport {
        var readRoots: [String] = []
        var prompt: String?
        var tool: KnowledgeSearchTool?
        var index: KnowledgeIndex?
    }

    func taskSupport() -> TaskSupport {
        guard let index = lock.withLock({ service?.index }),
              let folders = try? index.folders(), !folders.isEmpty else { return TaskSupport() }
        return TaskSupport(readRoots: folders.map(\.path), prompt: KnowledgePrompt.lines(folders),
                           tool: KnowledgeSearchTool(index: index), index: index)
    }

    /// Back-slashed on Windows for display; the index keeps forward slashes.
    static func native(_ path: String) -> String {
        #if os(Windows)
        return path.replacingOccurrences(of: "/", with: "\\")
        #else
        return path
        #endif
    }

    /// Battery Saver and battery level from GetSystemPowerStatus; a desktop reports no battery.
    static let powerState: @Sendable () -> PowerState = {
        #if os(Windows)
        var status = SYSTEM_POWER_STATUS()
        guard GetSystemPowerStatus(&status) else { return .pluggedIn }
        let onBattery = status.ACLineStatus == 0
        let level: Double? = status.BatteryLifePercent <= 100 ? Double(status.BatteryLifePercent) / 100 : nil
        // SystemStatusFlag 1: Battery Saver is on.
        return PowerState(lowPowerMode: status.SystemStatusFlag == 1, onBattery: onBattery, batteryLevel: level)
        #else
        return .pluggedIn
        #endif
    }
}
