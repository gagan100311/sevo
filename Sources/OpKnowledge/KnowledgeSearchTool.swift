import Foundation
import OpCore
import OpJournal
import OpSafety
import OpTools

/// `knowledge.search`: searches the names and text of the folders the user indexed. A Level 0
/// read. What it returns comes from files the user didn't write, so its output has origin
/// `localFile`: the plan is fixed once it runs, and a control argument taken from it asks first.
public struct KnowledgeSearchTool: ExecutableTool {
    let index: KnowledgeIndex
    /// The top content hits carry the text of their page or line range (up to this many
    /// characters), so the model can often answer without reading the file.
    public static let excerptHits = 3
    public static let excerptLength = 1_000

    /// More folders whose folder names are searched (the task folder, Documents, Downloads,
    /// Desktop); their files are not indexed and their text is not searched.
    let folderNameRoots: [String]

    public init(index: KnowledgeIndex, folderNameRoots: [String] = []) {
        self.index = index
        self.folderNameRoots = folderNameRoots.map { KnowledgePaths.normalize($0) }
    }

    public var definition: ToolDefinition {
        var d = ToolDefinition(
            id: "knowledge.search", title: "Search indexed folders", category: .knowledge, effect: .read, destructive: false,
            recovery: ToolRecovery(class: .restorable, mechanism: .none),
            input: .object([
                "type": .string("object"),
                "required": .array([.string("query")]),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("A few words to look for, in the user's own words")]),
                    "folder": .object(["type": .string("string"), "description": .string("Optional: one indexed folder to search, as listed")]),
                ]),
                "additionalProperties": .bool(false),
            ]),
            argumentRoles: ["query": .payload, "folder": .control], supportsDryRun: false,
            editions: [.direct, .windows], permissions: [.fileRead])
        d.description = "Search the names and text of the folders listed under \"Indexed folders\". "
            + "Returns numbered results with file path, page or lines, and an excerpt; name the file and page you used"
        return d
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        guard case .string(let raw)? = args["query"], !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw FileToolError.missingArgument("query")
        }
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(try index.folders()).isEmpty else { throw KnowledgeError.nothingIndexed }
        let hits: [KnowledgeHit]
        if case .string(let folder)? = args["folder"], !folder.isEmpty {
            guard let found = try index.search(query, within: folder) else { throw KnowledgeError.notIndexed(folder) }
            hits = found
        } else {
            hits = try index.search(query)
        }
        var results: [JSONValue] = []
        var sources: [ObjectRef] = []
        var excerpts = 0
        // Folders are not in the index (only files are): "where is the dummy folder?" looks at
        // the folder names under the indexed folders, so an empty folder is found too.
        let roots: [String]
        if case .string(let folder)? = args["folder"], !folder.isEmpty { roots = [KnowledgePaths.normalize(folder)] }
        else {
            let indexed = try index.folders().filter { $0.state == .active }.map(\.path)
            roots = indexed + folderNameRoots.filter { r in !indexed.contains { r == $0 || KnowledgePaths.isInside(r, $0) } }
        }
        for path in FolderNames.find(query, under: roots) {
            results.append(.object(["n": .number(Double(results.count + 1)), "path": .string(path), "match": .string("folder")]))
            sources.append(ObjectRef(kind: "folder", id: path, path: path, label: (path as NSString).lastPathComponent))
        }
        let offset = results.count
        for (n, hit) in hits.enumerated() {
            var entry: [String: JSONValue] = ["n": .number(Double(offset + n + 1)), "path": .string(hit.path), "match": .string(hit.match.rawValue)]
            if let page = hit.page { entry["page"] = .number(Double(page)) }
            if let a = hit.lineStart, let b = hit.lineEnd { entry["lines"] = .string(a == b ? "\(a)" : "\(a)-\(b)") }
            if hit.match == .content {
                if excerpts < Self.excerptHits, let text = try index.chunkText(path: hit.path, page: hit.page, lineStart: hit.lineStart) {
                    entry["excerpt"] = .string(Self.excerpt(text))
                    excerpts += 1
                } else {
                    entry["excerpt"] = .string(hit.snippet)
                }
            }
            results.append(.object(entry))
            if !sources.contains(where: { $0.id == hit.path }) {
                sources.append(ObjectRef(kind: "file", id: hit.path, path: hit.path, label: (hit.path as NSString).lastPathComponent))
            }
        }
        return ToolResult(output: .object(["query": .string(query), "results": .array(results)]),
                          origins: [.localFile], sources: sources)
    }

    static func excerpt(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count <= excerptLength ? flat : String(flat.prefix(excerptLength)) + "…"
    }
}

/// Folder names under the indexed folders that contain a word of the query.
enum FolderNames {
    static let ignored: Set<String> = ["where", "is", "are", "the", "my", "a", "an", "folder", "folders", "directory",
                                       "find", "located", "location", "which", "what", "in", "of", "show", "me", "named", "called"]
    static let maxFolders = 5_000
    static let maxHits = 5

    static func find(_ query: String, under roots: [String]) -> [String] {
        let words = KnowledgeQuery.words(query).filter { $0.count >= 3 && !ignored.contains($0) }
        guard !words.isEmpty else { return [] }
        let fm = FileManager.default
        var queue = roots
        var visited = 0
        // A root can itself be the folder asked for ("where is Dummy?" with Dummy the task folder).
        var hits: [String] = roots.filter { r in
            let name = (r as NSString).lastPathComponent.lowercased()
            return words.contains { name.contains($0) }
        }
        while !queue.isEmpty, visited < maxFolders, hits.count < maxHits {
            let current = queue.removeFirst()
            visited += 1
            guard let names = try? fm.contentsOfDirectory(atPath: current) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") {
                let full = current.hasSuffix("/") ? current + name : current + "/" + name
                guard let type = (try? fm.attributesOfItem(atPath: full))?[.type] as? FileAttributeType,
                      type == .typeDirectory else { continue }
                let lower = name.lowercased()
                if words.contains(where: { lower.contains($0) }), hits.count < maxHits { hits.append(full) }
                queue.append(full)
            }
        }
        return hits
    }
}

/// `file.search` uses the index for folders it covers.
extension KnowledgeIndex: FolderSearchIndex {
    public func matches(for query: String, under folder: String, limit: Int) -> [FolderSearchMatch]? {
        let base = KnowledgePaths.normalize(folder)
        guard let hits = try? search(query, within: base, limit: limit) else { return nil }
        var seen: Set<String> = []
        return hits.compactMap { hit in
            guard seen.insert(hit.path).inserted else { return nil }
            let relative = hit.path == base ? "" : String(hit.path.dropFirst(base.hasSuffix("/") ? base.count : base.count + 1))
            guard !relative.isEmpty else { return nil }
            return FolderSearchMatch(path: relative, onName: hit.match == .name, snippet: hit.snippet)
        }
    }
}

/// The planner's view of folder knowledge: one line per indexed folder, and how to use them.
/// Shown only when at least one folder is indexed, so prompts without the feature are unchanged.
public enum KnowledgePrompt {
    public static func lines(_ folders: [KnowledgeFolder]) -> String? {
        let active = folders.filter { $0.fileCount > 0 }
        guard !active.isEmpty else { return nil }
        var out = "Indexed folders (find things in them with knowledge.search, then read a file with file.readText "
            + "or pdf.readText using the path it returns; name the file and page you used):\n"
        for f in active {
            out += "- \(f.path) (\(grouped(f.fileCount)) files)\n"
        }
        return out
    }

    /// 8412 -> "8,412", the same on every platform and locale.
    static func grouped(_ n: Int) -> String {
        let digits = Array(String(n))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return out
    }
}
