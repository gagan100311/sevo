import AppKit
import Foundation
import SystemConfiguration
import OpCore
import OpNetwork
import Sparkle

/// Auto-updates for the direct-download edition: Sparkle, gated by the app (Gagan, 2026-12-07).
///
/// Sparkle opens its own connections, so its bytes do not pass through NetworkGate. Instead:
/// - before every check and every download, the same `NetworkPolicy` rules the gate uses (offline
///   switch, HTTPS, the updater's hosts) are evaluated, and Sparkle is stopped when they say no;
/// - every check and download is written to the network activity log, labelled as Sparkle's;
/// - Sparkle asks the user before its first automatic check (no SUEnableAutomaticChecks key), and
///   sends no system profile.
/// See docs/network-boundary.md. The updater exists only in bundles built with a Sparkle key
/// (Packaging/release.env); `swift run` and the CI benchmark run without it.
@MainActor
final class UpdateController: NSObject, ObservableObject {
    static let shared = UpdateController()

    /// Feed and downloads are GitHub release assets; github.com redirects to its asset host.
    nonisolated static let updaterDomains = ["github.com", "githubusercontent.com"]

    @Published private(set) var isAvailable = false
    @Published private(set) var lastResult: String?

    private var controller: SPUStandardUpdaterController?
    private var checkStarted: Date?
    private var appcastLoaded = false
    private var checkBlocked = false
    private var download: (url: URL?, started: Date)?
    /// Whether the Mac has a network path, so a manual check can say "you're offline" plainly
    /// instead of showing Sparkle's connection error.
    /// Reads the routing table only (default route to 0.0.0.0): it sends nothing, so it stays
    /// outside the network-lint rule that all traffic goes through OpNetwork.
    private var hasNetwork: Bool {
        var zero = sockaddr_in()
        zero.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        zero.sin_family = sa_family_t(AF_INET)
        guard let target = withUnsafePointer(to: &zero, {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { SCNetworkReachabilityCreateWithAddress(nil, $0) }
        }) else { return true }
        var flags = SCNetworkReachabilityFlags()
        guard SCNetworkReachabilityGetFlags(target, &flags) else { return true }
        return flags.contains(.reachable) && !flags.contains(.connectionRequired)
    }

    var feedURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String).flatMap(URL.init(string:))
    }

    var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    func start() {
        guard controller == nil, Bundle.main.bundleURL.pathExtension == "app", feedURL != nil,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        isAvailable = true
    }

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            objectWillChange.send()
        }
    }

    func checkForUpdates() {
        guard controller != nil else { return }
        if NetworkCenter.shared.offline {
            return Self.tell("Offline is on", "Sevo makes no network requests while Offline is on. Turn it off in Settings > Network to check for updates.")
        }
        if !hasNetwork {
            return Self.tell("You're offline", "This Mac isn't connected to the internet. Sevo will check for updates when you're back online.")
        }
        controller?.checkForUpdates(nil)
    }

    private static func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        Foreground.activate()
        alert.runModal()
    }

    /// The rules NetworkGate applies to the updater, evaluated before Sparkle connects.
    nonisolated static func decision(for url: URL, offline: Bool) -> PolicyDecision {
        NetworkPolicy(offline: offline, updaterDomains: updaterDomains)
            .evaluate(NetworkRequest(url, initiator: .updater, purpose: "Check for updates"))
    }

    fileprivate func blockedError(_ reason: BlockReason, url: URL) -> NSError {
        let text = reason == .offline
            ? "Update checks are blocked while Offline is on."
            : "Update request to \(url.host ?? "an unknown host") was blocked (\(reason.rawValue))."
        return NSError(domain: "OpUpdater", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    fileprivate func log(_ purpose: String, url: URL?, started: Date, outcome: NetworkLogEntry.Outcome,
                         detail: String? = nil) {
        let entry = NetworkLogEntry(
            timestamp: started, initiator: Initiator.updater.description, purpose: purpose, method: "GET",
            host: url?.host ?? "", path: url.map(NetworkLogEntry.redactedPath) ?? "", bytesSent: 0, bytesReceived: 0,
            payloadSummary: "No content. Made by Sparkle outside NetworkGate; its User-Agent names the app and version.",
            outcome: outcome, detail: detail, durationMs: Date().timeIntervalSince(started) * 1000)
        NetworkCenter.shared.record(entry)
    }
}

extension UpdateController: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try MainActor.assumeIsolated {
            checkStarted = Date()
            appcastLoaded = false
            checkBlocked = false
            guard let url = feedURL else { return }
            if case .block(let reason) = Self.decision(for: url, offline: NetworkCenter.shared.offline) {
                checkBlocked = true
                log("Check for updates", url: url, started: Date(), outcome: .blocked, detail: reason.rawValue)
                lastResult = "Blocked: \(reason.rawValue)"
                throw blockedError(reason, url: url)
            }
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        MainActor.assumeIsolated { appcastLoaded = true }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        MainActor.assumeIsolated {
            guard !checkBlocked, let started = checkStarted else { return }
            checkStarted = nil
            if appcastLoaded {
                log("Check for updates", url: feedURL, started: started, outcome: .completed)
                lastResult = "Checked \(Date().formatted(date: .abbreviated, time: .shortened))"
            } else if let error {
                log("Check for updates", url: feedURL, started: started, outcome: .failed, detail: error.localizedDescription)
                lastResult = "Check failed: \(error.localizedDescription)"
            }
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
                             updateCheck: SPUUpdateCheck) throws {
        try MainActor.assumeIsolated {
            let url = updateItem.fileURL ?? feedURL
            guard let url else { return }
            if case .block(let reason) = Self.decision(for: url, offline: NetworkCenter.shared.offline) {
                log("Download update \(updateItem.displayVersionString)", url: url, started: Date(),
                    outcome: .blocked, detail: reason.rawValue)
                throw blockedError(reason, url: url)
            }
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem,
                             with request: NSMutableURLRequest) {
        let url = request.url
        MainActor.assumeIsolated { download = (url, Date()) }
    }

    nonisolated func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            guard let download else { return }
            log("Download update \(version)", url: download.url, started: download.started, outcome: .completed)
            self.download = nil
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: Error) {
        let version = item.displayVersionString
        let detail = error.localizedDescription
        MainActor.assumeIsolated {
            guard let download else { return }
            log("Download update \(version)", url: download.url, started: download.started, outcome: .failed, detail: detail)
            self.download = nil
        }
    }
}
