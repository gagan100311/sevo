import Foundation
import OpCore

/// The model catalogue that ships inside the app bundle (covered by the app's code signature).
/// Every downloadable file is pinned by revision, size and SHA-256.
public struct ModelCatalogue: Sendable, Hashable, Codable {
    public var catalogueVersion: String
    public var note: String?
    public var models: [Model]
    /// Speech-to-text and voice-activity models for voice (M14). Kept apart from `models`, which
    /// lists planner models only, so nothing that picks a planner model can pick one of these.
    public var speechModels: [Model]?

    public struct Model: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        public var name: String
        /// "mlx" or "llama.cpp".
        public var runtime: String
        public var licence: String
        public var licenceURL: String
        /// Hugging Face repository and the exact commit the hashes belong to.
        public var repo: String
        public var revision: String
        public var isDefault: Bool?
        /// Speech models only: "speechToText" or "voiceActivity".
        public var role: String?
        public var files: [File]

        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    }

    public struct File: Sendable, Hashable, Codable {
        public var path: String
        public var size: Int64
        public var sha256: String
    }

    /// Hosts the downloader needs: the resolve endpoint and the CDNs it redirects to.
    public static let downloadDomains = ["huggingface.co", "*.hf.co"]

    public static func url(_ model: Model, _ file: File) -> URL? {
        let path = file.path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        return URL(string: "https://huggingface.co/\(model.repo)/resolve/\(model.revision)/\(path)")
    }

    public static func load(from url: URL) throws -> ModelCatalogue {
        try JSONDecoder().decode(ModelCatalogue.self, from: Data(contentsOf: url))
    }

    /// The model the app uses unless the user picks another (first run downloads it).
    public var defaultModel: Model? { models.first { $0.isDefault == true } }

    /// The speech-to-text model voice downloads on first use.
    public var defaultSpeechModel: Model? {
        (speechModels ?? []).first { $0.role == "speechToText" && $0.isDefault == true }
    }

    /// The voice-activity model whisper.cpp uses to drop silence.
    public var voiceActivityModel: Model? { (speechModels ?? []).first { $0.role == "voiceActivity" } }

    /// Every file of `model` is in place under `root`/`model.id`. The downloader moves a file
    /// into place only after its size and SHA-256 matched, so presence means verified.
    public static func isInstalled(_ model: Model, in root: URL) -> Bool {
        let dir = root.appendingPathComponent(model.id, isDirectory: true)
        return model.files.allSatisfy { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.path).path) }
    }
}

public enum DownloadError: Error, Sendable, Hashable, CustomStringConvertible {
    case licenceNotAccepted(model: String)
    case unsafePath(String)
    case badStatus(file: String, status: Int)
    case sizeMismatch(file: String, expected: Int64, actual: Int64)
    case hashMismatch(file: String)

    public var description: String {
        switch self {
        case .licenceNotAccepted(let m): "the licence of \(m) has not been accepted"
        case .unsafePath(let p): "unsafe file path in catalogue: \(p)"
        case .badStatus(let f, let s): "\(f): HTTP \(s)"
        case .sizeMismatch(let f, let e, let a): "\(f): expected \(e) bytes, got \(a)"
        case .hashMismatch(let f): "\(f): SHA-256 does not match the catalogue; the file was deleted"
        }
    }
}

public struct DownloadProgress: Sendable, Hashable {
    public enum Phase: String, Sendable, Hashable {
        /// Bytes are arriving for `file`.
        case downloading
        /// `file` is complete and its SHA-256 is being checked (seconds for a large file).
        case verifying
        /// `file` matched the catalogue and is in place.
        case verified
    }

    public var model: String
    public var file: String
    public var fileIndex: Int
    public var fileCount: Int
    public var bytesDone: Int64
    public var bytesTotal: Int64
    public var phase: Phase = .downloading
}

/// Downloads catalogue models through the gate: resumes partial files with Range requests, checks
/// size and SHA-256 of every file, and moves a file into place only after it verifies.
public struct ModelDownloader: Sendable {
    public let gate: NetworkGate

    public init(gate: NetworkGate) { self.gate = gate }

    /// Downloads `model` into `root/<model.id>/`. The caller shows the licence first and passes
    /// `licenceAccepted: true` only after the user accepted it.
    public func download(_ model: ModelCatalogue.Model, into root: URL, licenceAccepted: Bool,
                         progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }) async throws -> URL {
        guard licenceAccepted else { throw DownloadError.licenceNotAccepted(model: model.name) }
        let fm = FileManager.default
        let dir = root.appendingPathComponent(model.id, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let total = model.totalBytes
        var done: Int64 = 0
        for (index, file) in model.files.enumerated() {
            guard Self.isSafe(file.path), let url = ModelCatalogue.url(model, file) else { throw DownloadError.unsafePath(file.path) }
            let dest = dir.appendingPathComponent(file.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path), Self.size(dest) == file.size {
                progress(DownloadProgress(model: model.name, file: file.path, fileIndex: index + 1, fileCount: model.files.count,
                                          bytesDone: done + file.size, bytesTotal: total, phase: .verifying))
                if (try? SHA256.hex(fileAt: dest)) == file.sha256 {
                    done += file.size
                    progress(DownloadProgress(model: model.name, file: file.path, fileIndex: index + 1, fileCount: model.files.count,
                                              bytesDone: done, bytesTotal: total, phase: .verified))
                    continue
                }
            }
            let part = dest.appendingPathExtension("part")
            var have = Self.size(part)
            if have > file.size { try? fm.removeItem(at: part); have = 0 }
            if have < file.size {
                let base = done
                let start = have
                let request = NetworkRequest(
                    url, initiator: .modelDownload,
                    purpose: "Download \(model.name) (file \(index + 1) of \(model.files.count))",
                    payloadSummary: "", range: start > 0 ? "bytes=\(start)-" : nil)
                let name = model.name, count = model.files.count, path = file.path
                let response = try await gate.download(request, to: part) { n in
                    // A 200 restarts the file; a 206 continues it. Progress is approximate on restarts.
                    progress(DownloadProgress(model: name, file: path, fileIndex: index + 1, fileCount: count,
                                              bytesDone: base + min(start + n, file.size), bytesTotal: total))
                }
                guard response.status == 200 || response.status == 206 else {
                    throw DownloadError.badStatus(file: file.path, status: response.status)
                }
            }
            let got = Self.size(part)
            guard got == file.size else {
                if got > file.size { try? fm.removeItem(at: part) }
                throw DownloadError.sizeMismatch(file: file.path, expected: file.size, actual: got)
            }
            progress(DownloadProgress(model: model.name, file: file.path, fileIndex: index + 1, fileCount: model.files.count,
                                      bytesDone: done + file.size, bytesTotal: total, phase: .verifying))
            guard try SHA256.hex(fileAt: part) == file.sha256.lowercased() else {
                try? fm.removeItem(at: part)
                throw DownloadError.hashMismatch(file: file.path)
            }
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: part, to: dest)
            done += file.size
            progress(DownloadProgress(model: model.name, file: file.path, fileIndex: index + 1, fileCount: model.files.count,
                                      bytesDone: done, bytesTotal: total, phase: .verified))
        }
        return dir
    }

    /// Relative, no "..", no leading "/", no backslashes.
    static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
