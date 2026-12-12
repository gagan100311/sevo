import Foundation
import OpCore
import OpNetwork
import OpStorage

/// The Windows app's single NetworkGate (bridge 0.5), as the Mac's NetworkCenter: the Offline
/// switch, the activity log (kept in op.sqlite for 30 days) and model downloads. Every request goes
/// through the gate, so Offline blocks it and Network Activity shows it.
final class NetworkHost: @unchecked Sendable {
    static let shared = NetworkHost()
    static let offlineKey = "networkOffline"

    struct Download: Encodable, Sendable {
        var fraction: Double
        var text: String
        var running: Bool
    }

    private let lock = NSLock()
    private var gate: NetworkGate?
    private var store: SQLiteStore?
    private var _offline = false
    private var downloads: [String: Download] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    /// Hosts WinSparkle may reach: the feed and installers are GitHub release assets, and
    /// github.com redirects to its asset host. Same list as the Mac's UpdateController.
    static let updaterDomains = ["github.com", "githubusercontent.com"]

    var offline: Bool { lock.withLock { _offline } }
    /// The open gate (nil until the data folder opens), for the network model provider.
    var currentGate: NetworkGate? { lock.withLock { gate } }
    var downloadStates: [String: Download] { lock.withLock { downloads } }

    /// Called when the data folder opens: reads the saved Offline choice and prunes the log.
    func start(store: SQLiteStore) throws {
        let saved = try blocking { try await store.setting(Self.offlineKey) } == "true"
        let policy = NetworkPolicy(offline: saved, modelDownloadDomains: ModelCatalogue.downloadDomains,
                                   updaterDomains: Self.updaterDomains)
        let gate = NetworkGate.live(policy: policy, log: store)
        _ = try? blocking { try await store.pruneNetworkLog() }
        lock.withLock {
            for task in tasks.values { task.cancel() }
            tasks = [:]
            downloads = [:]
            self.gate = gate
            self.store = store
            _offline = saved
        }
    }

    func setOffline(_ value: Bool) throws {
        guard let (gate, store) = lock.withLock({ self.gate.flatMap { g in self.store.map { (g, $0) } } }) else {
            throw BridgeError.notOpen
        }
        try blocking {
            await gate.setOffline(value)
            try await store.setSetting(Self.offlineKey, value ? "true" : "false")
        }
        lock.withLock { _offline = value }
    }

    func log(limit: Int, outcome: NetworkLogEntry.Outcome?) throws -> [NetworkLogEntry] {
        guard let store = lock.withLock({ self.store }) else { throw BridgeError.notOpen }
        return try blocking { try await store.networkLog(limit: limit, outcome: outcome) }
    }

    /// Logs traffic the gate could not carry itself (the updater's own requests).
    func record(_ entry: NetworkLogEntry) throws {
        guard let store = lock.withLock({ self.store }) else { throw BridgeError.notOpen }
        try blocking { await store.record(entry) }
    }

    // MARK: Updater (bridge 0.6)

    /// WinSparkle opens its own connections (approved exception, docs/network-boundary.md), so the
    /// shell asks here before every check: the gate's own policy (Offline, HTTPS, updater hosts)
    /// decides, and a refusal is logged as blocked.
    func updaterDecision(_ url: URL, purpose: String) throws -> PolicyDecision {
        let decision = NetworkPolicy(offline: offline, updaterDomains: Self.updaterDomains)
            .evaluate(NetworkRequest(url, initiator: .updater, purpose: purpose))
        if case .block(let reason) = decision {
            try recordUpdater(purpose: purpose, url: url, outcome: .blocked, detail: reason.rawValue, durationMs: 0)
        }
        return decision
    }

    /// Logs a check or download that WinSparkle made, labelled as the updater's.
    func recordUpdater(purpose: String, url: URL?, outcome: NetworkLogEntry.Outcome, detail: String?,
                       durationMs: Double, started: Date = Date()) throws {
        try record(NetworkLogEntry(
            timestamp: started, initiator: Initiator.updater.description, purpose: purpose, method: "GET",
            host: url?.host ?? "", path: url.map(NetworkLogEntry.redactedPath) ?? "", bytesSent: 0, bytesReceived: 0,
            payloadSummary: "No content. Made by WinSparkle outside NetworkGate; its User-Agent names the app and version.",
            outcome: outcome, detail: detail, durationMs: max(0, durationMs)))
    }

    /// Starts downloading a catalogue model. The shell shows the licence first and passes
    /// `licenceAccepted` only after the user accepted it; the downloader refuses otherwise.
    func download(_ model: ModelCatalogue.Model, into root: URL, licenceAccepted: Bool) throws {
        guard let gate = lock.withLock({ self.gate }) else { throw BridgeError.notOpen }
        guard licenceAccepted else { throw DownloadError.licenceNotAccepted(model: model.name) }
        if offline { throw HostError.offline }
        let id = model.id
        let started: Bool = lock.withLock {
            if downloads[id]?.running == true { return false }
            downloads[id] = Download(fraction: 0, text: "Starting…", running: true)
            return true
        }
        guard started else { return }
        let task = Task.detached { [self] in
            do {
                _ = try await ModelDownloader(gate: gate).download(model, into: root, licenceAccepted: true) { p in
                    self.update(id, Self.describe(p))
                }
                self.update(id, Download(fraction: 1, text: "Downloaded and verified", running: false))
            } catch {
                let text = error is CancellationError ? "Stopped. Download again to continue where it left off."
                    : "Stopped: \(error)"
                self.update(id, Download(fraction: self.downloadStates[id]?.fraction ?? 0, text: text, running: false))
            }
            self.finished(id)
        }
        lock.withLock { tasks[id] = task }
    }

    /// Stops a running download; the part file stays, so the next download resumes it.
    func cancel(_ id: String) {
        lock.withLock { tasks[id] }?.cancel()
    }

    private func finished(_ id: String) {
        lock.withLock { _ = tasks.removeValue(forKey: id) }
    }

    private func update(_ id: String, _ state: Download) {
        lock.withLock { downloads[id] = state }
    }

    static func describe(_ p: DownloadProgress) -> Download {
        let fraction = p.bytesTotal > 0 ? Double(p.bytesDone) / Double(p.bytesTotal) : 0
        let gb = { (b: Int64) in String(format: "%.2f", Double(b) / 1e9) }
        let text = switch p.phase {
        case .downloading: "File \(p.fileIndex) of \(p.fileCount): \(gb(p.bytesDone)) of \(gb(p.bytesTotal)) GB"
        case .verifying: "File \(p.fileIndex) of \(p.fileCount): checking its fingerprint"
        case .verified: "File \(p.fileIndex) of \(p.fileCount): verified"
        }
        return Download(fraction: fraction, text: text, running: true)
    }

    enum HostError: Error, CustomStringConvertible {
        case offline
        var description: String { "Offline is on, so Sevo will not use the network. Turn it off to download." }
    }
}
