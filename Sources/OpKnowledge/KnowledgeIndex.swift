import Foundation

/// An indexed folder as the index view shows it.
public struct KnowledgeFolder: Sendable, Hashable {
    public enum State: String, Sendable { case active, paused }
    public var id: Int64
    public var path: String
    public var state: State
    public var addedAt: Double
    public var lastScan: Double?
    public var fileCount: Int
    public var skippedCount: Int
}

/// A file's row in the index.
public struct KnowledgeFile: Sendable, Hashable {
    public enum Status: String, Sendable {
        /// Name and text are indexed.
        case indexed
        /// Only the name is indexed (normal for the kind, or a skip with a reason).
        case nameOnly
    }
    public var id: Int64
    public var folderId: Int64
    public var path: String
    public var size: Int64
    public var modified: Double
    public var contentHash: String?
    public var kind: String
    public var status: Status
    /// Why the text was not indexed, shown under "Skipped files". Nil for a normal name-only kind.
    public var skipReason: String?
}

/// One search result.
public struct KnowledgeHit: Sendable, Hashable {
    public enum Match: String, Sendable { case name, content }
    public var path: String
    public var folder: String
    public var match: Match
    public var page: Int?
    public var lineStart: Int?
    public var lineEnd: Int?
    /// Up to 32 words around the match; empty for a name match.
    public var snippet: String
    /// BM25 rank (lower is better); 0 for name matches.
    public var score: Double
}

/// The local full-text index of the user's chosen folders, kept in its own SQLite file
/// (`knowledge.sqlite`, design decision 1). Content comes from files the user didn't write:
/// everything read back from here is untrusted (`localFile` origin) to the safety engine.
///
/// One connection guarded by a lock: extraction happens outside it, so searches wait only
/// for short writes.
public final class KnowledgeIndex: @unchecked Sendable {
    public static let schemaVersion: Int64 = 1
    public static let fileName = "knowledge.sqlite"
    /// Results returned by `search` unless the caller asks for fewer.
    public static let defaultHitLimit = 8
    /// The AND query falls back to OR when it finds fewer hits than this.
    static let fallbackThreshold = 3

    private let db: KnowledgeConnection
    private let lock = NSLock()

    public static var libraryVersion: String { KnowledgeConnection.libraryVersion }

    /// Opens or creates the index. Pass ":memory:" for tests.
    public init(path: String) throws {
        db = try KnowledgeConnection(path: path)
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;")
        try Self.checkFullTextSearch(db)
        try migrate()
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Schema

    /// FTS5 and its trigram tokenizer (SQLite 3.34+) must be compiled in.
    static func checkFullTextSearch(_ db: KnowledgeConnection) throws {
        do {
            try db.exec("CREATE VIRTUAL TABLE temp.fts5_probe USING fts5(x, tokenize='trigram'); DROP TABLE temp.fts5_probe;")
        } catch {
            throw KnowledgeError.fullTextSearchUnavailable("SQLite \(KnowledgeConnection.libraryVersion): \(error)")
        }
    }

    private func migrate() throws {
        let version = try db.prepare("PRAGMA user_version;")
        let current = try version.step() ? version.int64(0) : 0
        guard current < 1 else { return }
        try db.exec("""
        BEGIN;
        CREATE TABLE folders (
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            state TEXT NOT NULL DEFAULT 'active',
            added_at REAL NOT NULL,
            last_scan REAL
        );
        CREATE TABLE files (
            id INTEGER PRIMARY KEY,
            folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
            path TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            size INTEGER NOT NULL,
            modified REAL NOT NULL,
            content_hash TEXT,
            kind TEXT NOT NULL,
            status TEXT NOT NULL,
            skip_reason TEXT,
            indexed_at REAL NOT NULL
        );
        CREATE INDEX files_folder ON files(folder_id);
        CREATE TABLE chunks (
            id INTEGER PRIMARY KEY,
            file_id INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
            ordinal INTEGER NOT NULL,
            page INTEGER,
            line_start INTEGER,
            line_end INTEGER,
            text TEXT NOT NULL
        );
        CREATE INDEX chunks_file ON chunks(file_id);
        -- Crash guard: a file is recorded here while it is being extracted.
        CREATE TABLE extracting (
            path TEXT PRIMARY KEY,
            folder_id INTEGER NOT NULL,
            size INTEGER NOT NULL,
            modified REAL NOT NULL,
            content_hash TEXT,
            started REAL NOT NULL
        );
        CREATE VIRTUAL TABLE chunk_fts USING fts5(
            text, content='chunks', content_rowid='id', tokenize='unicode61 remove_diacritics 2'
        );
        CREATE TRIGGER chunks_ai AFTER INSERT ON chunks BEGIN
            INSERT INTO chunk_fts(rowid, text) VALUES (new.id, new.text);
        END;
        CREATE TRIGGER chunks_ad AFTER DELETE ON chunks BEGIN
            INSERT INTO chunk_fts(chunk_fts, rowid, text) VALUES ('delete', old.id, old.text);
        END;
        CREATE VIRTUAL TABLE name_fts USING fts5(
            name, path, content='files', content_rowid='id', tokenize='trigram'
        );
        CREATE TRIGGER files_ai AFTER INSERT ON files BEGIN
            INSERT INTO name_fts(rowid, name, path) VALUES (new.id, new.name, new.path);
        END;
        CREATE TRIGGER files_ad AFTER DELETE ON files BEGIN
            INSERT INTO name_fts(name_fts, rowid, name, path) VALUES ('delete', old.id, old.name, old.path);
        END;
        CREATE TRIGGER files_au AFTER UPDATE OF name, path ON files BEGIN
            INSERT INTO name_fts(name_fts, rowid, name, path) VALUES ('delete', old.id, old.name, old.path);
            INSERT INTO name_fts(rowid, name, path) VALUES (new.id, new.name, new.path);
        END;
        PRAGMA user_version = 1;
        COMMIT;
        """)
    }

    public func schemaVersionOnDisk() throws -> Int64 {
        try locked {
            let s = try db.prepare("PRAGMA user_version;")
            return try s.step() ? s.int64(0) : 0
        }
    }

    // MARK: Folders

    /// Adds a folder. A folder inside one already indexed is refused; adding a parent of
    /// indexed folders takes their files over, so nothing is indexed twice.
    @discardableResult
    public func addFolder(_ path: String, now: Date = Date()) throws -> KnowledgeFolder {
        let path = KnowledgePaths.normalize(path)
        return try locked {
            for existing in try folderPaths() {
                if KnowledgePaths.isInside(path, existing) || path == existing {
                    throw KnowledgeError.alreadyCovered(folder: path, by: existing)
                }
            }
            try db.exec("BEGIN;")
            do {
                try db.prepare("INSERT INTO folders(path, state, added_at) VALUES (?, 'active', ?);")
                    .bind(1, path).bind(2, now.timeIntervalSince1970).run()
                let id = db.lastInsertRowId
                for child in try folderPaths() where KnowledgePaths.isInside(child, path) {
                    try db.prepare("UPDATE files SET folder_id = ? WHERE folder_id = (SELECT id FROM folders WHERE path = ?);")
                        .bind(1, id).bind(2, child).run()
                    try db.prepare("DELETE FROM folders WHERE path = ?;").bind(1, child).run()
                }
                try db.exec("COMMIT;")
            } catch {
                try? db.exec("ROLLBACK;")
                throw error
            }
            return try folderRecord(path)!
        }
    }

    /// Removes a folder and, at once, everything indexed from it.
    public func removeFolder(_ path: String) throws {
        let path = KnowledgePaths.normalize(path)
        try locked {
            try db.prepare("DELETE FROM folders WHERE path = ?;").bind(1, path).run()
            guard db.changes > 0 else { throw KnowledgeError.notIndexed(path) }
            try db.prepare("DELETE FROM extracting WHERE path = ? OR path LIKE ? ESCAPE '\\';")
                .bind(1, path).bind(2, KnowledgePaths.likePrefix(path)).run()
        }
    }

    public func setState(_ state: KnowledgeFolder.State, for path: String) throws {
        let path = KnowledgePaths.normalize(path)
        try locked {
            try db.prepare("UPDATE folders SET state = ? WHERE path = ?;").bind(1, state.rawValue).bind(2, path).run()
            guard db.changes > 0 else { throw KnowledgeError.notIndexed(path) }
        }
    }

    public func markScanned(_ path: String, at date: Date = Date()) throws {
        try locked {
            try db.prepare("UPDATE folders SET last_scan = ? WHERE path = ?;")
                .bind(1, date.timeIntervalSince1970).bind(2, KnowledgePaths.normalize(path)).run()
        }
    }

    public func folders() throws -> [KnowledgeFolder] {
        try locked {
            let s = try db.prepare("""
            SELECT f.id, f.path, f.state, f.added_at, f.last_scan,
                   (SELECT COUNT(*) FROM files WHERE folder_id = f.id),
                   (SELECT COUNT(*) FROM files WHERE folder_id = f.id AND skip_reason IS NOT NULL)
            FROM folders f ORDER BY f.path;
            """)
            var out: [KnowledgeFolder] = []
            while try s.step() { out.append(Self.folder(s)) }
            return out
        }
    }

    /// The indexed folder that contains `path`, if any.
    public func folder(containing path: String) throws -> KnowledgeFolder? {
        let path = KnowledgePaths.normalize(path)
        return try folders().first { $0.path == path || KnowledgePaths.isInside(path, $0.path) }
    }

    private func folderPaths() throws -> [String] {
        let s = try db.prepare("SELECT path FROM folders;")
        var out: [String] = []
        while try s.step() { out.append(s.text(0)) }
        return out
    }

    private func folderRecord(_ path: String) throws -> KnowledgeFolder? {
        let s = try db.prepare("""
        SELECT f.id, f.path, f.state, f.added_at, f.last_scan,
               (SELECT COUNT(*) FROM files WHERE folder_id = f.id),
               (SELECT COUNT(*) FROM files WHERE folder_id = f.id AND skip_reason IS NOT NULL)
        FROM folders f WHERE f.path = ?;
        """).bind(1, path)
        return try s.step() ? Self.folder(s) : nil
    }

    private static func folder(_ s: KnowledgeStatement) -> KnowledgeFolder {
        KnowledgeFolder(id: s.int64(0), path: s.text(1), state: .init(rawValue: s.text(2)) ?? .active,
                        addedAt: s.double(3), lastScan: s.optionalDouble(4),
                        fileCount: Int(s.int64(5)), skippedCount: Int(s.int64(6)))
    }

    // MARK: Files

    public func file(at path: String) throws -> KnowledgeFile? {
        try locked {
            let s = try db.prepare("""
            SELECT id, folder_id, path, size, modified, content_hash, kind, status, skip_reason FROM files WHERE path = ?;
            """).bind(1, KnowledgePaths.normalize(path))
            return try s.step() ? Self.file(s) : nil
        }
    }

    /// Every file indexed from a folder, by path.
    public func files(inFolder folderId: Int64) throws -> [String: KnowledgeFile] {
        try locked {
            let s = try db.prepare("""
            SELECT id, folder_id, path, size, modified, content_hash, kind, status, skip_reason FROM files WHERE folder_id = ?;
            """).bind(1, folderId)
            var out: [String: KnowledgeFile] = [:]
            while try s.step() { let f = Self.file(s); out[f.path] = f }
            return out
        }
    }

    /// Files whose text was skipped, with the reason, for the index view.
    public func skippedFiles(limit: Int = 500) throws -> [KnowledgeFile] {
        try locked {
            let s = try db.prepare("""
            SELECT id, folder_id, path, size, modified, content_hash, kind, status, skip_reason FROM files
            WHERE skip_reason IS NOT NULL ORDER BY path LIMIT ?;
            """).bind(1, Int64(limit))
            var out: [KnowledgeFile] = []
            while try s.step() { out.append(Self.file(s)) }
            return out
        }
    }

    public func totalFileCount() throws -> Int {
        try locked {
            let s = try db.prepare("SELECT COUNT(*) FROM files;")
            return try s.step() ? Int(s.int64(0)) : 0
        }
    }

    private static func file(_ s: KnowledgeStatement) -> KnowledgeFile {
        KnowledgeFile(id: s.int64(0), folderId: s.int64(1), path: s.text(2), size: s.int64(3), modified: s.double(4),
                      contentHash: s.optionalText(5), kind: s.text(6), status: .init(rawValue: s.text(7)) ?? .nameOnly,
                      skipReason: s.optionalText(8))
    }

    /// The fingerprint the scanner compares to decide whether a file changed.
    public struct Fingerprint: Sendable, Hashable {
        public var size: Int64
        public var modified: Double
        public var contentHash: String?
        public init(size: Int64, modified: Double, contentHash: String?) {
            self.size = size
            self.modified = modified
            self.contentHash = contentHash
        }
    }

    /// Records the file as being extracted, so a crash during extraction is noticed at the
    /// next launch (`recoverInterrupted`).
    public func beginExtracting(_ path: String, folderId: Int64, fingerprint: Fingerprint, now: Date = Date()) throws {
        try locked {
            try db.prepare("""
            INSERT OR REPLACE INTO extracting(path, folder_id, size, modified, content_hash, started) VALUES (?, ?, ?, ?, ?, ?);
            """).bind(1, KnowledgePaths.normalize(path)).bind(2, folderId).bind(3, fingerprint.size)
                .bind(4, fingerprint.modified).bind(5, fingerprint.contentHash).bind(6, now.timeIntervalSince1970).run()
        }
    }

    /// Stores a file's name and chunks in one transaction, replacing what was there, and
    /// clears its crash-guard record.
    public func store(_ path: String, folderId: Int64, fingerprint: Fingerprint, extraction: Extraction, now: Date = Date()) throws {
        let path = KnowledgePaths.normalize(path)
        let name = (path as NSString).lastPathComponent
        let (status, reason, chunks): (KnowledgeFile.Status, String?, [KnowledgeChunk]) = {
            switch extraction {
            case .chunks(let c): return (c.isEmpty ? .nameOnly : .indexed, nil, c)
            case .nameOnly(let r): return (.nameOnly, r, [])
            }
        }()
        try locked {
            try db.exec("BEGIN;")
            do {
                try db.prepare("DELETE FROM files WHERE path = ?;").bind(1, path).run()
                try db.prepare("""
                INSERT INTO files(folder_id, path, name, size, modified, content_hash, kind, status, skip_reason, indexed_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """).bind(1, folderId).bind(2, path).bind(3, name).bind(4, fingerprint.size).bind(5, fingerprint.modified)
                    .bind(6, fingerprint.contentHash).bind(7, ExtractorSet.kind(of: path)).bind(8, status.rawValue)
                    .bind(9, reason).bind(10, now.timeIntervalSince1970).run()
                let fileId = db.lastInsertRowId
                let insert = try db.prepare("""
                INSERT INTO chunks(file_id, ordinal, page, line_start, line_end, text) VALUES (?, ?, ?, ?, ?, ?);
                """)
                for (n, c) in chunks.enumerated() {
                    insert.reset()
                    try insert.bind(1, fileId).bind(2, Int64(n)).bind(3, c.page.map(Int64.init))
                        .bind(4, c.lineStart.map(Int64.init)).bind(5, c.lineEnd.map(Int64.init)).bind(6, c.text).run()
                }
                try db.prepare("DELETE FROM extracting WHERE path = ?;").bind(1, path).run()
                try db.exec("COMMIT;")
            } catch {
                try? db.exec("ROLLBACK;")
                throw error
            }
        }
    }

    /// Removes a file that no longer exists (or left the folder).
    public func removeFile(_ path: String) throws {
        try locked {
            try db.prepare("DELETE FROM files WHERE path = ?;").bind(1, KnowledgePaths.normalize(path)).run()
        }
    }

    /// Files whose extraction never finished, because the app stopped (most likely crashed)
    /// while reading them. Each is stored as name-only with the reason "could not be read",
    /// with the fingerprint it had, so the scanner leaves it alone until the file changes.
    @discardableResult
    public func recoverInterrupted(now: Date = Date()) throws -> [String] {
        let pending: [(String, Int64, Fingerprint)] = try locked {
            let s = try db.prepare("SELECT path, folder_id, size, modified, content_hash FROM extracting ORDER BY path;")
            var out: [(String, Int64, Fingerprint)] = []
            while try s.step() {
                out.append((s.text(0), s.int64(1), Fingerprint(size: s.int64(2), modified: s.double(3), contentHash: s.optionalText(4))))
            }
            return out
        }
        for (path, folderId, fingerprint) in pending {
            let folderExists: Bool = try locked {
                let s = try db.prepare("SELECT 1 FROM folders WHERE id = ?;").bind(1, folderId)
                return try s.step()
            }
            if folderExists {
                try store(path, folderId: folderId, fingerprint: fingerprint,
                          extraction: .nameOnly(reason: Self.crashedReason), now: now)
            } else {
                try locked { try db.prepare("DELETE FROM extracting WHERE path = ?;").bind(1, path).run() }
            }
        }
        return pending.map(\.0)
    }

    public static let crashedReason = "could not be read (the app stopped while reading it)"

    // MARK: Search

    /// Searches names and text. Every word must match first; with fewer than 3 hits, any word
    /// may. Name matches come first (at most 3), then text matches by BM25 rank, at most one
    /// hit per page or line range. `folder` limits the search to one indexed folder.
    public func search(_ query: String, folder: String? = nil, limit: Int = KnowledgeIndex.defaultHitLimit) throws -> [KnowledgeHit] {
        let limit = max(1, min(limit, 200))
        return try locked {
            var folderId: Int64?
            if let folder {
                let s = try db.prepare("SELECT id FROM folders WHERE path = ?;").bind(1, KnowledgePaths.normalize(folder))
                guard try s.step() else { throw KnowledgeError.notIndexed(folder) }
                folderId = s.int64(0)
            }
            var hits: [KnowledgeHit] = []
            var seen: Set<String> = []
            func add(_ hit: KnowledgeHit) {
                let key = "\(hit.path)#\(hit.page ?? -1):\(hit.lineStart ?? -1)"
                if hits.count < limit, seen.insert(key).inserted { hits.append(hit) }
            }
            if let names = KnowledgeQuery.names(query) {
                for hit in try nameHits(names, folderId: folderId, limit: min(3, limit)) { add(hit) }
            }
            var content = try KnowledgeQuery.all(query).map { try contentHits($0, folderId: folderId, limit: limit) } ?? []
            if content.count < Self.fallbackThreshold, KnowledgeQuery.words(query).count > 1, let any = KnowledgeQuery.any(query) {
                let more = try contentHits(any, folderId: folderId, limit: limit)
                content += more.filter { m in !content.contains { $0.path == m.path && $0.page == m.page && $0.lineStart == m.lineStart } }
            }
            for hit in content { add(hit) }
            return hits
        }
    }

    private func nameHits(_ match: String, folderId: Int64?, limit: Int) throws -> [KnowledgeHit] {
        let s = try db.prepare("""
        SELECT f.path, d.path FROM name_fts JOIN files f ON f.id = name_fts.rowid JOIN folders d ON d.id = f.folder_id
        WHERE name_fts MATCH ? AND (?2 IS NULL OR f.folder_id = ?2)
        ORDER BY bm25(name_fts, 4.0, 1.0), f.path LIMIT ?3;
        """).bind(1, match).bind(2, folderId).bind(3, Int64(limit))
        var out: [KnowledgeHit] = []
        while try s.step() {
            out.append(KnowledgeHit(path: s.text(0), folder: s.text(1), match: .name, snippet: "", score: 0))
        }
        return out
    }

    private func contentHits(_ match: String, folderId: Int64?, limit: Int) throws -> [KnowledgeHit] {
        let s = try db.prepare("""
        SELECT f.path, d.path, c.page, c.line_start, c.line_end,
               snippet(chunk_fts, 0, '', '', '…', 32), bm25(chunk_fts) AS rank
        FROM chunk_fts JOIN chunks c ON c.id = chunk_fts.rowid
        JOIN files f ON f.id = c.file_id JOIN folders d ON d.id = f.folder_id
        WHERE chunk_fts MATCH ? AND (?2 IS NULL OR f.folder_id = ?2)
        ORDER BY rank, f.path, c.ordinal LIMIT ?3;
        """).bind(1, match).bind(2, folderId).bind(3, Int64(limit))
        var out: [KnowledgeHit] = []
        while try s.step() {
            let snippet = s.text(5).split(whereSeparator: \.isNewline).joined(separator: " ")
            out.append(KnowledgeHit(path: s.text(0), folder: s.text(1), match: .content, page: s.optionalInt(2),
                                    lineStart: s.optionalInt(3), lineEnd: s.optionalInt(4), snippet: snippet, score: s.double(6)))
        }
        return out
    }

    /// Like `search`, limited to `path`: an indexed folder or any folder inside one. Nil when no
    /// indexed folder covers `path`.
    public func search(_ query: String, within path: String, limit: Int = KnowledgeIndex.defaultHitLimit) throws -> [KnowledgeHit]? {
        let path = KnowledgePaths.normalize(path)
        guard let folder = try folder(containing: path) else { return nil }
        if folder.path == path { return try search(query, folder: folder.path, limit: limit) }
        return try search(query, folder: folder.path, limit: 200).filter { KnowledgePaths.isInside($0.path, path) }.prefix(limit).map { $0 }
    }

    /// The text of one indexed chunk: a PDF page or the line range a hit names.
    public func chunkText(path: String, page: Int? = nil, lineStart: Int? = nil) throws -> String? {
        try locked {
            let s = try db.prepare("""
            SELECT c.text FROM chunks c JOIN files f ON f.id = c.file_id
            WHERE f.path = ? AND (?2 IS NULL OR c.page = ?2) AND (?3 IS NULL OR c.line_start = ?3)
            ORDER BY c.ordinal LIMIT 1;
            """).bind(1, KnowledgePaths.normalize(path)).bind(2, page.map(Int64.init)).bind(3, lineStart.map(Int64.init))
            return try s.step() ? s.text(0) : nil
        }
    }

    /// Bytes the index takes on disk (0 for an in-memory index).
    public func sizeOnDisk() throws -> Int64 {
        try locked {
            let s = try db.prepare("SELECT page_count * page_size FROM pragma_page_count(), pragma_page_size();")
            return try s.step() ? s.int64(0) : 0
        }
    }
}

/// Path helpers shared by the index and the scanner. Paths use "/" on every platform
/// (Foundation accepts it on Windows too).
public enum KnowledgePaths {
    /// Forward slashes, no "." or ".." parts, no repeated or trailing slash. Lexical only:
    /// links are the scanner's concern (it never follows them).
    public static func normalize(_ path: String) -> String {
        let p = path.replacingOccurrences(of: "\\", with: "/")
        let absolute = p.hasPrefix("/")
        var parts: [Substring] = []
        for part in p.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == "..", let last = parts.last, last != "..", !(parts.count == 1 && last.hasSuffix(":")) {
                parts.removeLast()
                continue
            }
            if part == "..", absolute || parts.first?.hasSuffix(":") == true { continue }
            parts.append(part)
        }
        let joined = parts.joined(separator: "/")
        // "/C:/Users" (how FileScope writes Windows paths) is the same place as "C:/Users".
        if absolute, let first = parts.first, first.count == 2, first.first!.isLetter, first.last == ":" {
            return parts.count == 1 ? joined + "/" : joined
        }
        if absolute { return "/" + joined }
        // "C:" alone becomes "C:/" so it stays a root.
        if parts.count == 1, joined.hasSuffix(":") { return joined + "/" }
        return joined.isEmpty ? "." : joined
    }

    /// True when `path` is strictly inside `folder`.
    public static func isInside(_ path: String, _ folder: String) -> Bool {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return path.hasPrefix(prefix) && path.count > prefix.count
    }

    /// A LIKE pattern matching everything inside `folder`, with LIKE wildcards escaped.
    static func likePrefix(_ folder: String) -> String {
        let escaped = folder.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return escaped + "/%"
    }
}
