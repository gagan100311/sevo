import Foundation
import OpCore
import OpJournal
import OpSafety

/// Shared helpers for the journaled file tools.
struct FileToolSupport {
    let scope: FileScope
    let fs: any JournalFileSystem

    func string(_ args: [String: JSONValue], _ name: String) throws -> String {
        guard case .string(let s)? = args[name], !s.isEmpty else { throw FileToolError.missingArgument(name) }
        return s
    }

    func strings(_ args: [String: JSONValue], _ name: String) throws -> [String] {
        switch args[name] {
        case .string(let s)?: return [s]
        case .array(let list)?:
            let values = list.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
            guard !values.isEmpty, values.count == list.count else { throw FileToolError.emptyTargets }
            return values
        default: throw FileToolError.missingArgument(name)
        }
    }

    func existing(_ path: String) throws -> String {
        let full = try scope.resolve(path)
        guard fs.exists(full) else { throw FileToolError.notFound(path) }
        return full
    }

    /// An existing file for a tool that only reads: inside the task folder or an indexed folder.
    /// A relative name missing from the task folder is looked up in the indexed folders, in order
    /// (planners often write "Inbox" for an indexed folder's Inbox).
    func existingForReading(_ path: String) throws -> String {
        let slashed = FileScope.slashed(path)
        // "~/Documents": the user's home, readable only where it is indexed.
        if slashed == "~" || slashed.hasPrefix("~/") {
            let full = FileScope.slashed(Self.home) + slashed.dropFirst()
            if let resolved = try? scope.resolveForReading(full), fs.exists(resolved) { return resolved }
            throw Self.userFolderError(slashed) ?? FileToolError.outsideScope(path)
        }
        let full: String
        do { full = try scope.resolveForReading(path) } catch {
            throw Self.userFolderError(slashed) ?? error
        }
        if fs.exists(full) { return full }
        if !(slashed.hasPrefix("/") || FileScope.hasDrive(slashed)) {
            for readRoot in scope.readRoots {
                let candidate = readRoot + "/" + slashed
                if let resolved = try? scope.resolveForReading(candidate), fs.exists(resolved) { return resolved }
            }
            // "Documents" for an indexed folder named Documents (planners name the folder, not its path).
            let name = slashed.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if let root = scope.readRoots.first(where: { ($0 as NSString).lastPathComponent.lowercased() == name }) {
                return FileScope.driveForm(root)
            }
            // "Downloads/report.pdf": a path inside a home folder that is a read root.
            if let first = name.split(separator: "/").first.map(String.init),
               FileScope.userFolderNames.contains(where: { $0.lowercased() == first }) {
                let candidate = FileScope.slashed(Self.home) + "/" + slashed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if let resolved = try? scope.resolveForReading(candidate), fs.exists(resolved) { return resolved }
            }
        }
        throw Self.userFolderError(slashed) ?? FileToolError.notFound(path)
    }

    static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    /// Home folders people ask for by name. A plain "Nothing at Documents" reads as if the folder
    /// were empty; say where Sevo can look instead.
    static let userFolders = ["documents", "downloads", "desktop", "pictures", "music", "movies", "videos"]

    static func userFolderError(_ slashed: String) -> FileToolError? {
        var name = slashed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if name.hasPrefix("~/") { name.removeFirst(2) }
        guard !name.contains("/"), userFolders.contains(name.lowercased()) else { return nil }
        return .userFolderNotAvailable(name.prefix(1).uppercased() + name.dropFirst())
    }

    func ref(_ full: String) -> ObjectRef {
        ObjectRef(kind: fs.isDirectory(full) ? "folder" : "file", id: full, path: scope.display(full),
                  label: (full as NSString).lastPathComponent)
    }

    func fingerprint(_ full: String) -> FileFingerprint {
        let f = fs.fingerprint(full)
        return FileFingerprint(path: full, exists: f.exists, size: f.size, modified: f.modified, inode: f.inode,
                               contentHash: FileFingerprint.contentHash(of: full, size: f.size, fs: fs))
    }

    static func tool(_ id: String, _ title: String, effect: ToolEffect, destructive: Bool = false,
                     mechanism: RecoveryMechanism, roles: [String: ArgumentRole], input: JSONValue) -> ToolDefinition {
        ToolDefinition(id: id, title: title, category: .files, effect: effect, destructive: destructive,
                       recovery: ToolRecovery(class: .restorable, mechanism: mechanism), input: input,
                       argumentRoles: roles, supportsDryRun: true, editions: [.direct, .windows], permissions: [.fileWrite])
    }

    static func schema(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object(["type": .string("object"), "required": .array(required.map(JSONValue.string)),
                 "properties": .object(properties), "additionalProperties": .bool(false)])
    }

    static let pathProperty: JSONValue = .object(["type": .string("string"), "description": .string("Path inside the task's folder")])
    static let pathsProperty: JSONValue = .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                                   "minItems": .number(1), "description": .string("Paths inside the task's folder")])
    static let textProperty: JSONValue = .object(["type": .string("string")])
}

/// Renames one file or folder in place. Undo: rename back.
public struct RenameTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.rename", "Rename", effect: .modify, mechanism: .pathRecord,
                             roles: ["target": .control, "newName": .control],
                             input: FileToolSupport.schema(["target": FileToolSupport.pathProperty, "newName": FileToolSupport.textProperty],
                                                           required: ["target", "newName"]))
    }

    func plan(_ args: [String: JSONValue]) throws -> (from: String, to: String) {
        let from = try s.existing(try s.string(args, "target"))
        let name = try s.string(args, "newName")
        guard FileScope.validName(name) else { throw FileToolError.invalidName(name) }
        let to = ((from as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
        guard from != to else { throw FileToolError.alreadyExists(s.scope.display(to)) }
        guard !s.fs.exists(to) else { throw FileToolError.alreadyExists(s.scope.display(to)) }
        return (from, to)
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let p = try plan(args)
        return PreviewDiff(changes: [PreviewChange(.rename, s.ref(p.from), before: s.scope.display(p.from), after: s.scope.display(p.to))],
                           fingerprints: [s.fingerprint(p.from), s.fingerprint(p.to)])
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] {
        let p = try plan(args)
        return [.move(from: p.from, to: p.to)]
    }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let p = try plan(args)
        try s.fs.move(p.from, to: p.to)
        return ToolResult(output: .object(["path": .string(s.scope.display(p.to))]), origins: [.system])
    }
}

/// Moves files or folders into a folder. Undo: move back.
public struct MoveTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.move", "Move", effect: .modify, mechanism: .pathRecord,
                             roles: ["targets": .control, "destination": .control],
                             input: FileToolSupport.schema(["targets": FileToolSupport.pathsProperty, "destination": FileToolSupport.pathProperty],
                                                           required: ["targets", "destination"]))
    }

    func plan(_ args: [String: JSONValue]) throws -> [(from: String, to: String)] {
        let folder = try s.scope.resolve(try s.string(args, "destination"))
        guard s.fs.isDirectory(folder) else { throw FileToolError.notAFolder(s.scope.display(folder)) }
        var moves: [(String, String)] = []
        var seen: Set<String> = []
        for target in try s.strings(args, "targets") {
            let from = try s.existing(target)
            let to = (folder as NSString).appendingPathComponent((from as NSString).lastPathComponent)
            if from == to { continue }
            guard !folder.hasPrefix(from + "/") else { throw FileToolError.invalidName(target) }
            guard !s.fs.exists(to), !seen.contains(to) else { throw FileToolError.alreadyExists(s.scope.display(to)) }
            seen.insert(to)
            moves.append((from, to))
        }
        return moves
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let moves = try plan(args)
        return PreviewDiff(changes: moves.map { PreviewChange(.move, s.ref($0.from), before: s.scope.display($0.from), after: s.scope.display($0.to)) },
                           fingerprints: moves.flatMap { [s.fingerprint($0.from), s.fingerprint($0.to)] })
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] {
        try plan(args).map { .move(from: $0.from, to: $0.to) }
    }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let moves = try plan(args)
        for m in moves { try s.fs.move(m.from, to: m.to) }
        return ToolResult(output: .object(["moved": .array(moves.map { .string(s.scope.display($0.to)) })]), origins: [.system])
    }
}

/// Moves files or folders to the Trash. Undo: put back from the Trash.
public struct TrashTool: ExecutableTool {
    let s: FileToolSupport
    let trashBackend: any TrashBackend
    public init(scope: FileScope, trash: any TrashBackend = SystemTrash(), fileSystem: any JournalFileSystem = LocalFileSystem()) {
        s = .init(scope: scope, fs: fileSystem)
        trashBackend = trash
    }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.trash", "Move to Trash", effect: .delete, destructive: true, mechanism: .trash,
                             roles: ["targets": .control],
                             input: FileToolSupport.schema(["targets": FileToolSupport.pathsProperty], required: ["targets"]))
    }

    func plan(_ args: [String: JSONValue]) throws -> [String] {
        let targets = try s.strings(args, "targets").map { try s.existing($0) }
        guard !targets.contains(s.scope.root) else { throw FileToolError.outsideScope(".") }
        return Array(Set(targets)).sorted()
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let targets = try plan(args)
        return PreviewDiff(changes: targets.map { PreviewChange(.trash, s.ref($0), before: s.scope.display($0)) },
                           fingerprints: targets.map(s.fingerprint))
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] {
        try plan(args).map { .move(from: $0, to: nil) }
    }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        var moves: [PathMove] = []
        for target in try plan(args) {
            moves.append(PathMove(from: target, to: try trashBackend.trash(target)))
        }
        return ToolResult(output: .object(["trashed": .number(Double(moves.count))]), origins: [.system], moves: moves)
    }
}

/// Creates a folder. Undo: remove it if still empty and unchanged.
public struct CreateFolderTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.createFolder", "Create folder", effect: .create, mechanism: .pathRecord,
                             roles: ["path": .control],
                             input: FileToolSupport.schema(["path": FileToolSupport.pathProperty], required: ["path"]))
    }

    func plan(_ args: [String: JSONValue]) throws -> String {
        let path = try s.scope.resolve(try s.string(args, "path"))
        guard !s.fs.exists(path) else { throw FileToolError.alreadyExists(s.scope.display(path)) }
        return path
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let path = try plan(args)
        return PreviewDiff(changes: [PreviewChange(.create, ObjectRef(kind: "folder", id: path, path: s.scope.display(path)), after: s.scope.display(path))],
                           fingerprints: [s.fingerprint(path)])
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [.create(path: try plan(args))] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let path = try plan(args)
        try s.fs.createDirectory(path)
        return ToolResult(output: .object(["path": .string(s.scope.display(path))]), origins: [.system])
    }
}

/// Creates a new text file. Refuses to replace an existing file (that is file.overwrite).
public struct CreateTextTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.createText", "Create text file", effect: .create, mechanism: .journalCopy,
                             roles: ["path": .control, "text": .payload],
                             input: FileToolSupport.schema(["path": FileToolSupport.pathProperty, "text": FileToolSupport.textProperty],
                                                           required: ["path", "text"]))
    }

    func plan(_ args: [String: JSONValue]) throws -> (path: String, text: String) {
        let path = try s.scope.resolve(try s.string(args, "path"))
        guard !s.fs.exists(path) else { throw FileToolError.alreadyExists(s.scope.display(path)) }
        let parent = (path as NSString).deletingLastPathComponent
        guard s.fs.isDirectory(parent) else { throw FileToolError.notAFolder(s.scope.display(parent)) }
        guard case .string(let text)? = args["text"] else { throw FileToolError.missingArgument("text") }
        return (path, text)
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let p = try plan(args)
        return PreviewDiff(changes: [PreviewChange(.create, ObjectRef(kind: "file", id: p.path, path: s.scope.display(p.path)),
                                                   after: "\(p.text.utf8.count) bytes")],
                           fingerprints: [s.fingerprint(p.path)])
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [.create(path: try plan(args).path)] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let p = try plan(args)
        try s.fs.write(Data(p.text.utf8), to: p.path)
        return ToolResult(output: .object(["path": .string(s.scope.display(p.path))]), origins: [.system])
    }
}

/// Replaces an existing file's contents. The journal keeps a clone or copy of the old file.
public struct OverwriteTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.overwrite", "Overwrite file", effect: .modify, destructive: true, mechanism: .journalClone,
                             roles: ["target": .control, "text": .payload],
                             input: FileToolSupport.schema(["target": FileToolSupport.pathProperty, "text": FileToolSupport.textProperty],
                                                           required: ["target", "text"]))
    }

    func plan(_ args: [String: JSONValue]) throws -> (path: String, text: String) {
        let path = try s.existing(try s.string(args, "target"))
        guard !s.fs.isDirectory(path) else { throw FileToolError.invalidName(s.scope.display(path)) }
        guard case .string(let text)? = args["text"] else { throw FileToolError.missingArgument("text") }
        return (path, text)
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let p = try plan(args)
        let old = s.fs.fingerprint(p.path).size ?? 0
        return PreviewDiff(changes: [PreviewChange(.modify, s.ref(p.path), before: "\(old) bytes", after: "\(p.text.utf8.count) bytes")],
                           fingerprints: [s.fingerprint(p.path)])
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [.modify(path: try plan(args).path)] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let p = try plan(args)
        try s.fs.write(Data(p.text.utf8), to: p.path)
        return ToolResult(output: .object(["path": .string(s.scope.display(p.path))]), origins: [.system])
    }
}

/// Reads a text file. Its output is untrusted (local file, or web if downloaded), so reading
/// it fixes the plan and anything taken from it is tracked.
public struct ReadTextTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        var d = ToolDefinition(id: "file.readText", title: "Read text file", category: .files, effect: .read, destructive: false,
                       recovery: ToolRecovery(class: .restorable, mechanism: .none),
                       input: FileToolSupport.schema(["path": FileToolSupport.pathProperty], required: ["path"]),
                       argumentRoles: ["path": .control], supportsDryRun: false, editions: [.direct, .windows], permissions: [.fileRead])
        d.description = "Read a plain-text file (such as .txt, .md or .csv). For PDFs use pdf.readText."
        return d
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let path = try s.existingForReading(try s.string(args, "path"))
        let text = String(decoding: try s.fs.read(path), as: UTF8.self)
        return ToolResult(output: .object(["path": .string(s.scope.display(path)), "text": .string(text)]),
                          origins: [FileOrigin.origin(of: path)], sources: [s.ref(path)])
    }
}

/// The file tool set for a scope (M5 primitives plus the M6 Files Skill tools).
public enum FileTools {
    public static func all(scope: FileScope, trash: any TrashBackend = SystemTrash(),
                           fileSystem: any JournalFileSystem = LocalFileSystem(),
                           index: (any FolderSearchIndex)? = nil) -> [any ExecutableTool] {
        [ReadTextTool(scope: scope, fileSystem: fileSystem), RenameTool(scope: scope, fileSystem: fileSystem),
         MoveTool(scope: scope, fileSystem: fileSystem), TrashTool(scope: scope, trash: trash, fileSystem: fileSystem),
         CreateFolderTool(scope: scope, fileSystem: fileSystem), CreateTextTool(scope: scope, fileSystem: fileSystem),
         OverwriteTool(scope: scope, fileSystem: fileSystem), CopyTool(scope: scope, fileSystem: fileSystem),
         CompressTool(scope: scope, fileSystem: fileSystem), ListFolderTool(scope: scope, fileSystem: fileSystem),
         SearchFilesTool(scope: scope, fileSystem: fileSystem, index: index), FindDuplicatesTool(scope: scope, fileSystem: fileSystem)]
    }
}
