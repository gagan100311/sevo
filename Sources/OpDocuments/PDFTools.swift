import Foundation
import OpCore
import OpJournal
import OpSafety
import OpTools

/// Shared checks for the PDF tools: paths stay inside the task's folder, inputs are PDFs.
struct PDFSupport {
    let scope: FileScope
    let fs: any JournalFileSystem

    func string(_ args: [String: JSONValue], _ name: String) throws -> String {
        guard case .string(let s)? = args[name], !s.isEmpty else { throw FileToolError.missingArgument(name) }
        return s
    }

    func optionalString(_ args: [String: JSONValue], _ name: String) -> String? {
        if case .string(let s)? = args[name], !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        return nil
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

    /// An existing PDF inside the scope, with its page count. `forReading` also accepts the
    /// scope's read roots (indexed folders); only `pdf.readText` passes it.
    func pdf(_ given: String, forReading: Bool = false) throws -> (path: String, pages: Int) {
        let full = forReading ? try scope.resolveForReading(given) : try scope.resolve(given)
        guard fs.exists(full) else { throw FileToolError.notFound(given) }
        guard !fs.isDirectory(full), (full as NSString).pathExtension.lowercased() == "pdf" else {
            throw PDFToolError.notPDF(scope.display(full))
        }
        do {
            return (full, try QPDF.pageCount(full))
        } catch let error as PDFToolError {
            throw Self.displayed(error, scope)
        }
    }

    /// A new file inside the scope that doesn't exist yet, in a folder that does.
    func newFile(_ full: String) throws -> String {
        guard !fs.exists(full) else { throw FileToolError.alreadyExists(scope.display(full)) }
        let parent = (full as NSString).deletingLastPathComponent
        guard fs.isDirectory(parent) else { throw FileToolError.notAFolder(scope.display(parent)) }
        return full
    }

    func withPDFExtension(_ path: String) -> String {
        (path as NSString).pathExtension.lowercased() == "pdf" ? path : path + ".pdf"
    }

    /// `name.pdf`, else `name 2.pdf`, `name 3.pdf` ... in `folder`.
    func unusedName(_ base: String, in folder: String) -> String {
        var candidate = (folder as NSString).appendingPathComponent(base + ".pdf")
        var n = 2
        while fs.exists(candidate) {
            candidate = (folder as NSString).appendingPathComponent("\(base) \(n).pdf")
            n += 1
        }
        return candidate
    }

    func ref(_ full: String) -> ObjectRef {
        ObjectRef(kind: "file", id: full, path: scope.display(full), label: (full as NSString).lastPathComponent)
    }

    func fingerprint(_ full: String) -> FileFingerprint {
        let f = fs.fingerprint(full)
        return FileFingerprint(path: full, exists: f.exists, size: f.size, modified: f.modified, inode: f.inode,
                               contentHash: FileFingerprint.contentHash(of: full, size: f.size, fs: fs))
    }

    /// A hidden temporary name next to `final`, so a failed write never leaves a half file.
    func partial(for final: String) -> String {
        let folder = (final as NSString).deletingLastPathComponent
        return (folder as NSString).appendingPathComponent(".op-partial-\(UUID().uuidString.prefix(8))-" + (final as NSString).lastPathComponent)
    }

    static func displayed(_ error: PDFToolError, _ scope: FileScope) -> PDFToolError {
        switch error {
        case .notPDF(let p): return .notPDF(scope.display(p))
        case .passwordProtected(let p): return .passwordProtected(scope.display(p))
        case .unreadable(let p, let why): return .unreadable(scope.display(p), why)
        default: return error
        }
    }

    static func tool(_ id: String, _ title: String, effect: ToolEffect, roles: [String: ArgumentRole],
                     properties: [String: JSONValue], required: [String]) -> ToolDefinition {
        ToolDefinition(id: id, title: title, category: .documents, effect: effect, destructive: false,
                       recovery: ToolRecovery(class: .restorable, mechanism: .journalCopy),
                       input: .object(["type": .string("object"), "required": .array(required.map(JSONValue.string)),
                                       "properties": .object(properties), "additionalProperties": .bool(false)]),
                       argumentRoles: roles, supportsDryRun: true, editions: [.direct, .windows],
                       permissions: [.fileRead, .fileWrite])
    }

    static let path: JSONValue = .object(["type": .string("string"), "description": .string("Path inside the task's folder")])
    static let paths: JSONValue = .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                           "minItems": .number(2), "description": .string("PDF paths in order")])
    static let pages: JSONValue = .object(["type": .string("string"), "description": .string("Page ranges such as \"1-3,5\" or \"2-z\"")])
}

/// Combines PDFs, in the order given, into a new PDF. The originals are kept.
/// Undo: remove the new file if unchanged.
public struct MergePDFTool: ExecutableTool {
    let s: PDFSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        PDFSupport.tool("pdf.merge", "Merge PDFs", effect: .create, roles: ["sources": .control, "output": .control],
                        properties: ["sources": PDFSupport.paths, "output": PDFSupport.path], required: ["sources"])
    }

    struct Plan { let sources: [(path: String, pages: Int)]; let output: String }

    func plan(_ args: [String: JSONValue]) throws -> Plan {
        let sources = try s.strings(args, "sources").map { try s.pdf($0) }
        guard sources.count >= 2 else { throw PDFToolError.needsTwoFiles }
        let output: String
        if let given = s.optionalString(args, "output") {
            output = try s.newFile(s.withPDFExtension(try s.scope.resolve(given)))
        } else {
            output = s.unusedName("Merged", in: (sources[0].path as NSString).deletingLastPathComponent)
        }
        guard !sources.contains(where: { $0.path == output }) else { throw FileToolError.alreadyExists(s.scope.display(output)) }
        return Plan(sources: sources, output: output)
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let p = try plan(args)
        let pages = p.sources.reduce(0) { $0 + $1.pages }
        return PreviewDiff(changes: [PreviewChange(.create, s.ref(p.output),
                                                   before: p.sources.map { s.scope.display($0.path) }.joined(separator: " + "),
                                                   after: "\(pages) pages from \(p.sources.count) PDFs")],
                           fingerprints: [s.fingerprint(p.output)] + p.sources.map { s.fingerprint($0.path) })
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [.create(path: try plan(args).output)] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let p = try plan(args)
        let partial = s.partial(for: p.output)
        defer { try? s.fs.remove(partial) }
        try QPDF.run(["--empty", "--pages"] + p.sources.map(\.path) + ["--", partial])
        try s.fs.move(partial, to: p.output)
        let pages = try QPDF.pageCount(p.output)
        return ToolResult(output: .object(["path": .string(s.scope.display(p.output)), "pages": .number(Double(pages))]),
                          origins: [.system])
    }
}

/// Writes pages of a PDF to new files: one file per page, or one file with the pages asked
/// for. The source is kept. Undo: remove the new files if unchanged.
public struct SplitPDFTool: ExecutableTool {
    let s: PDFSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        PDFSupport.tool("pdf.split", "Split PDF", effect: .create,
                        roles: ["source": .control, "pages": .control, "outputDirectory": .control],
                        properties: ["source": PDFSupport.path, "pages": PDFSupport.pages, "outputDirectory": PDFSupport.path],
                        required: ["source"])
    }

    struct Plan {
        let source: String
        let pageCount: Int
        let range: PageRange?
        /// Output files in page order; for a range, one file.
        let outputs: [String]
    }

    func plan(_ args: [String: JSONValue]) throws -> Plan {
        let (source, count) = try s.pdf(try s.string(args, "source"))
        let folder: String
        if let given = s.optionalString(args, "outputDirectory") {
            folder = try s.scope.resolve(given)
            guard s.fs.isDirectory(folder) else { throw FileToolError.notAFolder(s.scope.display(folder)) }
        } else {
            folder = (source as NSString).deletingLastPathComponent
        }
        let base = ((source as NSString).lastPathComponent as NSString).deletingPathExtension
        if let spec = s.optionalString(args, "pages") {
            let range = try PageRange(spec, pageCount: count)
            let name = "\(base) pages \(range.spec.replacingOccurrences(of: ",", with: " "))"
            return Plan(source: source, pageCount: count, range: range, outputs: [try s.newFile(s.unusedName(name, in: folder))])
        }
        // qpdf numbers split files with as many digits as the page count has: name-01.pdf ...
        let digits = String(count).count
        let outputs = (1...max(count, 1)).map { n -> String in
            let number = String(repeating: "0", count: max(0, digits - String(n).count)) + String(n)
            return (folder as NSString).appendingPathComponent("\(base)-\(number).pdf")
        }
        for o in outputs { _ = try s.newFile(o) }
        return Plan(source: source, pageCount: count, range: nil, outputs: count == 0 ? [] : outputs)
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let p = try plan(args)
        let changes: [PreviewChange]
        if let range = p.range {
            changes = [PreviewChange(.create, s.ref(p.outputs[0]), before: s.scope.display(p.source),
                                     after: "\(range.pages.count) of \(p.pageCount) pages (\(range.spec))")]
        } else {
            changes = p.outputs.enumerated().map { i, o in
                PreviewChange(.create, s.ref(o), before: s.scope.display(p.source), after: "page \(i + 1) of \(p.pageCount)")
            }
        }
        return PreviewDiff(changes: changes, fingerprints: [s.fingerprint(p.source)] + p.outputs.map(s.fingerprint))
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { try plan(args).outputs.map { .create(path: $0) } }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let p = try plan(args)
        if let range = p.range {
            let partial = s.partial(for: p.outputs[0])
            defer { try? s.fs.remove(partial) }
            try QPDF.run(["--empty", "--pages", p.source, range.spec, "--", partial])
            try s.fs.move(partial, to: p.outputs[0])
        } else {
            // Split into a private folder first, then move each page into place.
            let staging = s.partial(for: p.source)
            try s.fs.createDirectory(staging)
            defer { try? s.fs.remove(staging) }
            let pattern = (staging as NSString).appendingPathComponent("page-%d.pdf")
            try QPDF.run([p.source, "--split-pages", pattern])
            let digits = String(p.pageCount).count
            for (i, output) in p.outputs.enumerated() {
                let n = String(i + 1)
                let produced = (staging as NSString).appendingPathComponent("page-" + String(repeating: "0", count: digits - n.count) + n + ".pdf")
                try s.fs.move(produced, to: output)
            }
        }
        return ToolResult(output: .object(["files": .array(p.outputs.map { .string(s.scope.display($0)) })]), origins: [.system])
    }
}

/// Turns pages of a PDF clockwise, in place. The journal keeps the previous file.
public struct RotatePDFTool: ExecutableTool {
    let s: PDFSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        PDFSupport.tool("pdf.rotate", "Rotate PDF pages", effect: .modify,
                        roles: ["source": .control, "degrees": .payload, "pages": .control],
                        properties: ["source": PDFSupport.path,
                                     "degrees": .object(["type": .string("integer"), "enum": .array([.number(90), .number(180), .number(270)]),
                                                         "description": .string("Clockwise rotation")]),
                                     "pages": PDFSupport.pages],
                        required: ["source", "degrees"])
    }

    struct Plan { let source: String; let pageCount: Int; let degrees: Int; let range: PageRange? }

    func plan(_ args: [String: JSONValue]) throws -> Plan {
        let (source, count) = try s.pdf(try s.string(args, "source"))
        guard case .number(let raw)? = args["degrees"], raw == raw.rounded() else { throw FileToolError.missingArgument("degrees") }
        let given = Int(raw)
        let degrees = ((given % 360) + 360) % 360
        guard [90, 180, 270].contains(degrees) else { throw PDFToolError.invalidDegrees(given) }
        let range = try s.optionalString(args, "pages").map { try PageRange($0, pageCount: count) }
        return Plan(source: source, pageCount: count, degrees: degrees, range: range)
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let p = try plan(args)
        let which = p.range.map { "pages \($0.spec)" } ?? "all \(p.pageCount) pages"
        return PreviewDiff(changes: [PreviewChange(.modify, s.ref(p.source), after: "\(which) turned \(p.degrees)° clockwise")],
                           fingerprints: [s.fingerprint(p.source)])
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [.modify(path: try plan(args).source)] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let p = try plan(args)
        let partial = s.partial(for: p.source)
        defer { try? s.fs.remove(partial) }
        try QPDF.run([p.source, "--rotate=+\(p.degrees):\(p.range?.spec ?? "1-z")", partial])
        try s.fs.write(try s.fs.read(partial), to: p.source)
        return ToolResult(output: .object(["path": .string(s.scope.display(p.source)), "degrees": .number(Double(p.degrees))]),
                          origins: [.system])
    }
}

/// The PDF tool set for a scope.
public enum PDFTools {
    public static func all(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) -> [any ExecutableTool] {
        [MergePDFTool(scope: scope, fileSystem: fileSystem), SplitPDFTool(scope: scope, fileSystem: fileSystem),
         RotatePDFTool(scope: scope, fileSystem: fileSystem), ReadPDFTextTool(scope: scope, fileSystem: fileSystem)]
    }
}

/// Reads the text of a PDF with PDFium. The output is untrusted (local file, or web if the
/// file was downloaded), like `file.readText`, so reading it fixes the plan and anything taken
/// from it is tracked. Scanned pages without a text layer come back empty (`noText`).
public struct ReadPDFTextTool: ExecutableTool {
    let s: PDFSupport
    let engine: @Sendable () throws -> PDFium
    public static let characterLimit = 200_000

    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem(),
                engine: @escaping @Sendable () throws -> PDFium = { try PDFium.shared() }) {
        s = .init(scope: scope, fs: fileSystem)
        self.engine = engine
    }

    public var definition: ToolDefinition {
        ToolDefinition(id: "pdf.readText", title: "Read PDF text", category: .documents, effect: .read, destructive: false,
                       recovery: ToolRecovery(class: .restorable, mechanism: .none),
                       input: .object(["type": .string("object"), "required": .array([.string("path")]),
                                       "properties": .object(["path": PDFSupport.path, "pages": PDFSupport.pages]),
                                       "additionalProperties": .bool(false)]),
                       argumentRoles: ["path": .control, "pages": .control], supportsDryRun: false,
                       editions: [.direct, .windows], permissions: [.fileRead])
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let (path, count) = try s.pdf(try s.string(args, "path"), forReading: true)
        let range = try s.optionalString(args, "pages").map { try PageRange($0, pageCount: count) }
        let read: (pageCount: Int, pages: [(number: Int, text: String)], truncated: Bool)
        do {
            read = try engine().text(of: path, pages: range?.pages, limit: Self.characterLimit)
        } catch let error as PDFToolError {
            throw PDFSupport.displayed(error, s.scope)
        }
        let joined = read.pages.map(\.text).joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return ToolResult(output: .object([
            "path": .string(s.scope.display(path)),
            "pageCount": .number(Double(read.pageCount)),
            "pages": .array(read.pages.map { .object(["page": .number(Double($0.number)), "text": .string($0.text)]) }),
            "text": .string(joined),
            "noText": .bool(joined.isEmpty),
            "truncated": .bool(read.truncated),
        ]), origins: [FileOrigin.origin(of: path)], sources: [s.ref(path)])
    }
}
