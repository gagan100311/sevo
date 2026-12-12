import AppKit
import Foundation
import OpCore
import OpNetwork
import OpStorage
import SwiftUI
import UniformTypeIdentifiers

extension NetworkLogEntry: @retroactive Identifiable {}

/// The app's single NetworkGate, the offline switch, the activity log and model downloads (M4).
@MainActor
final class NetworkCenter: ObservableObject {
    static let shared = NetworkCenter()

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", blocked = "Blocked", failed = "Failed"
        var id: String { rawValue }
        var outcome: NetworkLogEntry.Outcome? {
            switch self { case .all: nil; case .blocked: .blocked; case .failed: .failed }
        }
    }

    struct DownloadState: Equatable {
        var fraction: Double
        var text: String
        var running: Bool
    }

    @Published private(set) var offline = false
    @Published private(set) var entries: [NetworkLogEntry] = []
    @Published var filter: Filter = .all { didSet { Task { await refresh() } } }
    @Published private(set) var catalogue: ModelCatalogue?
    @Published private(set) var catalogueError: String?
    @Published private(set) var downloads: [String: DownloadState] = [:]

    private(set) var gate: NetworkGate?
    private var store: SQLiteStore?

    static var modelsDirectory: URL {
        AppModel.storeURL.deletingLastPathComponent().appendingPathComponent("Models", isDirectory: true)
    }

    /// The catalogue ships in the bundle (make-app.sh copies it); `swift run` falls back to the repository copy.
    static func catalogueURL() -> URL? {
        if let url = Bundle.main.url(forResource: "models.v0", withExtension: "json") { return url }
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = repo.appendingPathComponent("catalogue/models.v0.json")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func start(store: SQLiteStore) {
        self.store = store
        if let url = Self.catalogueURL() {
            do { catalogue = try ModelCatalogue.load(from: url) } catch { catalogueError = "Could not read the model catalogue: \(error)" }
        } else {
            catalogueError = "Model catalogue not found in the app bundle."
        }
        adoptBundledModels()
        Task {
            let savedOffline = (try? await store.setting("networkOffline")) == "true"
            let policy = NetworkPolicy(offline: savedOffline, modelDownloadDomains: ModelCatalogue.downloadDomains,
                                       updaterDomains: UpdateController.updaterDomains)
            gate = NetworkGate.live(policy: policy, log: store)
            offline = savedOffline
            if let gate {
                await WebLookupCenter.shared.start(store: store, gate: gate)
                await ModelEndpointCenter.shared.start(store: store, gate: gate)
            }
            _ = try? await store.pruneNetworkLog()
            await refresh()
        }
    }

    /// The full DMG ships one model in Contents/Resources/Models (make-dmg.sh). Copy it once into
    /// Models, where every model lives, so it survives updates (the update DMG has no model).
    /// On APFS the copy is a clone: instant, and no extra disk space. Copied into a temporary
    /// folder first, so a half-finished copy never looks installed.
    func adoptBundledModels() {
        guard let catalogue, let bundled = Bundle.main.resourceURL?.appendingPathComponent("Models", isDirectory: true),
              FileManager.default.fileExists(atPath: bundled.path) else { return }
        let pending = catalogue.models.filter { !isInstalled($0) && ModelCatalogue.isInstalled($0, in: bundled) }
        guard !pending.isEmpty else { return }
        let root = Self.modelsDirectory
        let ids = pending.map(\.id)
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            for id in ids {
                let temp = root.appendingPathComponent(".bundled-\(id)", isDirectory: true)
                let destination = root.appendingPathComponent(id, isDirectory: true)
                try? fm.removeItem(at: temp)
                do {
                    try fm.createDirectory(at: root, withIntermediateDirectories: true)
                    try fm.copyItem(at: bundled.appendingPathComponent(id, isDirectory: true), to: temp)
                    // Anything already there is an unfinished download of the same model.
                    if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                    try fm.moveItem(at: temp, to: destination)
                } catch {
                    try? fm.removeItem(at: temp)
                }
            }
            await MainActor.run { NetworkCenter.shared.objectWillChange.send() }
        }
    }

    func setOffline(_ value: Bool) {
        offline = value
        Task {
            await gate?.setOffline(value)
            try? await store?.setSetting("networkOffline", value ? "true" : "false")
        }
    }

    /// Logs traffic the gate could not carry itself (Sparkle's update checks, see UpdateController).
    func record(_ entry: NetworkLogEntry) {
        Task {
            await store?.record(entry)
            await refresh()
        }
    }

    func refresh() async {
        guard let store else { return }
        entries = (try? await store.networkLog(limit: 1000, outcome: filter.outcome)) ?? []
    }

    func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "network-activity.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(entries).write(to: url)
    }

    func isInstalled(_ model: ModelCatalogue.Model) -> Bool {
        ModelCatalogue.isInstalled(model, in: Self.modelsDirectory)
    }

    /// Deletes a downloaded model's folder (Settings > Models > Delete). Refused while a task
    /// runs; the loaded model is unloaded first. Returns an error line, or nil when deleted.
    func delete(_ model: ModelCatalogue.Model) -> String? {
        guard !TaskCenter.shared.isBusy else { return "Wait for the current task to finish, then delete the model." }
        ModelHost.shared.unload()
        do {
            try FileManager.default.removeItem(at: Self.modelsDirectory.appendingPathComponent(model.id, isDirectory: true))
        } catch {
            return "Could not delete \(model.name): \(error.localizedDescription)"
        }
        objectWillChange.send()
        return nil
    }

    /// Call only after the user accepted the model's licence.
    func download(_ model: ModelCatalogue.Model) {
        guard let gate, downloads[model.id]?.running != true else { return }
        downloads[model.id] = DownloadState(fraction: 0, text: "Starting…", running: true)
        let id = model.id
        Task {
            do {
                _ = try await ModelDownloader(gate: gate).download(model, into: Self.modelsDirectory, licenceAccepted: true) { p in
                    Task { @MainActor in
                        let fraction = p.bytesTotal > 0 ? Double(p.bytesDone) / Double(p.bytesTotal) : 0
                        let gb = { (b: Int64) in String(format: "%.2f", Double(b) / 1e9) }
                        let text = switch p.phase {
                        case .downloading: "File \(p.fileIndex) of \(p.fileCount): \(gb(p.bytesDone)) of \(gb(p.bytesTotal)) GB"
                        case .verifying: "File \(p.fileIndex) of \(p.fileCount): checking its fingerprint"
                        case .verified: "File \(p.fileIndex) of \(p.fileCount): verified"
                        }
                        NetworkCenter.shared.downloads[id] = DownloadState(fraction: fraction, text: text, running: true)
                    }
                }
                downloads[id] = DownloadState(fraction: 1, text: "Downloaded and verified", running: false)
            } catch {
                downloads[id] = DownloadState(fraction: downloads[id]?.fraction ?? 0, text: "Stopped: \(error)", running: false)
            }
            await refresh()
        }
    }
}

extension NetworkCenter {
    /// `OpMac --download-model <id>`: downloads a catalogue model headless (the licence counts as
    /// accepted by whoever runs the command), prints the activity log as JSON lines, then quits.
    func downloadForTesting(_ id: String) {
        Task {
            while gate == nil { try? await Task.sleep(for: .milliseconds(50)) }
            guard let model = catalogue?.models.first(where: { $0.id == id }), let gate else {
                print(#"{"error":"unknown model id or no catalogue"}"#); exit(2)
            }
            var status: Int32 = 0
            do {
                let dir = try await ModelDownloader(gate: gate).download(model, into: Self.modelsDirectory, licenceAccepted: true)
                print(#"{"result":"downloaded and verified","path":"\#(dir.path)"}"#)
            } catch {
                print(#"{"error":"\#(String(describing: error).replacingOccurrences(of: "\"", with: "'"))"}"#)
                status = 1
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            for entry in ((try? await store?.networkLog(limit: 50)) ?? []).reversed() {
                if let data = try? encoder.encode(entry) { print(String(decoding: data, as: UTF8.self)) }
            }
            exit(status)
        }
    }
}

struct NetworkActivityView: View {
    @ObservedObject var center: NetworkCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Offline", isOn: Binding(get: { center.offline }, set: { center.setOffline($0) }))
                    .toggleStyle(.switch)
                Spacer()
                Picker("Show", selection: $center.filter) {
                    ForEach(NetworkCenter.Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
                Button("Refresh") { Task { await center.refresh() } }
                Button("Export…") { center.export() }
            }
            Table(center.entries) {
                TableColumn("Time") { e in Text(e.timestamp, format: .dateTime.day().month().hour().minute().second()) }
                    .width(min: 110, ideal: 130)
                TableColumn("Outcome") { e in
                    Text(e.outcome == .completed ? (e.status.map(String.init) ?? "ok") : "\(e.outcome.rawValue): \(e.detail ?? "")")
                        .foregroundStyle(e.outcome == .completed ? Color.primary : Color.red)
                }
                .width(min: 80, ideal: 140)
                TableColumn("Who") { e in Text(e.initiator) }.width(min: 80, ideal: 110)
                TableColumn("Purpose") { e in Text(e.purpose) }.width(min: 140, ideal: 220)
                TableColumn("Host") { e in Text(e.host) }.width(min: 100, ideal: 160)
                TableColumn("Path") { e in Text(e.path).lineLimit(1).truncationMode(.middle) }.width(min: 100, ideal: 200)
                TableColumn("Received") { e in Text(ByteCountFormatter.string(fromByteCount: Int64(e.bytesReceived), countStyle: .file)) }
                    .width(min: 60, ideal: 80)
            }
            Text("This is a record of the app's own network activity, kept on this Mac for 30 days. It is not proof that no data can leave the Mac; see docs/network-boundary.md.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(minWidth: 860, minHeight: 360)
        .task { await center.refresh() }
    }
}

struct ModelsSection: View {
    @ObservedObject var center: NetworkCenter
    @State private var pending: ModelCatalogue.Model?
    @State private var deleting: ModelCatalogue.Model?
    @State private var deleteError: String?

    var body: some View {
        Section("Models") {
            if let error = center.catalogueError { Text(error).foregroundStyle(.red) }
            ForEach(center.catalogue?.models ?? []) { model in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(model.name + (model.isDefault == true ? " (default)" : ""))
                        Spacer()
                        Text(String(format: "%.1f GB", Double(model.totalBytes) / 1e9)).foregroundStyle(.secondary)
                        if center.isInstalled(model) && center.downloads[model.id]?.running != true {
                            Text("Installed").foregroundStyle(.secondary)
                            Button("Delete…") { deleting = model }
                        } else {
                            Button("Download…") { pending = model }
                                .disabled(center.downloads[model.id]?.running == true || center.offline)
                        }
                    }
                    if let state = center.downloads[model.id] {
                        ProgressView(value: state.fraction)
                        Text(state.text).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if center.offline { Text("Turn off Offline to download models.").font(.caption).foregroundStyle(.secondary) }
            if let deleteError { Text(deleteError).font(.caption).foregroundStyle(.red) }
            let installed = (center.catalogue?.models ?? []).filter { center.isInstalled($0) }
            if installed.count > 1 {
                Picker("Planner model", selection: Binding(
                    get: { ModelHost.shared.installedModel()?.id ?? "" },
                    set: { id in
                        UserDefaults.standard.set(id, forKey: ModelHost.plannerKey)
                        ModelHost.shared.unload()
                        center.objectWillChange.send()
                    })) {
                    ForEach(installed) { Text($0.name).tag($0.id) }
                }
                .disabled(TaskCenter.shared.isBusy)
            }
        }
        .confirmationDialog(deleting.map { "Delete \($0.name)?" } ?? "", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let model = deleting { deleteError = center.delete(model) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("Its files are removed from this Mac (\(deleting.map { String(format: "%.1f GB", Double($0.totalBytes) / 1e9) } ?? "")). You can download it again later.")
        }
        .alert(item: $pending) { model in
            Alert(
                title: Text("Download \(model.name)?"),
                message: Text("Licence: \(model.licence) (\(model.licenceURL))\nSource: huggingface.co/\(model.repo) at \(model.revision.prefix(12))\nSize: \(String(format: "%.1f GB", Double(model.totalBytes) / 1e9)). Every file is checked against its SHA-256 before use, and each request appears in Network Activity."),
                primaryButton: .default(Text("Accept licence and download")) { center.download(model) },
                secondaryButton: .cancel())
        }
    }
}
