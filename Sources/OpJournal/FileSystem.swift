import Foundation
import OpCore
#if canImport(Darwin)
import Darwin
#endif

/// How a snapshot was stored.
public enum CaptureMethod: String, Sendable, Codable {
    /// APFS clone: shares blocks with the original until either changes, so near-free.
    case clone
    /// A plain copy, counted against the per-task cap.
    case copy
}

/// The file operations the journal needs, behind a protocol so the core stays portable and
/// tests can simulate low disk space or volumes without clone support.
public protocol JournalFileSystem: Sendable {
    func exists(_ path: String) -> Bool
    func isDirectory(_ path: String) -> Bool
    /// Bytes used by a file, or by everything inside a folder.
    func size(_ path: String) throws -> Int64
    /// Free bytes on the volume holding `path`.
    func freeSpace(at path: String) throws -> Int64
    /// Clones if the volume supports it, otherwise throws `JournalFileSystemError.cloneUnsupported`.
    func clone(_ source: String, to destination: String) throws
    /// Whether `clone` is expected to work for `path` (the volume supports cloning).
    func canClone(_ path: String) -> Bool
    func copy(_ source: String, to destination: String) throws
    func move(_ source: String, to destination: String) throws
    func remove(_ path: String) throws
    func createDirectory(_ path: String) throws
    /// SHA-256 of a file, or of a folder's relative paths and file hashes.
    func checksum(_ path: String) throws -> String
    func read(_ path: String) throws -> Data
    func write(_ data: Data, to path: String) throws
    func fingerprint(_ path: String) -> (exists: Bool, size: Int64?, modified: Double?, inode: UInt64?)
}

public enum JournalFileSystemError: Error, Equatable, Sendable {
    case cloneUnsupported
    case notFound(String)
}

/// The real file system. Clones with `clonefile(2)` on Apple platforms; elsewhere always copies.
public struct LocalFileSystem: JournalFileSystem {
    public init() {}

    private var fm: FileManager { FileManager.default }

    public func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }

    public func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return fm.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    public func size(_ path: String) throws -> Int64 {
        guard exists(path) else { throw JournalFileSystemError.notFound(path) }
        if !isDirectory(path) {
            return (try fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        for relative in try fm.subpathsOfDirectory(atPath: path) {
            let full = (path as NSString).appendingPathComponent(relative)
            if !isDirectory(full) {
                total += (try fm.attributesOfItem(atPath: full)[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
        return total
    }

    public func freeSpace(at path: String) throws -> Int64 {
        var probe = path
        while !exists(probe) && probe != "/" && !probe.isEmpty { probe = (probe as NSString).deletingLastPathComponent }
        let attributes = try fm.attributesOfFileSystem(forPath: probe.isEmpty ? "/" : probe)
        return (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }

    public func clone(_ source: String, to destination: String) throws {
        #if canImport(Darwin)
        if clonefile(source, destination, 0) == 0 { return }
        throw JournalFileSystemError.cloneUnsupported
        #else
        throw JournalFileSystemError.cloneUnsupported
        #endif
    }

    public func canClone(_ path: String) -> Bool {
        #if canImport(Darwin)
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeSupportsFileCloningKey])
        return values?.volumeSupportsFileCloning ?? false
        #else
        return false
        #endif
    }

    public func copy(_ source: String, to destination: String) throws {
        try fm.copyItem(atPath: source, toPath: destination)
    }

    public func move(_ source: String, to destination: String) throws {
        try fm.moveItem(atPath: source, toPath: destination)
    }

    public func remove(_ path: String) throws {
        if exists(path) { try fm.removeItem(atPath: path) }
    }

    public func createDirectory(_ path: String) throws {
        try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    public func checksum(_ path: String) throws -> String {
        guard exists(path) else { throw JournalFileSystemError.notFound(path) }
        if !isDirectory(path) { return try SHA256.hex(fileAt: URL(fileURLWithPath: path)) }
        var lines: [String] = []
        for relative in try fm.subpathsOfDirectory(atPath: path).sorted() {
            let full = (path as NSString).appendingPathComponent(relative)
            lines.append(isDirectory(full) ? "d \(relative)" : "f \(relative) \(try SHA256.hex(fileAt: URL(fileURLWithPath: full)))")
        }
        return SHA256.hex(lines.joined(separator: "\n"))
    }

    public func read(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }

    public func write(_ data: Data, to path: String) throws {
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    public func fingerprint(_ path: String) -> (exists: Bool, size: Int64?, modified: Double?, inode: UInt64?) {
        guard let attributes = try? fm.attributesOfItem(atPath: path) else { return (false, nil, nil, nil) }
        let size = isDirectory(path) ? (try? self.size(path)) : (attributes[.size] as? NSNumber)?.int64Value
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        return (true, size, modified, inode)
    }
}
