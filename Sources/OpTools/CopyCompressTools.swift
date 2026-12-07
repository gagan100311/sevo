import Foundation
import OpCore
import OpJournal
import OpSafety
#if canImport(Compression)
import Compression
#endif

/// Copies files or folders into a folder, or one file to a new name. The originals are kept.
/// Undo: remove the copies if unchanged.
public struct CopyTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.copy", "Copy", effect: .create, mechanism: .journalCopy,
                             roles: ["targets": .control, "destination": .control],
                             input: FileToolSupport.schema(["targets": FileToolSupport.pathsProperty, "destination": FileToolSupport.pathProperty],
                                                           required: ["targets", "destination"]))
    }

    func plan(_ args: [String: JSONValue]) throws -> [(from: String, to: String)] {
        let sources = Array(Set(try s.strings(args, "targets").map { try s.existing($0) })).sorted()
        let destination = try s.scope.resolve(try s.string(args, "destination"))
        var copies: [(String, String)] = []
        if s.fs.isDirectory(destination) {
            for from in sources {
                copies.append((from, (destination as NSString).appendingPathComponent((from as NSString).lastPathComponent)))
            }
        } else if sources.count == 1, !s.fs.exists(destination) {
            // One file to a new name: the parent folder must already exist.
            let parent = (destination as NSString).deletingLastPathComponent
            guard s.fs.isDirectory(parent) else { throw FileToolError.notAFolder(s.scope.display(parent)) }
            copies.append((sources[0], destination))
        } else {
            throw FileToolError.notAFolder(s.scope.display(destination))
        }
        for (from, to) in copies {
            guard from != to, !s.fs.exists(to) else { throw FileToolError.alreadyExists(s.scope.display(to)) }
            // A folder copied into itself would never finish.
            guard !(to + "/").hasPrefix(from + "/") else { throw FileToolError.invalidName(s.scope.display(to)) }
        }
        guard Set(copies.map(\.1)).count == copies.count else { throw FileToolError.alreadyExists(s.scope.display(copies[0].1)) }
        return copies
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let copies = try plan(args)
        return PreviewDiff(changes: copies.map {
            PreviewChange(.create, ObjectRef(kind: s.fs.isDirectory($0.from) ? "folder" : "file", id: $0.to, path: s.scope.display($0.to)),
                          before: s.scope.display($0.from), after: s.scope.display($0.to))
        }, fingerprints: copies.flatMap { [s.fingerprint($0.from), s.fingerprint($0.to)] })
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { try plan(args).map { .create(path: $0.to) } }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let copies = try plan(args)
        for c in copies { try s.fs.copy(c.from, to: c.to) }
        return ToolResult(output: .object(["copied": .array(copies.map { .string(s.scope.display($0.to)) })]), origins: [.system])
    }
}

/// Makes a zip archive of files or folders. The originals are kept. Undo: remove the archive.
public struct CompressTool: ExecutableTool {
    let s: FileToolSupport
    public init(scope: FileScope, fileSystem: any JournalFileSystem = LocalFileSystem()) { s = .init(scope: scope, fs: fileSystem) }

    public var definition: ToolDefinition {
        FileToolSupport.tool("file.compress", "Compress to zip", effect: .create, mechanism: .journalCopy,
                             roles: ["sources": .control, "output": .control],
                             input: FileToolSupport.schema(["sources": FileToolSupport.pathsProperty, "output": FileToolSupport.pathProperty],
                                                           required: ["sources"]))
    }

    struct Plan {
        let sources: [String]
        let output: String
        let entries: [ZipWriter.Entry]
    }

    func plan(_ args: [String: JSONValue]) throws -> Plan {
        let sources = Array(Set(try s.strings(args, "sources").map { try s.existing($0) })).sorted()
        guard !sources.contains(s.scope.root) || sources.count == 1 else { throw FileToolError.invalidName(".") }
        var output: String
        if case .string(let given)? = args["output"], !given.isEmpty {
            output = try s.scope.resolve(given)
            if s.fs.isDirectory(output) {
                output = (output as NSString).appendingPathComponent(Self.defaultName(sources))
            }
        } else {
            let folder = sources[0] == s.scope.root ? s.scope.root : (sources[0] as NSString).deletingLastPathComponent
            output = (folder as NSString).appendingPathComponent(Self.defaultName(sources))
        }
        if (output as NSString).pathExtension.lowercased() != "zip" { output += ".zip" }
        guard !s.fs.exists(output) else { throw FileToolError.alreadyExists(s.scope.display(output)) }
        let parent = (output as NSString).deletingLastPathComponent
        guard s.fs.isDirectory(parent) else { throw FileToolError.notAFolder(s.scope.display(parent)) }

        var entries: [ZipWriter.Entry] = []
        var names: Set<String> = []
        for source in sources {
            let base = (source as NSString).lastPathComponent
            let top = source == s.scope.root ? "" : base
            if !s.fs.isDirectory(source) {
                entries.append(.init(name: base, path: source, isDirectory: false))
            } else {
                if !top.isEmpty { entries.append(.init(name: top + "/", path: source, isDirectory: true)) }
                let walk = FolderWalker(scope: s.scope, limit: ZipWriter.maxEntries).items(in: source, recursive: true)
                guard !walk.truncated else { throw ZipWriter.Failure.tooManyEntries }
                for item in walk.items {
                    let relative = String(item.path.dropFirst(source.count + 1))
                    let name = top.isEmpty ? relative : top + "/" + relative
                    entries.append(.init(name: item.isDirectory ? name + "/" : name, path: item.path, isDirectory: item.isDirectory))
                }
            }
        }
        for e in entries {
            guard names.insert(e.name).inserted else { throw FileToolError.alreadyExists(e.name) }
        }
        return Plan(sources: sources, output: output, entries: entries)
    }

    static func defaultName(_ sources: [String]) -> String {
        guard sources.count == 1 else { return "Archive.zip" }
        let name = ((sources[0] as NSString).lastPathComponent as NSString).deletingPathExtension
        return (name.isEmpty ? "Archive" : name) + ".zip"
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let p = try plan(args)
        let files = p.entries.filter { !$0.isDirectory }
        let bytes = files.reduce(Int64(0)) { $0 + (s.fs.fingerprint($1.path).size ?? 0) }
        return PreviewDiff(changes: [PreviewChange(.create, ObjectRef(kind: "file", id: p.output, path: s.scope.display(p.output)),
                                                   after: "\(files.count) \(files.count == 1 ? "file" : "files"), \(bytes) bytes before compression")],
                           fingerprints: [s.fingerprint(p.output)] + p.sources.map(s.fingerprint))
    }

    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [.create(path: try plan(args).output)] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        let p = try plan(args)
        let partial = p.output + ".partial-" + UUID().uuidString.prefix(8)
        do {
            let summary = try ZipWriter.write(p.entries, to: partial, read: { try s.fs.read($0) })
            try s.fs.move(partial, to: p.output)
            return ToolResult(output: .object(["path": .string(s.scope.display(p.output)), "files": .number(Double(summary.files)),
                                               "bytes": .number(Double(summary.compressedBytes))]), origins: [.system])
        } catch {
            try? s.fs.remove(partial)
            throw error
        }
    }
}

/// A small zip writer: deflate where the platform has it (Apple's Compression), stored
/// otherwise. No zip64, so archives stop at 4 GB and 65,535 entries.
enum ZipWriter {
    static let maxEntries = 65_000
    static let maxBytes: Int64 = 0xFFFF_FFF0

    struct Entry: Hashable {
        let name: String
        let path: String
        let isDirectory: Bool
    }

    enum Failure: Error, CustomStringConvertible {
        case tooLarge, tooManyEntries
        var description: String {
            switch self {
            case .tooLarge: return "The archive would be larger than 4 GB"
            case .tooManyEntries: return "Too many files for one archive"
            }
        }
    }

    struct Summary { let files: Int; let compressedBytes: Int64 }

    static func write(_ entries: [Entry], to path: String, read: (String) throws -> Data,
                      date: Date = Date()) throws -> Summary {
        guard entries.count <= maxEntries else { throw Failure.tooManyEntries }
        guard FileManager.default.createFile(atPath: path, contents: nil),
              let handle = FileHandle(forWritingAtPath: path) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? handle.close() }
        let (dosTime, dosDate) = dos(date)
        var central = Data()
        var offset: Int64 = 0
        var files = 0
        for entry in entries {
            let name = Data(entry.name.utf8)
            let raw = entry.isDirectory ? Data() : try read(entry.path)
            let crc = crc32(raw)
            var method: UInt16 = 0
            var body = raw
            if let deflated = deflate(raw), deflated.count < raw.count { method = 8; body = deflated }
            guard offset + Int64(body.count) + Int64(name.count) + 30 < maxBytes, raw.count < maxBytes else { throw Failure.tooLarge }

            var local = Data()
            local.le32(0x0403_4b50); local.le16(20); local.le16(0x0800) // version, UTF-8 names
            local.le16(method); local.le16(dosTime); local.le16(dosDate)
            local.le32(crc); local.le32(UInt32(body.count)); local.le32(UInt32(raw.count))
            local.le16(UInt16(name.count)); local.le16(0)
            local.append(name)
            try handle.write(contentsOf: local)
            try handle.write(contentsOf: body)

            central.le32(0x0201_4b50); central.le16(0x031E); central.le16(20); central.le16(0x0800)
            central.le16(method); central.le16(dosTime); central.le16(dosDate)
            central.le32(crc); central.le32(UInt32(body.count)); central.le32(UInt32(raw.count))
            central.le16(UInt16(name.count)); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
            central.le32(entry.isDirectory ? UInt32(0o040755) << 16 | 0x10 : UInt32(0o100644) << 16)
            central.le32(UInt32(offset))
            central.append(name)

            offset += Int64(local.count + body.count)
            if !entry.isDirectory { files += 1 }
        }
        guard offset + Int64(central.count) < maxBytes else { throw Failure.tooLarge }
        var end = Data()
        end.le32(0x0605_4b50); end.le16(0); end.le16(0)
        end.le16(UInt16(entries.count)); end.le16(UInt16(entries.count))
        end.le32(UInt32(central.count)); end.le32(UInt32(offset)); end.le16(0)
        try handle.write(contentsOf: central)
        try handle.write(contentsOf: end)
        return Summary(files: files, compressedBytes: offset + Int64(central.count + end.count))
    }

    /// Raw DEFLATE (no zlib header), as zip expects. Nil where unavailable or not smaller.
    static func deflate(_ data: Data) -> Data? {
        #if canImport(Compression)
        guard data.count > 64 else { return nil }
        let capacity = data.count
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return out.prefix(written)
        #else
        return nil
        #endif
    }

    static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func dos(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year: Int = max(1980, c.year ?? 1980)
        let hour: Int = c.hour ?? 0, minute: Int = c.minute ?? 0, second: Int = c.second ?? 0
        let month: Int = c.month ?? 1, dayOfMonth: Int = c.day ?? 1
        let time: Int = (hour << 11) | (minute << 5) | (second / 2)
        let day: Int = ((year - 1980) << 9) | (month << 5) | dayOfMonth
        return (UInt16(truncatingIfNeeded: time), UInt16(truncatingIfNeeded: day))
    }
}

extension Data {
    mutating func le16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func le32(_ v: UInt32) { for shift in stride(from: 0, to: 32, by: 8) { append(UInt8((v >> UInt32(shift)) & 0xFF)) } }
}
