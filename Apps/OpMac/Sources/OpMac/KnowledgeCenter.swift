import AppKit
import CoreServices
import Foundation
import IOKit.ps
import OpKnowledge
import OpTools
import SwiftUI

/// Folder knowledge on the Mac (docs/design/folder-knowledge.md): the index of the folders the
/// user chose, kept up to date in the background, and the Knowledge section in Settings.
/// Nothing is indexed until the user adds a folder.
@MainActor
final class KnowledgeCenter: ObservableObject {
    static let shared = KnowledgeCenter()

    @Published private(set) var folders: [KnowledgeFolder] = []
    @Published private(set) var skipped: [KnowledgeFile] = []
    @Published private(set) var activity: KnowledgeActivity = .idle
    @Published private(set) var pausedByUser = false
    @Published private(set) var indexBytes: Int64 = 0
    @Published private(set) var error: String?

    private(set) var service: KnowledgeService?
    private var scheduler: KnowledgeScheduler?
    private var watcher: FolderEventWatcher?
    private var powerObserver: NSObjectProtocol?

    var index: KnowledgeIndex? { service?.index }

    func start() {
        guard service == nil else { return }
        let appData = AppModel.storeURL.deletingLastPathComponent().path
        do {
            let service = try KnowledgeService.open(appData: appData, home: NSHomeDirectory())
            self.service = service
            let scheduler = KnowledgeScheduler(
                service: service,
                power: { Self.powerState() },
                onActivity: { activity in Task { @MainActor in KnowledgeCenter.shared.activity = activity } },
                onScanned: { _, _ in Task { @MainActor in KnowledgeCenter.shared.refresh() } })
            self.scheduler = scheduler
            refresh()
            restartWatcher()
            scheduler.start()
            powerObserver = NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in scheduler.powerChanged() }
        } catch {
            self.error = "Could not open the knowledge index: \(error)"
        }
    }

    func refresh() {
        guard let index else { return }
        folders = (try? index.folders()) ?? []
        skipped = (try? index.skippedFiles(limit: 200)) ?? []
        indexBytes = (try? index.sizeOnDisk()) ?? 0
    }

    // MARK: Actions from the Knowledge section

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Index"
        panel.message = "Sevo reads the names and text of files in these folders to answer questions. The index stays on this Mac."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { add(url.path) }
    }

    func add(_ path: String) {
        guard let service else { return }
        do {
            let folder = try service.addFolder(path)
            error = nil
            refresh()
            restartWatcher()
            scheduler?.scanSoon(folder.path)
        } catch {
            self.error = "\(error)"
        }
    }

    func remove(_ folder: KnowledgeFolder) {
        do {
            try index?.removeFolder(folder.path)
            refresh()
            restartWatcher()
        } catch { self.error = "\(error)" }
    }

    func setPaused(_ folder: KnowledgeFolder, _ paused: Bool) {
        do {
            try index?.setState(paused ? .paused : .active, for: folder.path)
            refresh()
            if !paused { scheduler?.scanSoon(folder.path) }
        } catch { self.error = "\(error)" }
    }

    func reindex(_ folder: KnowledgeFolder) { scheduler?.scanSoon(folder.path) }

    func setPausedByUser(_ paused: Bool) {
        pausedByUser = paused
        scheduler?.setPausedByUser(paused)
    }

    /// The suggestions shown when nothing is indexed (never pre-ticked).
    var suggestions: [String] {
        let fm = FileManager.default
        let candidates = [fm.urls(for: .documentDirectory, in: .userDomainMask).first,
                          fm.urls(for: .desktopDirectory, in: .userDomainMask).first].compactMap { $0?.path }
        let indexed = Set(folders.map(\.path))
        return candidates.filter { !indexed.contains(KnowledgePaths.normalize($0)) }
    }

    // MARK: For tasks

    /// Read roots for the task's FileScope, the planner's "Indexed folders" block, and the tool.
    func taskSupport(taskFolder: String? = nil) -> (readRoots: [String], prompt: String?, tool: KnowledgeSearchTool?, index: KnowledgeIndex?) {
        guard let index else { return ([], nil, nil, nil) }
        let current = (try? index.folders()) ?? []
        guard !current.isEmpty else { return ([], nil, nil, nil) }
        return (current.map(\.path), KnowledgePrompt.lines(current), KnowledgeSearchTool(index: index, folderNameRoots: [taskFolder].compactMap { $0 } + FileScope.userFolderRoots()), index)
    }

    // MARK: Platform pieces

    private func restartWatcher() {
        watcher = nil
        let paths = folders.filter { $0.state == .active }.map(\.path)
        guard !paths.isEmpty, let scheduler else { return }
        watcher = FolderEventWatcher(paths: paths) { changed in
            for path in changed { scheduler.noteChange(at: path) }
        }
    }

    /// Low Power Mode from ProcessInfo; battery state from IOKit's power sources.
    nonisolated static func powerState() -> PowerState {
        var state = PowerState(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return state }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            state.onBattery = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue
            if let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                state.batteryLevel = Double(current) / Double(max)
            }
        }
        return state
    }
}

/// FSEvents for the indexed folders. Events only say where to look: the scheduler merges them
/// per folder and the scan decides what changed.
final class FolderEventWatcher {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "sevo.knowledge.fsevents", qos: .utility)
    private let handler: ([String]) -> Void

    init?(paths: [String], handler: @escaping ([String]) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderEventWatcher>.fromOpaque(info).takeUnretainedValue()
            let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
            let changed = (0..<count).compactMap { cfPaths[$0] as? String }
            watcher.handler(changed)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

struct KnowledgeSection: View {
    @ObservedObject var center: KnowledgeCenter
    @State private var showSkipped = false

    var body: some View {
        Section("Knowledge") {
            Text("Ask about the files in folders you choose. Sevo indexes their names and text, and the text of PDFs. The index stays on this Mac and is never sent anywhere.")
                .font(.caption).foregroundStyle(.secondary)
            if center.folders.isEmpty {
                Text("No folders indexed.").foregroundStyle(.secondary)
                ForEach(center.suggestions, id: \.self) { path in
                    LabeledContent((path as NSString).lastPathComponent) {
                        Button("Index") { center.add(path) }
                    }
                }
            }
            ForEach(center.folders, id: \.id) { folder in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(folder.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Menu {
                            Button("Re-index") { center.reindex(folder) }
                            Button(folder.state == .paused ? "Resume" : "Pause") { center.setPaused(folder, folder.state != .paused) }
                            Divider()
                            Button("Remove and Delete Its Index", role: .destructive) { center.remove(folder) }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                    Text(Self.status(folder, activity: center.activity)).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Add Folder…") { center.addFolder() }
                Spacer()
                if !center.folders.isEmpty {
                    Toggle("Pause indexing", isOn: Binding(get: { center.pausedByUser }, set: { center.setPausedByUser($0) }))
                }
            }
            if !center.folders.isEmpty {
                LabeledContent("Index size", value: ByteCountFormatter.string(fromByteCount: center.indexBytes, countStyle: .file))
                LabeledContent("Status", value: Self.activityText(center.activity))
            }
            if !center.skipped.isEmpty {
                DisclosureGroup("Skipped files (\(center.skipped.count))", isExpanded: $showSkipped) {
                    ForEach(center.skipped, id: \.id) { file in
                        LabeledContent((file.path as NSString).lastPathComponent, value: file.skipReason ?? "")
                            .help(file.path)
                    }
                }
            }
            if let error = center.error { Text(error).foregroundStyle(.red) }
        }
    }

    static func status(_ f: KnowledgeFolder, activity: KnowledgeActivity) -> String {
        if case .scanning(let path) = activity, path == f.path { return "Indexing… \(f.fileCount) files so far" }
        if f.state == .paused { return "Paused · \(f.fileCount) files" }
        guard let last = f.lastScan else { return "Waiting to index" }
        return "\(f.fileCount) files · up to date \(Self.since(Date(timeIntervalSince1970: last)))"
    }

    /// "just now" for the last minute, then "5 minutes ago", "yesterday".
    static func since(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.dateTimeStyle = .named
        return f.localizedString(for: date, relativeTo: now)
    }

    static func activityText(_ a: KnowledgeActivity) -> String {
        switch a {
        case .idle: return "Up to date"
        case .scanning: return "Indexing"
        case .paused(.byUser): return "Paused"
        case .paused(.lowPower): return "Paused in Low Power Mode"
        case .paused(.battery): return "Paused: battery below 20%"
        }
    }
}

struct CitedSourcesView: View {
    let sources: [KnowledgeCitations.Source]
    let taskFolder: URL

    var body: some View {
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sources").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(sources.enumerated()), id: \.offset) { n, source in
                    HStack(spacing: 6) {
                        Text("[\(n + 1)] \(source.label)").font(.callout).lineLimit(1).truncationMode(.middle)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([url(source.path)])
                        } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.borderless).help("Show in Finder")
                    }
                }
            }
        }
    }

    func url(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : taskFolder.appendingPathComponent(path)
    }
}
