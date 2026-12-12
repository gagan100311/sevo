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
    /// A home folder such as Documents that is neither the task folder nor indexed.
    case userFolderNotAvailable(String)

    public var description: String {
        switch self {
        case .missingArgument(let a): return "Missing argument \(a)"
        case .outsideScope(let p): return "\(p) is outside the folder this task may change"
        case .notFound(let p): return "Couldn't find \(p) in the task folder or the folders Sevo can read"
        case .alreadyExists(let p): return "Something is already at \(p)"
        case .invalidName(let n): return "\"\(n)\" is not a valid name"
        case .notAFolder(let p): return "\(p) is not a folder"
        case .emptyTargets: return "No files given"
        case .userFolderNotAvailable(let p):
            return "Sevo can only see your task folder and the folders in Settings > Knowledge. Add \(p) there, or make it the task folder."
        }
    }
}

/// The folder a task may change. Relative paths resolve inside it; absolute paths must be
/// inside it; `..` cannot climb out. Files outside the scope are never touched.
///
/// `readRoots` are the folders the user indexed for folder knowledge (design decision 2):
/// tools that only read may open files there through `resolveForReading`. Every tool that
/// changes files uses `resolve`, which never accepts them.
public struct FileScope: Sendable, Hashable {
    public let root: String
    public let readRoots: [String]

    /// The home folders people ask for by name ("what's in my Downloads?"). Apps add them to
    /// `readRoots`, so tools that only read can list and open them; nothing there is ever changed.
    public static let userFolderNames = ["Documents", "Downloads", "Desktop"]

    public static func userFolderRoots(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [String] {
        userFolderNames.map { (home as NSString).appendingPathComponent($0) }
    }

    public init(root: String, readRoots: [String] = []) {
        self.root = Self.normalize(root)
        self.readRoots = readRoots.map { Self.normalize(Self.slashed($0)) }
    }

    public func resolve(_ path: String) throws -> String {
        guard !path.isEmpty, !path.contains("\0") else { throw FileToolError.invalidName(path) }
        #if os(Windows)
        // "C:\Users\..." or "C:/Users/..." is absolute, not a name inside the root.
        let slashedPath = Self.slashed(path)
        if Self.hasDrive(slashedPath) {
            let full = Self.normalize(slashedPath)
            let base = Self.normalize(Self.slashed(root))
            guard Self.sameOrInside(full, base) else { throw FileToolError.outsideScope(path) }
            try checkLinks(full, original: path, root: base)
            return Self.driveForm(full)
        }
        #endif
        let joined = path.hasPrefix("/") ? path : (root as NSString).appendingPathComponent(path)
        let full = Self.normalize(joined)
        guard full == root || full.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { throw FileToolError.outsideScope(path) }
        try checkLinks(full, original: path)
        return full
    }

    /// For tools that only read: a path inside the task folder, or an absolute path inside
    /// one of the read roots. Links must stay inside the root they start in.
    public func resolveForReading(_ path: String) throws -> String {
        do {
            return try resolve(path)
        } catch FileToolError.outsideScope {
            let slashed = Self.slashed(path)
            guard slashed.hasPrefix("/") || Self.hasDrive(slashed) else { throw FileToolError.outsideScope(path) }
            let full = Self.normalize(slashed)
            for readRoot in readRoots where Self.sameOrInside(full, readRoot) {
                try checkLinks(full, original: path, root: readRoot)
                return Self.driveForm(full)
            }
            throw FileToolError.outsideScope(path)
        }
    }

    /// True when `path` is inside a read root but not inside the task folder.
    public func isReadOnly(_ full: String) -> Bool {
        !Self.sameOrInside(Self.normalize(Self.slashed(full)), Self.normalize(Self.slashed(root)))
    }

    /// Lexical containment; case-insensitive on Windows, whose file names are.
    static func sameOrInside(_ path: String, _ folder: String) -> Bool {
        #if os(Windows)
        let p = path.lowercased(), f = folder.lowercased()
        #else
        let p = path, f = folder
        #endif
        return p == f || p.hasPrefix(f.hasSuffix("/") ? f : f + "/")
    }

    /// Backslashes become slashes on Windows, where the index stores "C:/Users/..." paths.
    static func slashed(_ path: String) -> String {
        #if os(Windows)
        return path.replacingOccurrences(of: "\\", with: "/")
        #else
        return path
        #endif
    }

    /// "/C:/Users/x" -> "C:/Users/x", the form Windows file APIs take; other paths unchanged.
    static func driveForm(_ path: String) -> String {
        let rest = path.dropFirst()
        return path.hasPrefix("/") && hasDrive(String(rest)) ? String(rest) : path
    }

    static func hasDrive(_ path: String) -> Bool {
        let c = Array(path.prefix(3))
        return c.count >= 2 && c[0].isLetter && c[1] == ":"
    }

    /// The lexical check above does not see links. A link inside the folder may point
    /// anywhere, and file APIs follow it, so every existing component below the root is
    /// checked: a link must lead back inside the folder, and a link whose target is missing
    /// (which a write would create outside) is refused.
    func checkLinks(_ full: String, original: String) throws {
        try checkLinks(full, original: original, root: root)
    }

    func checkLinks(_ full: String, original: String, root: String) throws {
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
