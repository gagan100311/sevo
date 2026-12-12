import Foundation

/// What the computer's power state allows (design: pause in Low Power Mode or on battery
/// below 20%). The apps fill it from IOKit (Mac) or GetSystemPowerStatus (Windows).
public struct PowerState: Sendable, Equatable {
    public var lowPowerMode: Bool
    public var onBattery: Bool
    /// 0...1, nil when unknown (a desktop).
    public var batteryLevel: Double?

    public init(lowPowerMode: Bool = false, onBattery: Bool = false, batteryLevel: Double? = nil) {
        self.lowPowerMode = lowPowerMode
        self.onBattery = onBattery
        self.batteryLevel = batteryLevel
    }

    public static let pluggedIn = PowerState()
    public static let minimumBatteryLevel = 0.2

    public var allowsIndexing: Bool {
        if lowPowerMode { return false }
        if onBattery, let level = batteryLevel, level < Self.minimumBatteryLevel { return false }
        return true
    }
}

/// What the index view shows about background work.
public enum KnowledgeActivity: Sendable, Equatable {
    case idle
    case scanning(folder: String)
    case paused(Reason)

    public enum Reason: String, Sendable { case byUser, lowPower, battery }
}

/// Decides when folders are scanned: at start, every 6 hours, and about 2 seconds after a
/// change event for a folder (events in that window are merged). Change events come from the
/// platform watcher (FSEvents on the Mac, ReadDirectoryChangesW on Windows); they only say
/// where to look, the scan decides what changed.
///
/// All scanning happens on one low-priority serial queue. `runDue(now:)` does the due work on
/// the calling thread, which is what the queue runs and what tests call directly.
public final class KnowledgeScheduler: @unchecked Sendable {
    public static let debounce: TimeInterval = 2
    public static let fullScanInterval: TimeInterval = 6 * 3600

    let service: KnowledgeService
    let power: @Sendable () -> PowerState
    let onActivity: @Sendable (KnowledgeActivity) -> Void
    let onScanned: @Sendable (String, ScanReport) -> Void
    private let queue = DispatchQueue(label: "sevo.knowledge.scheduler", qos: .utility)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var dueFolders: [String: Date] = [:]
    private var lastFullScan: Date?
    private var pausedByUser = false
    private var stopped = false
    /// Background runs happen only after `start()`; before that, callers drive `runDue` themselves.
    private var started = false
    private var running = false
    private var pendingWake: Date?
    private var wakeToken = 0
    private var scanGeneration = 0

    public init(service: KnowledgeService,
                power: @escaping @Sendable () -> PowerState = { .pluggedIn },
                onActivity: @escaping @Sendable (KnowledgeActivity) -> Void = { _ in },
                onScanned: @escaping @Sendable (String, ScanReport) -> Void = { _, _ in }) {
        self.service = service
        self.power = power
        self.onActivity = onActivity
        self.onScanned = onScanned
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Inputs

    /// Starts background work: a full scan now, then every 6 hours.
    public func start() {
        locked { stopped = false; started = true }
        wake(after: 0)
    }

    public func stop() {
        locked { stopped = true; scanGeneration += 1 }
    }

    /// A watcher saw a change at `path`. The folder that holds it is scanned after the
    /// debounce; more events in the meantime push nothing further back.
    public func noteChange(at path: String, now: Date = Date()) {
        guard let folder = try? service.index.folder(containing: path) else { return }
        locked { if dueFolders[folder.path] == nil { dueFolders[folder.path] = now.addingTimeInterval(Self.debounce) } }
        wake(after: Self.debounce)
    }

    /// Scan a folder as soon as possible (just added, or "Re-index" in the index view).
    public func scanSoon(_ folder: String, now: Date = Date()) {
        locked { dueFolders[KnowledgePaths.normalize(folder)] = now }
        wake(after: 0)
    }

    /// The pause button in the index view: stops the scan in progress at the next file.
    public func setPausedByUser(_ paused: Bool) {
        locked {
            pausedByUser = paused
            if paused { scanGeneration += 1 }
        }
        if !paused { wake(after: 0) }
    }

    /// The power state changed; work held back for power runs once it allows.
    public func powerChanged() { wake(after: 0) }

    // MARK: Work

    /// Why work is held back now, if it is.
    func pauseReason() -> KnowledgeActivity.Reason? {
        if locked({ pausedByUser }) { return .byUser }
        let state = power()
        if state.lowPowerMode { return .lowPower }
        if !state.allowsIndexing { return .battery }
        return nil
    }

    /// Folders due for a scan at `now`: every active folder when the full scan is due, plus
    /// those with change events older than the debounce.
    func dueWork(now: Date) -> [String] {
        let active = ((try? service.index.folders()) ?? []).filter { $0.state == .active }.map(\.path)
        return locked {
            let fullDue = lastFullScan.map { now.timeIntervalSince($0) >= Self.fullScanInterval } ?? true
            var due = Set(dueFolders.filter { $0.value <= now }.map(\.key))
            if fullDue { due.formUnion(active) }
            return due.filter(active.contains).sorted()
        }
    }

    /// Runs whatever is due, on the calling thread. Returns the folders it finished.
    @discardableResult
    public func runDue(now: Date = Date()) -> [String] {
        if let reason = pauseReason() { onActivity(.paused(reason)); return [] }
        let due = dueWork(now: now)
        let fullScan = locked { lastFullScan.map { now.timeIntervalSince($0) >= Self.fullScanInterval } ?? true }
        var finished: [String] = []
        for folder in due {
            let generation = locked { scanGeneration }
            onActivity(.scanning(folder: folder))
            let shouldContinue: () -> Bool = { [self] in
                locked { scanGeneration == generation && !stopped } && pauseReason() == nil
            }
            guard let report = try? service.scan(folder, shouldContinue: shouldContinue)[folder] else { continue }
            if report.interrupted, pauseReason() != nil || locked({ stopped || scanGeneration != generation }) {
                // Stopped for a pause: keep it due, and try again when the pause ends.
                break
            }
            locked { dueFolders[folder] = nil }
            onScanned(folder, report)
            finished.append(folder)
        }
        if fullScan, Set(finished) == Set(due) { locked { lastFullScan = now } }
        onActivity(pauseReason().map { .paused($0) } ?? .idle)
        return finished
    }

    /// Schedules `runDue` on the background queue. At most one timer is pending (the
    /// earliest asked for) and one run happens at a time; work that comes due during a run is
    /// picked up by the timer the run sets when it ends.
    private func wake(after delay: TimeInterval) {
        let deadline = Date().addingTimeInterval(delay)
        let token: Int? = locked {
            guard started, !stopped else { return nil }
            if let pending = pendingWake, pending <= deadline { return nil }
            pendingWake = deadline
            wakeToken += 1
            return wakeToken
        }
        guard let token else { return }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let go: Bool = self.locked {
                guard self.wakeToken == token else { return false }  // superseded by an earlier timer
                self.pendingWake = nil
                guard !self.stopped, !self.running else { return false }
                self.running = true
                return true
            }
            guard go else { return }
            self.runDue()
            let next: TimeInterval? = self.locked {
                self.running = false
                guard !self.stopped else { return nil }
                if let soonest = self.dueFolders.values.min() { return max(0, soonest.timeIntervalSinceNow) }
                return Self.fullScanInterval
            }
            // While paused, look again every 5 minutes (power can return without an event).
            if let next { self.wake(after: self.pauseReason() == nil ? next : min(next, 300)) }
        }
    }
}
