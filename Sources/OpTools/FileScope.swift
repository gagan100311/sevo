import Foundation
import OpCore
import OpJournal
#if canImport(Darwin)
import Darwin
#endif

public enum FileToolError: Error, Equatable, Sendable, CustomStringConvertible {
    case missingArgument(String)
    case outsideScope(String)
    case notFound(String)
    case alreadyExists(String)
    case invalidName(String)
    case notAFolder(String)
    case emptyTargets

    public var description: String {
        switch self {
        case .missingArgument(let a): return "Missing argument \(a)"
        case .outsideScope(let p): return "\(p) is outside the folder this task may change"
        case .notFound(let p): return "Nothing at \(p)"
        case .alreadyExists(let p): return "Something is already at \(p)"
        case .invalidName(let n): return "\"\(n)\" is not a valid name"
        case .notAFolder(let p): return "\(p) is not a folder"
        case .emptyTargets: return "No files given"
        }
    }
}

/// The folder a task may change. Relative paths resolve inside it; absolute paths must be
/// inside it; `..` cannot climb out. Files outside the scope are never touched.
public struct FileScope: Sendable, Hashable {
    public let root: String

    public init(root: String) {
        self.root = Self.normalize(root)
    }

    public func resolve(_ path: String) throws -> String {
        guard !path.isEmpty, !path.contains("\0") else { throw FileToolError.invalidName(path) }
        let joined = path.hasPrefix("/") ? path : (root as NSString).appendingPathComponent(path)
        let full = Self.normalize(joined)
        guard full == root || full.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { throw FileToolError.outsideScope(path) }
        try checkLinks(full, original: path)
        return full
    }

    /// The lexical check above does not see links. A link inside the folder may point
    /// anywhere, and file APIs follow it, so every existing component below the root is
    /// checked: a link must lead back inside the folder, and a link whose target is missing
    /// (which a write would create outside) is refused.
    func checkLinks(_ full: String, original: String) throws {
        guard full != root else { return }
        let fm = FileManager.default
        let realRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        let prefix = realRoot.hasSuffix("/") ? realRoot : realRoot + "/"
        var current = root
        for part in full.dropFirst(root.count).split(separator: "/") {
            current = (current as NSString).appendingPathComponent(String(part))
            guard let attributes = try? fm.attributesOfItem(atPath: current) else { return }  // nothing further exists
            guard (attributes[.type] as? FileAttributeType) == .typeSymbolicLink else { continue }
            let target = URL(fileURLWithPath: current).resolvingSymlinksInPath().path
            guard fm.fileExists(atPath: target), target == realRoot || target.hasPrefix(prefix) else {
                throw FileToolError.outsideScope(original)
            }
        }
    }

    /// Resolves `.` and `..` lexically, without following links.
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The path shown to the user: relative to the scope.
    public func display(_ full: String) -> String {
        if full == root { return "." }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : full
    }

    /// A single path component: no separators, not `.` or `..`, not empty.
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0") && !name.contains(":")
    }
}

/// Where "Move to Trash" sends things. The Mac uses the Finder Trash; elsewhere, a folder.
public protocol TrashBackend: Sendable {
    /// Moves `path` to the Trash and returns where it went.
    func trash(_ path: String) throws -> String
}

public struct SystemTrash: TrashBackend {
    /// Fallback folder on platforms without a system Trash API.
    public let fallbackFolder: String

    public init(fallbackFolder: String = (NSTemporaryDirectory() as NSString).appendingPathComponent("OpTrash")) {
        self.fallbackFolder = fallbackFolder
    }

    public func trash(_ path: String) throws -> String {
        #if os(macOS)
        var result: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        return result?.path ?? path
        #else
        return try FolderTrash(folder: fallbackFolder).trash(path)
        #endif
    }
}

/// Moves items into a folder, keeping names unique. Used for tests and non-Apple platforms.
public struct FolderTrash: TrashBackend {
    public let folder: String

    public init(folder: String) {
        self.folder = folder
    }

    public func trash(_ path: String) throws -> String {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let name = (path as NSString).lastPathComponent
        var destination = (folder as NSString).appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: destination) {
            destination = (folder as NSString).appendingPathComponent("\(name) \(n)")
            n += 1
        }
        try FileManager.default.moveItem(atPath: path, toPath: destination)
        return destination
    }
}

/// Where a file came from, for provenance. Files the system marked as downloaded (the
/// quarantine attribute) count as web content; everything else is a local file.
public enum FileOrigin {
    public static func origin(of path: String) -> Origin {
        #if canImport(Darwin)
        let size = getxattr(path, "com.apple.quarantine", nil, 0, 0, 0)
        if size >= 0 { return .web }
        #endif
        return .localFile
    }
}
