import Foundation
import OpCore
import OpJournal
import OpSafety

/// Walks a folder inside the scope without following links and without hidden items.
/// File names are content the user didn't write, so tools that return them mark their
/// output as local-file origin, like a file read.
struct FolderWalker {
    let scope: FileScope
    let limit: Int

    struct Item {
        let path: String
        let isDirectory: Bool
        let size: Int64
        let modified: Date?
    }

    /// Children of `folder`, sorted by name. `recursive` walks subfolders too.
    /// Returns the items and whether the limit cut the walk short.
    func items(in folder: String, recursive: Bool) -> (items: [Item], truncated: Bool) {
        var result: [Item] = []
        var queue = [folder]
        let fm = FileManager.default
        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard let names = try? fm.contentsOfDirectory(atPath: current) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") {
                let full = (current as NSString).appendingPathComponent(name)
                guard let attributes = try? fm.attributesOfItem(atPath: full),
                      let type = attributes[.type] as? FileAttributeType else { continue }
                // Links could point outside the scope: never follow or report them.
                guard type == .typeRegular || type == .typeDirectory else { continue }
                guard (try? scope.resolveForReading(full)) != nil else { continue }
                let isDirectory = type == .typeDirectory
                if result.count >= limit { return (result, true) }
                result.append(Item(path: full, isDirectory: isDirectory,
                                   size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                   modified: attributes[.modificationDate] as? Date))
                if recursive && isDirectory { queue.append(full) }
            }
        }
        return (result, false)
    }
}

extension FileToolSupport {
    /// A folder to read: in the task folder, or in an indexed folder (read-only tools only).
    func folder(_ args: [String: JSONValue], _ name: String, reading: Bool = false) throws -> String {
        let given: String
        if case .string(let s)? = args[name], !s.isEmpty { given = s } else { given = "." }
        let full = reading ? try existingForReading(given) : try existing(given)
        guard fs.isDirectory(full) else { throw FileToolError.notAFolder(scope.display(full)) }
        return full
    }

    static func readTool(_ id: String, _ title: String, roles: [String: ArgumentRole], input: JSONValue) -> ToolDefinition {
        ToolDefinition(id: id, title: title, category: .files, effect: .read, destructive: false,
                       recovery: ToolRecovery(class: .restorable, mechanism: .none), input: input,
                       argumentRoles: roles, supportsDryRun: false, editions: [.direct, .windows], permissions: [.fileRead])
    }

    static func date(_ d: Date?) -> JSONValue {
        guard let d else { return .null }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return .string(f.string(from: d))
    }
}

/// Lists one folder: names, kinds, sizes and dates. Changes nothing.
public struct ListFolderTool: ExecutableTool {
    let s: FileToolSupport
    public static let limit = 500
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.readTool("file.list", "List folder", roles: ["root": .control],
                                 input: FileToolSupport.schema(["root": FileToolSupport.pathProperty], required: ["root"]))
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let root = try s.folder(args, "root", reading: true)
        let walk = FolderWalker(scope: s.scope, limit: Self.limit).items(in: root, recursive: false)
        let entries: [JSONValue] = walk.items.map {
            .object(["path": .string(s.scope.display($0.path)), "kind": .string($0.isDirectory ? "folder" : "file"),
                     "size": $0.isDirectory ? .null : .number(Double($0.size)), "modified": FileToolSupport.date($0.modified)])
        }
        return ToolResult(output: .object(["root": .string(s.scope.display(root)), "entries": .array(entries),
                                           "truncated": .bool(walk.truncated)]),
                          origins: [FileOrigin.origin(of: root) == .web ? .web : .localFile], sources: [s.ref(root)])
    }
}

/// A full-text index of folders (folder knowledge, `OpKnowledge`). `file.search` uses it for a
/// folder it covers: PDFs are searched too and the folder isn't walked again.
public protocol FolderSearchIndex: Sendable {
    /// Matches under `folder` by name or content, best first; nil when the index doesn't cover
    /// `folder`, so the caller walks it as before.
    func matches(for query: String, under folder: String, limit: Int) -> [FolderSearchMatch]?
}

public struct FolderSearchMatch: Sendable, Hashable {
    /// Relative to the folder searched, with "/" separators.
    public var path: String
    public var onName: Bool
    public var snippet: String
    public init(path: String, onName: Bool, snippet: String) {
        self.path = path
        self.onName = onName
        self.snippet = snippet
    }
}

/// Finds files by name, and by content in plain-text files. Changes nothing.
public struct SearchFilesTool: ExecutableTool {
    let s: FileToolSupport
    let index: (any FolderSearchIndex)?
    public static let resultLimit = 200
    public static let scanLimit = 20_000
    public static let contentSizeLimit: Int64 = 2 * 1024 * 1024
    static let textExtensions: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "xml", "html", "htm", "log",
                                              "yaml", "yml", "ini", "rtf", "swift", "py", "js", "ts", "css", "sh"]
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem(), index: (any FolderSearchIndex)? = nil) {
        s = .init(scope: scope, fs: fileSystem)
        self.index = index
    }

    public var definition: ToolDefinition {
        FileToolSupport.readTool("file.search", "Search files", roles: ["query": .payload, "root": .control],
                                 input: FileToolSupport.schema(["query": FileToolSupport.textProperty, "root": FileToolSupport.pathProperty],
                                                               required: ["query"]))
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    /// `*` and `?` make the query a name pattern; otherwise it matches anywhere in the name.
    static func nameMatches(_ name: String, _ query: String) -> Bool {
        let n = name.lowercased(), q = query.lowercased()
        guard q.contains("*") || q.contains("?") else { return n.contains(q) }
        return glob(Array(n), Array(q))
    }

    static func glob(_ s: [Character], _ p: [Character]) -> Bool {
        var si = 0, pi = 0, star = -1, mark = 0
        while si < s.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == s[si]) { si += 1; pi += 1 }
            else if pi < p.count && p[pi] == "*" { star = pi; mark = si; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; si = mark }
            else { return false }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    static func snippet(_ text: String, around range: Range<String.Index>) -> String {
        let start = text.index(range.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
        return text[start..<end].split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let query = try s.string(args, "query").trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { throw FileToolError.missingArgument("query") }
        let root = try s.folder(args, "root", reading: true)
        if let indexed = index?.matches(for: query, under: root, limit: Self.resultLimit) {
            return indexedResult(query: query, root: root, matches: indexed)
        }
        let walk = FolderWalker(scope: s.scope, limit: Self.scanLimit).items(in: root, recursive: true)
        let searchContent = query.count >= 3 && !query.contains("*") && !query.contains("?")
        var matches: [JSONValue] = []
        var sources: [ObjectRef] = []
        var origins: Set<Origin> = [FileOrigin.origin(of: root)]
        for item in walk.items {
            if matches.count >= Self.resultLimit { break }
            let name = (item.path as NSString).lastPathComponent
            if Self.nameMatches(name, query) {
                matches.append(.object(["path": .string(s.scope.display(item.path)), "kind": .string(item.isDirectory ? "folder" : "file"),
                                        "matchedOn": .string("name")]))
                continue
            }
            guard searchContent, !item.isDirectory, item.size <= Self.contentSizeLimit,
                  Self.textExtensions.contains((name as NSString).pathExtension.lowercased()),
                  let data = try? s.fs.read(item.path) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            guard let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            matches.append(.object(["path": .string(s.scope.display(item.path)), "kind": .string("file"),
                                    "matchedOn": .string("content"), "snippet": .string(Self.snippet(text, around: range))]))
            sources.append(s.ref(item.path))
            origins.insert(FileOrigin.origin(of: item.path))
        }
        let truncated = walk.truncated || matches.count >= Self.resultLimit
        return ToolResult(output: .object(["query": .string(query), "matches": .array(matches), "truncated": .bool(truncated)]),
                          origins: origins.sorted { $0.rawValue < $1.rawValue }, sources: [s.ref(root)] + sources)
    }

    /// The same output shape from the index. Paths it returns must still be inside the task
    /// folder: anything else (an index out of step with the folder) is dropped.
    func indexedResult(query: String, root: String, matches: [FolderSearchMatch]) -> ToolResult {
        var out: [JSONValue] = []
        var sources: [ObjectRef] = []
        var origins: Set<Origin> = [FileOrigin.origin(of: root)]
        for m in matches {
            guard !m.path.hasPrefix("/"), let full = try? s.scope.resolveForReading((root as NSString).appendingPathComponent(m.path)),
                  s.fs.exists(full) else { continue }
            var entry: [String: JSONValue] = ["path": .string(s.scope.display(full)), "kind": .string("file"),
                                              "matchedOn": .string(m.onName ? "name" : "content")]
            if !m.onName {
                entry["snippet"] = .string(m.snippet)
                sources.append(s.ref(full))
                origins.insert(FileOrigin.origin(of: full))
            }
            out.append(.object(entry))
        }
        return ToolResult(output: .object(["query": .string(query), "matches": .array(out),
                                           "truncated": .bool(matches.count >= Self.resultLimit)]),
                          origins: origins.sorted { $0.rawValue < $1.rawValue }, sources: [s.ref(root)] + sources)
    }
}

/// Groups files with identical content: same size first, then the same SHA-256.
/// Reports only; deleting is a separate step the user confirms.
public struct FindDuplicatesTool: ExecutableTool {
    let s: FileToolSupport
    public static let scanLimit = 20_000
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.readTool("file.findDuplicates", "Find duplicate files", roles: ["root": .control],
                                 input: FileToolSupport.schema(["root": FileToolSupport.pathProperty], required: ["root"]))
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let root = try s.folder(args, "root")
        let walk = FolderWalker(scope: s.scope, limit: Self.scanLimit).items(in: root, recursive: true)
        let bySize = Dictionary(grouping: walk.items.filter { !$0.isDirectory && $0.size > 0 }, by: \.size)
        var groups: [(size: Int64, files: [String])] = []
        for (size, items) in bySize where items.count > 1 {
            var byHash: [String: [String]] = [:]
            for item in items {
                guard let hash = try? s.fs.checksum(item.path) else { continue }
                byHash[hash, default: []].append(item.path)
            }
            for files in byHash.values where files.count > 1 { groups.append((size, files.sorted())) }
        }
        groups.sort { $0.size != $1.size ? $0.size > $1.size : $0.files[0] < $1.files[0] }
        let wasted = groups.reduce(Int64(0)) { $0 + $1.size * Int64($1.files.count - 1) }
        let output: JSONValue = .object([
            "groups": .array(groups.map { g in
                .object(["size": .number(Double(g.size)), "files": .array(g.files.map { .string(s.scope.display($0)) })])
            }),
            "duplicateBytes": .number(Double(wasted)),
            "truncated": .bool(walk.truncated),
        ])
        return ToolResult(output: output, origins: [.localFile], sources: [s.ref(root)])
    }
}
