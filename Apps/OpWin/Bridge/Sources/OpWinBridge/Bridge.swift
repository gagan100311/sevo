import Foundation
import OpCore
import OpNetwork
import OpSafety
import OpStorage

// C interface for the Windows shell. Every function returns a UTF-8 JSON string
// that the caller frees with `op_string_free`:
//   {"ok": true, ...}  or  {"ok": false, "error": "..."}
// Inputs are UTF-8, NUL-terminated. Calls are serialised by one lock, so the
// shell may call from any thread.

/// Bumped when a function is added or its JSON changes.
/// 0.2.0: tasks live in the shared SQLite store (op.sqlite, same schema as the Mac).
/// 0.3.0: requests run (op_configure, op_task_start/state/answer/undo, op_setting_get/set).
/// 0.4.0: the planner model through llama.cpp on Windows (op_models, op_runtime_check).
/// 0.5.0: NetworkGate, Offline, Network Activity and model downloads (op_network_*, op_model_*).
/// 0.6.0: voice (op_voice_*), task inputMode, voice answers to Level 2 cards, speech model downloads.
/// 0.7.0: folder knowledge (op_knowledge_*); a task outcome lists its sources.
/// 0.8.0: the updater asks before each check and logs what WinSparkle did (op_updater_check,
///        op_updater_log); settings updaterAutoCheck and updaterLastCheck.
/// 0.9.0: Recovery Centre (op_recovery_*); op_task_undo restores through it and asks the shell to
///        open Recovery when a file changed since (`needsRecovery`). `force` is ignored.
/// 0.10.0: network model provider (op_endpoint_*); op_task_start takes "local"; task state has networkModel.
/// 0.11.0: models bundled with the app (op_configure "bundledModels"; op_models entries say "bundled").
/// 0.12.0: op_model_delete removes a downloaded model (never a bundled one, never during a task);
///         setting plannerModel chooses which installed model plans.
public let bridgeVersion = "0.12.0"

/// The store's file name inside the data folder; the Mac uses the same name.
let storeFileName = "op.sqlite"

final class BridgeState: @unchecked Sendable {
    static let shared = BridgeState()
    private let lock = NSLock()
    private var store: SQLiteStore?
    /// The open data folder, and where skills ship (op_configure).
    var dataFolder: URL?
    var skillsFolder: URL?

    func run(_ body: (inout SQLiteStore?) throws -> String) -> String {
        lock.lock()
        defer { lock.unlock() }
        do {
            return try body(&store)
        } catch {
            return Reply.error("\(error)")
        }
    }
}

/// Runs async store work to completion for the synchronous C interface. Callers are
/// the shell's own threads (never Swift concurrency threads), so blocking is safe.
func blocking<T>(_ body: @escaping () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.result!.get()
}

/// Written by the detached task before the semaphore is signalled, read after the wait.
final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

enum BridgeError: Error, CustomStringConvertible {
    case notOpen, emptyInput, badInput(String)

    var description: String {
        switch self {
        case .notOpen: "The data folder is not open; call op_open first."
        case .emptyInput: "The request is empty."
        case .badInput(let detail): "Could not read the input: \(detail)"
        }
    }
}

enum Reply {
    private struct Failure: Encodable { let ok = false; let error: String }

    static func error(_ message: String) -> String {
        (try? json(Failure(error: message))) ?? #"{"ok":false,"error":"unknown"}"#
    }

    /// `{"ok":true,"<key>":<value>}`
    static func ok<T: Encodable>(_ key: String, _ value: T) throws -> String {
        let keyJSON = try json(key)
        return #"{"ok":true,"# + keyJSON + ":" + (try json(value)) + "}"
    }

    static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

/// Copies a Swift string into memory the caller frees with `op_string_free`.
func makeCString(_ string: String) -> UnsafeMutablePointer<CChar> {
    let bytes = Array(string.utf8CString)
    let pointer = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
    pointer.initialize(from: bytes, count: bytes.count)
    return pointer
}

func string(_ pointer: UnsafePointer<CChar>?) -> String? {
    pointer.map { String(cString: $0) }
}

// MARK: - Functions (Swift API, used by tests and wrapped below for C)

public enum Bridge {
    struct Info: Encodable {
        let bridge: String
        let contractVersion: String
        let storage: String
        let storeSchemaVersion: Int32
        let sqliteVersion: String
    }

    struct Opened: Encodable {
        let ok = true
        let path: String
        let schemaVersion: Int32
        /// Tasks copied from an old tasks.jsonl on this open (0 when there was none).
        let importedTasks: Int
    }

    public static func info() -> String {
        let info = Info(bridge: bridgeVersion, contractVersion: "0", storage: "sqlite",
                        storeSchemaVersion: SQLiteStore.schemaVersion, sqliteVersion: SQLiteStore.libraryVersion)
        return (try? Reply.ok("info", info)) ?? Reply.error("encode")
    }

    /// Opens (or creates) the data folder, e.g. %LOCALAPPDATA%\Sevo, and the store in it.
    /// Tasks from an old tasks.jsonl are imported once.
    public static func open(directory: String) -> String {
        BridgeState.shared.run { store in
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(storeFileName)
            store = nil  // close any earlier store before opening another
            TaskRuns.shared.reset()
            RecoveryHost.shared.reset()
            let opened = try SQLiteStore(path: url.path)
            let imported = try LegacyTaskLog.importIfPresent(in: folder, into: opened)
            let version = try blocking { try await opened.schemaVersionOnDisk() }
            try NetworkHost.shared.start(store: opened)
            VoiceHost.shared.load(replyAloud: try blocking { try await opened.setting(VoiceHost.replyAloudKey) },
                                  speechModel: try blocking { try await opened.setting(VoiceHost.speechModelKey) })
            ModelHost.shared.preferredId = try blocking { try await opened.setting(ModelHost.plannerKey) }
            if let gate = NetworkHost.shared.currentGate { try ModelEndpointHost.shared.start(store: opened, gate: gate) }
            store = opened
            BridgeState.shared.dataFolder = folder
            // Knowledge is optional: if its index can't open, tasks still run without it.
            do { try KnowledgeHost.shared.start(dataFolder: folder) } catch { KnowledgeHost.shared.stop() }
            // Copy retention runs at launch: expired copies go, receipts are marked, expired items leave
            // Sevo's Trash. History (a year) is pruned after tasks, not here, so an import of older
            // tasks on this open is never removed straight away. Best effort: never blocks opening.
            if let catalog = try? recoveryCatalog(opened) { _ = try? blocking { try await catalog.applyRetention(history: false) } }
            return try Reply.json(Opened(path: url.path, schemaVersion: version, importedTasks: imported))
        }
    }

    /// Records a Quick Panel request as a task. Planning and execution arrive in later milestones.
    public static func submit(text: String, now: Date = Date()) -> String {
        BridgeState.shared.run { store in
            guard let store else { throw BridgeError.notOpen }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw BridgeError.emptyInput }
            let task = TaskRecord(id: UUID().uuidString.lowercased(), createdAt: now.timeIntervalSince1970,
                                  input: trimmed, inputMode: "text")
            try blocking { try await store.insert(task) }
            return try Reply.ok("task", task)
        }
    }

    public static func recent(limit: Int) -> String {
        BridgeState.shared.run { store in
            guard let store else { throw BridgeError.notOpen }
            let tasks = try blocking { try await store.recentTasks(limit: max(0, limit)) }
            return try Reply.ok("tasks", tasks)
        }
    }

    /// Runs the safety engine on one plan step and its tool definition (contract JSON).
    public static func decide(stepJSON: String, toolJSON: String) -> String {
        BridgeState.shared.run { _ in
            let decoder = JSONDecoder()
            let step: PlanStep
            let tool: ToolDefinition
            do {
                step = try decoder.decode(PlanStep.self, from: Data(stepJSON.utf8))
                tool = try decoder.decode(ToolDefinition.self, from: Data(toolJSON.utf8))
            } catch {
                throw BridgeError.badInput("\(error)")
            }
            return try Reply.ok("decision", RiskEngine().decide(step: step, tool: tool))
        }
    }

    // MARK: Tasks (0.3.0)

    struct Configuration: Decodable {
        /// Folder of builtin skill manifests (`skills` next to OpWin.exe).
        var skills: String?
        /// The model catalogue (`models.v0.json` next to OpWin.exe).
        var catalogue: String?
        /// Models shipped with the app (`Models` next to OpWin.exe), read-only.
        var bundledModels: String?
    }

    /// Tells the core where the app's own files are. Call once, before op_task_start.
    public static func configure(json: String) -> String {
        BridgeState.shared.run { _ in
            let config: Configuration
            do { config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8)) } catch {
                throw BridgeError.badInput("\(error)")
            }
            BridgeState.shared.skillsFolder = config.skills.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ModelHost.shared.bundledFolder = config.bundledModels.map { URL(fileURLWithPath: $0, isDirectory: true) }
            let count = TaskRuns.loadSkillCount(BridgeState.shared.skillsFolder)
            var catalogueError: String?
            if let path = config.catalogue {
                do { ModelHost.shared.catalogue = try ModelCatalogue.load(from: URL(fileURLWithPath: path)) } catch {
                    catalogueError = "Could not read the model catalogue: \(error)"
                }
            }
            struct Configured: Encodable { let ok = true; let skills: Int; let models: Int; let catalogueError: String? }
            return try Reply.json(Configured(skills: count, models: ModelHost.shared.windowsModels.count, catalogueError: catalogueError))
        }
    }

    struct StartRequest: Decodable {
        var text: String
        /// The task folder; defaults to the saved setting.
        var folder: String?
        /// "text" (typed) or "voice" (spoken, op_voice_* produced the text).
        var inputMode: String?
        /// Skip the network model ("Run on this computer instead"). There is no silent fallback.
        var local: Bool?
    }

    /// Starts planning a request in the task folder. Poll op_task_state for progress.
    public static func taskStart(json: String) -> String {
        BridgeState.shared.run { store in
            guard let store, let dataFolder = BridgeState.shared.dataFolder else { throw BridgeError.notOpen }
            let request: StartRequest
            do { request = try JSONDecoder().decode(StartRequest.self, from: Data(json.utf8)) } catch {
                throw BridgeError.badInput("\(error)")
            }
            let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw BridgeError.emptyInput }
            var folder = request.folder
            if folder == nil || folder!.isEmpty {
                folder = try blocking { try await store.setting(TaskRuns.folderKey) }
            }
            guard let folder, !folder.isEmpty else { throw BridgeError.badInput("No task folder is set. Choose one in Settings.") }
            let environment = RunEnvironment(dataFolder: dataFolder, skillsFolder: BridgeState.shared.skillsFolder)
            let mode = request.inputMode == "voice" ? "voice" : "text"
            return try Reply.ok("task", TaskRuns.shared.start(request: text, folder: folder, store: store,
                                                              environment: environment, inputMode: mode,
                                                              local: request.local ?? false))
        }
    }

    public static func taskState(id: String) -> String {
        BridgeState.shared.run { _ in try Reply.ok("task", TaskRuns.shared.run(id).state) }
    }

    struct Answer: Decodable {
        var approve: Bool
        /// "click" (on the card's button) or "keypress" (Enter). Level 3 needs "click".
        /// Voice answers come through op_voice_event, never here.
        var by: String
    }

    /// The user's answer to the card the task is showing.
    public static func taskAnswer(id: String, json: String) -> String {
        // Not under the bridge lock: the run resumes on its own task and may need the store.
        do {
            let answer = try JSONDecoder().decode(Answer.self, from: Data(json.utf8))
            guard let gesture = ResolvedBy(rawValue: answer.by), gesture == .click || gesture == .keypress else {
                throw BridgeError.badInput("by must be click or keypress")
            }
            return try Reply.ok("task", TaskRuns.shared.answer(id, approve: answer.approve, by: gesture))
        } catch let error as DecodingError {
            return Reply.error(BridgeError.badInput("\(error)").description)
        } catch {
            return Reply.error("\(error)")
        }
    }

    /// Undo through the Recovery Centre (0.6.0): a recovery.restore step with its own receipt. When a
    /// file changed since the task, nothing is restored here: the state says `needsRecovery`, and the
    /// shell opens Recovery, where the user chooses per file. `force` is ignored (nothing is
    /// overwritten silently).
    public static func taskUndo(id: String, force: Bool) -> String {
        BridgeState.shared.run { store in
            let run = try TaskRuns.shared.run(id)
            guard run.state.outcome?.canUndo == true, run.state.phase == .done else { throw TaskRunError.cannotUndo }
            let catalog = try recoveryCatalog(store)
            let plan = try blocking { await catalog.plan(taskId: id) }
            if !plan.conflicts.isEmpty || !plan.laterSteps.isEmpty {
                let n = plan.conflicts.count
                run.update {
                    $0.undoText = n > 0
                        ? "\(n) file\(n == 1 ? " was" : "s were") changed since. Open Recovery to choose what happens to \(n == 1 ? "it" : "them")."
                        : "A later task changed the same files. Open Recovery to restore them together."
                    $0.needsRecovery = true
                }
                return try Reply.ok("task", run.state)
            }
            run.update { $0.undoing = true }
            let result = try blocking { try await catalog.restore(taskId: id, plan: plan) }
            run.update {
                $0.undoText = result.text
                if result.notRun == nil { $0.phase = .undone }
                $0.undoing = false
            }
            return try Reply.ok("task", run.state)
        }
    }

    // MARK: Models (0.4.0)

    struct ModelEntry: Encodable {
        let id: String
        let name: String
        let licence: String
        let licenceURL: String
        /// huggingface.co/<repo> at <revision>
        let source: String
        let bytes: Int64
        let isDefault: Bool
        let installed: Bool
        /// Installed with the app (the full installer's model), not downloaded.
        let bundled: Bool
        /// While or after a download in this session.
        let download: NetworkHost.Download?
    }

    struct ModelList: Encodable {
        let ok = true
        let models: [ModelEntry]
        /// The model a request would use now (nil: none installed).
        let active: String?
        let loaded: Bool
        let folder: String?
    }

    /// The catalogue's Windows (llama.cpp) models and whether each is downloaded.
    public static func models() -> String {
        BridgeState.shared.run { _ in
            let host = ModelHost.shared
            let data = BridgeState.shared.dataFolder
            let root = data.map(ModelHost.modelsFolder)
            let entries = host.windowsModels.map { m in
                ModelEntry(id: m.id, name: m.name, licence: m.licence, licenceURL: m.licenceURL,
                           source: "huggingface.co/\(m.repo) at \(m.revision.prefix(12))", bytes: m.totalBytes,
                           isDefault: m.id == host.defaultModel?.id,
                           installed: host.folder(of: m, data: data) != nil,
                           bundled: host.isBundled(m, data: data),
                           download: NetworkHost.shared.downloadStates[m.id])
            }
            return try Reply.json(ModelList(models: entries, active: data.flatMap { host.installedModel(data: $0)?.id },
                                            loaded: host.isLoaded, folder: root?.path))
        }
    }

    /// Loads llama.cpp's backends without a model (the self-test proves the shipped DLLs work).
    public static func runtimeCheck() -> String {
        BridgeState.shared.run { _ in try Reply.ok("runtime", ModelHost.runtimeCheck()) }
    }

    // MARK: Network (0.5.0)

    struct NetworkState: Encodable {
        let ok = true
        let offline: Bool
        let downloads: [String: NetworkHost.Download]
    }

    public static func networkState() -> String {
        BridgeState.shared.run { _ in
            try Reply.json(NetworkState(offline: NetworkHost.shared.offline, downloads: NetworkHost.shared.downloadStates))
        }
    }

    public static func setOffline(_ value: Bool) -> String {
        BridgeState.shared.run { _ in
            try NetworkHost.shared.setOffline(value)
            return try Reply.ok("offline", value)
        }
    }

    /// Newest first. `filter`: all, blocked or failed.
    public static func networkLog(limit: Int, filter: String) -> String {
        BridgeState.shared.run { _ in
            let outcome: NetworkLogEntry.Outcome? = switch filter {
            case "blocked": .blocked
            case "failed": .failed
            default: nil
            }
            return try Reply.ok("entries", NetworkHost.shared.log(limit: max(0, min(limit, 5000)), outcome: outcome))
        }
    }

    /// Starts downloading a catalogue model; poll op_models or op_network_state for progress.
    public static func modelDownload(id: String, licenceAccepted: Bool) -> String {
        BridgeState.shared.run { _ in
            guard let data = BridgeState.shared.dataFolder else { throw BridgeError.notOpen }
            let speech = ModelHost.shared.catalogue?.speechModels ?? []
            guard let model = (ModelHost.shared.windowsModels + speech).first(where: { $0.id == id }) else {
                throw BridgeError.badInput("unknown model \(id)")
            }
            let root = ModelHost.modelsFolder(data)
            try NetworkHost.shared.download(model, into: root, licenceAccepted: licenceAccepted)
            // A speech model brings the voice-activity model (MIT) with it; the licence prompt names both.
            if model.role == "speechToText", let vad = ModelHost.shared.catalogue?.voiceActivityModel,
               !ModelCatalogue.isInstalled(vad, in: root), NetworkHost.shared.downloadStates[vad.id]?.running != true {
                try NetworkHost.shared.download(vad, into: root, licenceAccepted: licenceAccepted)
            }
            return try Reply.ok("download", NetworkHost.shared.downloadStates[id])
        }
    }

    public static func modelDelete(id: String) -> String {
        BridgeState.shared.run { _ in
            let host = ModelHost.shared
            guard let data = BridgeState.shared.dataFolder else { throw BridgeError.notOpen }
            guard let model = host.windowsModels.first(where: { $0.id == id }) else { throw BridgeError.badInput("no model \(id)") }
            guard !TaskRuns.shared.isBusy else { return Reply.error("Wait for the current task to finish, then delete the model.") }
            guard !host.isBundled(model, data: data) else { return Reply.error("\(model.name) came with Sevo and can't be deleted.") }
            let folder = ModelHost.modelsFolder(data).appendingPathComponent(model.id, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path) else { return Reply.error("\(model.name) is not downloaded.") }
            host.unload()
            try FileManager.default.removeItem(at: folder)
            return try Reply.ok("deleted", id)
        }
    }

    public static func modelCancel(id: String) -> String {
        NetworkHost.shared.cancel(id)
        return (try? Reply.ok("cancelled", id)) ?? Reply.error("encode")
    }

    // MARK: Folder knowledge (0.7.0)

    public static func knowledgeState() -> String {
        BridgeState.shared.run { _ in try Reply.json(KnowledgeHost.shared.state()) }
    }

    public static func knowledgeAdd(path: String) -> String {
        BridgeState.shared.run { _ in try Reply.ok("folder", KnowledgeHost.shared.add(path)) }
    }

    public static func knowledgeRemove(path: String) -> String {
        BridgeState.shared.run { _ in
            try KnowledgeHost.shared.remove(path)
            return try Reply.ok("removed", path)
        }
    }

    public static func knowledgePause(path: String, paused: Bool) -> String {
        BridgeState.shared.run { _ in
            try KnowledgeHost.shared.setPaused(path, paused)
            return try Reply.ok("paused", paused)
        }
    }

    public static func knowledgeReindex(path: String) -> String {
        BridgeState.shared.run { _ in
            try KnowledgeHost.shared.reindex(path)
            return try Reply.ok("reindex", path)
        }
    }

    public static func knowledgePauseAll(_ paused: Bool) -> String {
        BridgeState.shared.run { _ in
            try KnowledgeHost.shared.setPausedByUser(paused)
            return try Reply.ok("paused", paused)
        }
    }

    /// `json`: an array of changed paths from the shell's watchers. Doesn't take the store lock.
    public static func knowledgeChanged(json: String) -> String {
        do {
            let paths = try JSONDecoder().decode([String].self, from: Data(json.utf8))
            try KnowledgeHost.shared.changed(paths)
            return try Reply.ok("noted", paths.count)
        } catch {
            return Reply.error("\(error)")
        }
    }

    public static func knowledgePowerChanged() -> String {
        KnowledgeHost.shared.powerChanged()
        return (try? Reply.ok("noted", true)) ?? Reply.error("encode")
    }

    // MARK: Updater (0.8.0)

    /// Asks whether the updater may fetch `url` now. `{"ok":true,"allowed":false,"reason":...,"text":...}`
    /// when the policy says no (already logged as blocked).
    public static func updaterCheck(url: String, purpose: String) -> String {
        struct Answer: Encodable {
            let ok = true
            let allowed: Bool
            let reason: String?
            let text: String?
        }
        return BridgeState.shared.run { _ in
            guard let parsed = URL(string: url), parsed.host != nil else { throw BridgeError.badInput("not a URL: \(url)") }
            switch try NetworkHost.shared.updaterDecision(parsed, purpose: purpose.isEmpty ? "Check for updates" : purpose) {
            case .allow:
                return try Reply.json(Answer(allowed: true, reason: nil, text: nil))
            case .block(let reason):
                let text = reason == .offline ? "Update checks are blocked while Offline is on."
                    : "The update request to \(parsed.host ?? "an unknown host") was blocked (\(reason.rawValue))."
                return try Reply.json(Answer(allowed: false, reason: reason.rawValue, text: text))
            }
        }
    }

    struct UpdaterLog: Decodable {
        var purpose: String
        var url: String?
        var outcome: String
        var detail: String?
        var durationMs: Double?
    }

    /// Logs what WinSparkle did: `{"purpose","url","outcome":"completed|failed|blocked","detail","durationMs"}`.
    public static func updaterLog(json: String) -> String {
        BridgeState.shared.run { _ in
            let entry = try JSONDecoder().decode(UpdaterLog.self, from: Data(json.utf8))
            guard let outcome = NetworkLogEntry.Outcome(rawValue: entry.outcome) else {
                throw BridgeError.badInput("unknown outcome \(entry.outcome)")
            }
            let duration = entry.durationMs ?? 0
            try NetworkHost.shared.recordUpdater(purpose: entry.purpose, url: entry.url.flatMap(URL.init(string:)),
                                                 outcome: outcome, detail: entry.detail, durationMs: duration,
                                                 started: Date().addingTimeInterval(-duration / 1000))
            return try Reply.ok("logged", true)
        }
    }

    /// Settings the shell may read and write. Others stay with the core.
    static let shellSettings: Set<String> = [TaskRuns.folderKey, "firstRunCompleted",
                                             VoiceHost.replyAloudKey, VoiceHost.speechModelKey,
                                             "updaterAutoCheck", "updaterLastCheck", ModelHost.plannerKey]

    public static func settingGet(key: String) -> String {
        BridgeState.shared.run { store in
            guard let store else { throw BridgeError.notOpen }
            guard shellSettings.contains(key) else { throw BridgeError.badInput("unknown setting \(key)") }
            let value = try blocking { try await store.setting(key) }
            return try Reply.ok("value", value)
        }
    }

    public static func settingSet(key: String, value: String) -> String {
        BridgeState.shared.run { store in
            guard let store else { throw BridgeError.notOpen }
            guard shellSettings.contains(key) else { throw BridgeError.badInput("unknown setting \(key)") }
            try blocking { try await store.setSetting(key, value) }
            VoiceHost.shared.settingChanged(key, value)
            if key == ModelHost.plannerKey { ModelHost.shared.preferredId = value.isEmpty ? nil : value }
            return try Reply.ok("value", value)
        }
    }
}

// MARK: - C entry points

@_cdecl("op_string_free")
public func op_string_free(_ pointer: UnsafeMutablePointer<CChar>?) {
    pointer?.deallocate()
}

@_cdecl("op_bridge_info")
public func op_bridge_info() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.info())
}

@_cdecl("op_open")
public func op_open(_ directory: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    guard let directory = string(directory) else { return makeCString(Reply.error("No folder given.")) }
    return makeCString(Bridge.open(directory: directory))
}

@_cdecl("op_submit")
public func op_submit(_ text: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.submit(text: string(text) ?? ""))
}

@_cdecl("op_recent")
public func op_recent(_ limit: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recent(limit: Int(limit)))
}

@_cdecl("op_decide")
public func op_decide(_ step: UnsafePointer<CChar>?, _ tool: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.decide(stepJSON: string(step) ?? "", toolJSON: string(tool) ?? ""))
}

@_cdecl("op_configure")
public func op_configure(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.configure(json: string(json) ?? "{}"))
}

@_cdecl("op_task_start")
public func op_task_start(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.taskStart(json: string(json) ?? ""))
}

@_cdecl("op_task_state")
public func op_task_state(_ id: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.taskState(id: string(id) ?? ""))
}

@_cdecl("op_task_answer")
public func op_task_answer(_ id: UnsafePointer<CChar>?, _ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.taskAnswer(id: string(id) ?? "", json: string(json) ?? ""))
}

@_cdecl("op_task_undo")
public func op_task_undo(_ id: UnsafePointer<CChar>?, _ force: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.taskUndo(id: string(id) ?? "", force: force != 0))
}

@_cdecl("op_setting_get")
public func op_setting_get(_ key: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.settingGet(key: string(key) ?? ""))
}

@_cdecl("op_setting_set")
public func op_setting_set(_ key: UnsafePointer<CChar>?, _ value: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.settingSet(key: string(key) ?? "", value: string(value) ?? ""))
}

@_cdecl("op_models")
public func op_models() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.models())
}

@_cdecl("op_runtime_check")
public func op_runtime_check() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.runtimeCheck())
}

@_cdecl("op_network_state")
public func op_network_state() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.networkState())
}

@_cdecl("op_network_set_offline")
public func op_network_set_offline(_ offline: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.setOffline(offline != 0))
}

@_cdecl("op_network_log")
public func op_network_log(_ limit: Int32, _ filter: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.networkLog(limit: Int(limit), filter: string(filter) ?? "all"))
}

@_cdecl("op_model_download")
public func op_model_download(_ id: UnsafePointer<CChar>?, _ licenceAccepted: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.modelDownload(id: string(id) ?? "", licenceAccepted: licenceAccepted != 0))
}

@_cdecl("op_updater_check")
public func op_updater_check(_ url: UnsafePointer<CChar>?, _ purpose: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.updaterCheck(url: string(url) ?? "", purpose: string(purpose) ?? ""))
}

@_cdecl("op_updater_log")
public func op_updater_log(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.updaterLog(json: string(json) ?? ""))
}

@_cdecl("op_model_delete")
public func op_model_delete(_ id: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.modelDelete(id: string(id) ?? ""))
}

@_cdecl("op_model_cancel")
public func op_model_cancel(_ id: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.modelCancel(id: string(id) ?? ""))
}

@_cdecl("op_knowledge_state")
public func op_knowledge_state() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgeState())
}

@_cdecl("op_knowledge_add")
public func op_knowledge_add(_ path: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgeAdd(path: string(path) ?? ""))
}

@_cdecl("op_knowledge_remove")
public func op_knowledge_remove(_ path: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgeRemove(path: string(path) ?? ""))
}

@_cdecl("op_knowledge_pause")
public func op_knowledge_pause(_ path: UnsafePointer<CChar>?, _ paused: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgePause(path: string(path) ?? "", paused: paused != 0))
}

@_cdecl("op_knowledge_reindex")
public func op_knowledge_reindex(_ path: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgeReindex(path: string(path) ?? ""))
}

@_cdecl("op_knowledge_pause_all")
public func op_knowledge_pause_all(_ paused: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgePauseAll(paused != 0))
}

@_cdecl("op_knowledge_changed")
public func op_knowledge_changed(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgeChanged(json: string(json) ?? "[]"))
}

@_cdecl("op_knowledge_power_changed")
public func op_knowledge_power_changed() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.knowledgePowerChanged())
}
