import Foundation
import OpCore

/// What the scanner leaves out, from the approved design: hidden items, links, packages,
/// `node_modules`, and system or private folders.
public struct ScanRules: Sendable {
    /// Folders never indexed, nor anything inside them (absolute, normalised).
    public var excludedRoots: [String]
    /// Folder names skipped wherever they appear.
    public var skippedFolderNames: Set<String>
    /// Folders with these extensions are packages or bundles (an app, a photo library) and
    /// are skipped whole.
    public var packageExtensions: Set<String>

    public static let defaultSkippedFolderNames: Set<String> = ["node_modules", "__pycache__", "$RECYCLE.BIN", "System Volume Information"]
    public static let defaultPackageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "pkg", "mpkg", "photoslibrary", "musiclibrary",
        "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "xcarchive", "xcodeproj", "xcworkspace", "dSYM",
        "sparsebundle", "photolibrary", "aplibrary",
    ]

    public init(excludedRoots: [String], skippedFolderNames: Set<String> = ScanRules.defaultSkippedFolderNames,
                packageExtensions: Set<String> = ScanRules.defaultPackageExtensions) {
        self.excludedRoots = excludedRoots.map(KnowledgePaths.normalize)
        self.skippedFolderNames = skippedFolderNames
        self.packageExtensions = packageExtensions
    }

    /// The defaults for a user: their Library and AppData, SSH keys and keychains, plus the
    /// app's own data folder (which holds this index).
    public static func defaults(home: String, appData: String?) -> ScanRules {
        let h = KnowledgePaths.normalize(home)
        var roots = ["\(h)/Library", "\(h)/AppData", "\(h)/.ssh", "\(h)/.gnupg"]
        if let appData { roots.append(appData) }
        return ScanRules(excludedRoots: roots)
    }

    public func isExcluded(_ path: String) -> Bool {
        let p = KnowledgePaths.normalize(path)
        return excludedRoots.contains { p == $0 || KnowledgePaths.isInside(p, $0) }
    }

    /// True for folders the walk never enters: hidden, skipped by name, packages, excluded.
    func skipsDirectory(named name: String, at path: String) -> Bool {
        if name.hasPrefix(".") || skippedFolderNames.contains(name) { return true }
        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, packageExtensions.contains(ext) || packageExtensions.contains(ext.lowercased()) { return true }
        return isExcluded(path)
    }
}

/// Counts from one scan of a folder.
public struct ScanReport: Sendable, Equatable {
    public var added = 0
    public var updated = 0
    public var removed = 0
    public var unchanged = 0
    /// Files indexed by name only with a reason (too large, unreadable, crashed).
    public var skipped = 0
    /// True when the 100,000-file limit stopped new files being added.
    public var limitReached = false
    /// True when the scan was stopped early (paused or cancelled); nothing was removed then.
    public var interrupted = false
    public init() {}
}

/// Brings the index up to date with one folder: re-extracts only files whose size, time or
/// (for small, recently changed files) content changed, and removes files that are gone.
/// Change events only tell the app where to scan; the scan decides what changed, so a
/// missed or merged event costs a delay, not a stale index.
public struct FolderScanner: Sendable {
    public var rules: ScanRules
    public var extractors: ExtractorSet
    public var totalFileLimit: Int
    /// Detects cloud files that are not downloaded; they are indexed by name only and never read.
    public var isPlaceholder: @Sendable (String) -> Bool
    /// Small files modified this recently are also compared by content hash, which catches a
    /// same-size rewrite within one file-time tick (the PR 39 Windows case).
    public static let recentWindow: TimeInterval = 600

    public init(rules: ScanRules, extractors: ExtractorSet = ExtractorSet(), totalFileLimit: Int = KnowledgeLimits.totalFiles,
                isPlaceholder: @escaping @Sendable (String) -> Bool = CloudPlaceholder.isPlaceholder) {
        self.rules = rules
        self.extractors = extractors
        self.totalFileLimit = totalFileLimit
        self.isPlaceholder = isPlaceholder
    }

    struct Seen {
        let path: String
        let size: Int64
        let modified: Double
        let placeholder: Bool
    }

    /// Scans `folder`. `shouldContinue` is checked between files; returning false stops the
    /// scan without removing anything.
    public func scan(_ folder: KnowledgeFolder, index: KnowledgeIndex, now: Date = Date(),
                     shouldContinue: () -> Bool = { true }) throws -> ScanReport {
        var report = ScanReport()
        CloudPlaceholder.preventDownloadsOnThisThread()
        // A folder that is missing or unreadable (an unplugged drive) is left as it is:
        // removing its files would throw the index away until the drive is back.
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else {
            report.interrupted = true
            return report
        }
        let known = try index.files(inFolder: folder.id)
        var total = try index.totalFileCount()
        var seen: Set<String> = []
        for item in walk(folder.path) {
            guard shouldContinue() else { report.interrupted = true; return report }
            seen.insert(item.path)
            let existing = known[item.path]
            if let existing, existing.size == item.size, existing.modified == item.modified {
                let recent = now.timeIntervalSince1970 - item.modified < Self.recentWindow
                let wasPlaceholder = existing.skipReason == CloudPlaceholder.skipReason
                if wasPlaceholder == item.placeholder,
                   item.placeholder || !(recent && existing.contentHash != nil && Self.hash(item.path, size: item.size) != existing.contentHash) {
                    report.unchanged += 1
                    continue
                }
            }
            if existing == nil {
                guard total < totalFileLimit else { report.limitReached = true; continue }
                total += 1
            }
            // A placeholder is never read, not even to hash it: that would download it.
            let fingerprint = KnowledgeIndex.Fingerprint(size: item.size, modified: item.modified,
                                                         contentHash: item.placeholder ? nil : Self.hash(item.path, size: item.size))
            try index.beginExtracting(item.path, folderId: folder.id, fingerprint: fingerprint, now: now)
            let extraction = item.placeholder ? .nameOnly(reason: CloudPlaceholder.skipReason)
                : extractors.extract(path: item.path, size: item.size)
            try index.store(item.path, folderId: folder.id, fingerprint: fingerprint, extraction: extraction, now: now)
            if case .nameOnly(let reason?) = extraction, !reason.isEmpty { report.skipped += 1 }
            if existing == nil { report.added += 1 } else { report.updated += 1 }
        }
        for path in known.keys where !seen.contains(path) {
            try index.removeFile(path)
            report.removed += 1
        }
        try index.markScanned(folder.path, at: now)
        return report
    }

    /// SHA-256 of files up to 1 MiB (the `FileFingerprint` rule); nil for larger files.
    static func hash(_ path: String, size: Int64) -> String? {
        guard size <= 1 << 20 else { return nil }
        return try? SHA256.hex(fileAt: URL(fileURLWithPath: path))
    }

    /// Regular files under `root`, breadth first, names sorted, never following links and
    /// never entering skipped folders.
    func walk(_ root: String) -> [Seen] {
        var out: [Seen] = []
        var queue = [KnowledgePaths.normalize(root)]
        let fm = FileManager.default
        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard let names = try? fm.contentsOfDirectory(atPath: current) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") {
                let full = current.hasSuffix("/") ? current + name : current + "/" + name
                guard let attributes = try? fm.attributesOfItem(atPath: full),
                      let type = attributes[.type] as? FileAttributeType else { continue }
                if type == .typeDirectory {
                    if !rules.skipsDirectory(named: name, at: full) { queue.append(full) }
                    continue
                }
                // Links could point anywhere: never follow or index them.
                guard type == .typeRegular, !rules.isExcluded(full) else { continue }
                out.append(Seen(path: full, size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                modified: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                                placeholder: isPlaceholder(full)))
            }
        }
        return out
    }
}

/// The index plus the rules for adding folders and scanning them: what the app's Knowledge
/// settings and the planner tools use.
public final class KnowledgeService: @unchecked Sendable {
    public let index: KnowledgeIndex
    public let scanner: FolderScanner

    public init(index: KnowledgeIndex, scanner: FolderScanner) {
        self.index = index
        self.scanner = scanner
    }

    /// Opens `knowledge.sqlite` in the app's data folder, recovering from an interrupted run.
    public static func open(appData: String, home: String, extractors: ExtractorSet = ExtractorSet()) throws -> KnowledgeService {
        let path = KnowledgePaths.normalize(appData) + "/" + KnowledgeIndex.fileName
        let index = try KnowledgeIndex(path: path)
        try index.recoverInterrupted()
        return KnowledgeService(index: index,
                                scanner: FolderScanner(rules: .defaults(home: home, appData: appData), extractors: extractors))
    }

    /// Adds a folder the user chose. System and private folders are refused.
    @discardableResult
    public func addFolder(_ path: String) throws -> KnowledgeFolder {
        let path = KnowledgePaths.normalize(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw KnowledgeError.notAFolder(path)
        }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil { throw KnowledgeError.notAFolder(path) }
        guard !scanner.rules.isExcluded(path) else { throw KnowledgeError.excluded(path) }
        return try index.addFolder(path)
    }

    /// Scans every active folder (or just `path`).
    @discardableResult
    public func scan(_ path: String? = nil, shouldContinue: () -> Bool = { true }) throws -> [String: ScanReport] {
        var out: [String: ScanReport] = [:]
        for folder in try index.folders() where folder.state == .active {
            if let path, KnowledgePaths.normalize(path) != folder.path { continue }
            out[folder.path] = try scanner.scan(folder, index: index, shouldContinue: shouldContinue)
        }
        return out
    }
}
