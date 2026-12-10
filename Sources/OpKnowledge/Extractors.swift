import Foundation
import OpDocuments

/// What extraction made of one file.
public enum Extraction: Sendable, Equatable {
    /// Text to index, split into chunks.
    case chunks([KnowledgeChunk])
    /// Only the file's name is indexed, with the reason shown under "Skipped files"
    /// (nil when name-only is normal for the kind, such as an image).
    case nameOnly(reason: String?)
}

/// Reads the text of one kind of file. Extractors run outside the index lock, on the
/// indexer's background queue.
public protocol ContentExtractor: Sendable {
    /// True when this extractor handles files with this lowercased extension.
    func handles(extension ext: String) -> Bool
    func extract(path: String, size: Int64) -> Extraction
}

/// The limits from the approved design (decision 4).
public enum KnowledgeLimits {
    public static let textFileBytes: Int64 = 5 * 1024 * 1024
    public static let pdfBytes: Int64 = 100 * 1024 * 1024
    public static let pdfPages = 2_000
    public static let totalFiles = 100_000
    /// Characters kept per file, so one huge file can't fill the index.
    public static let charactersPerFile = 4_000_000
}

/// Plain-text formats: the list `file.search` already reads.
public struct PlainTextExtractor: ContentExtractor {
    public static let extensions: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "xml", "html", "htm", "log",
                                                 "yaml", "yml", "ini", "rtf", "swift", "py", "js", "ts", "css", "sh"]
    public init() {}

    public func handles(extension ext: String) -> Bool { Self.extensions.contains(ext) }

    public func extract(path: String, size: Int64) -> Extraction {
        guard size <= KnowledgeLimits.textFileBytes else { return .nameOnly(reason: "larger than 5 MB") }
        guard let data = FileManager.default.contents(atPath: path) else { return .nameOnly(reason: "could not be read") }
        // A NUL byte in the first 8 KB means this is not really text.
        if data.prefix(8_192).contains(0) { return .nameOnly(reason: "not a text file") }
        var text = String(decoding: data, as: UTF8.self)
        if text.count > KnowledgeLimits.charactersPerFile { text = String(text.prefix(KnowledgeLimits.charactersPerFile)) }
        return .chunks(TextChunker.chunks(text))
    }
}

/// PDF text through the bundled PDFium, one chunk per page. Without PDFium, PDFs are indexed
/// by name only.
public struct PDFTextExtractor: ContentExtractor {
    let engine: @Sendable () throws -> PDFium

    public init(engine: @escaping @Sendable () throws -> PDFium = { try PDFium.shared() }) { self.engine = engine }

    public func handles(extension ext: String) -> Bool { ext == "pdf" }

    public func extract(path: String, size: Int64) -> Extraction {
        guard size <= KnowledgeLimits.pdfBytes else { return .nameOnly(reason: "larger than 100 MB") }
        guard let pdfium = try? engine() else { return .nameOnly(reason: "PDF reader not installed") }
        do {
            let result = try pdfium.text(of: path, limit: KnowledgeLimits.charactersPerFile)
            guard result.pageCount <= KnowledgeLimits.pdfPages else { return .nameOnly(reason: "more than 2,000 pages") }
            let chunks = result.pages.compactMap { page -> KnowledgeChunk? in
                let text = page.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : KnowledgeChunk(text: text, page: page.number)
            }
            // A PDF with pages but no text is most likely scanned; OCR is out of scope.
            return chunks.isEmpty ? .nameOnly(reason: "no text (scanned?)") : .chunks(chunks)
        } catch PDFToolError.passwordProtected {
            return .nameOnly(reason: "password protected")
        } catch {
            return .nameOnly(reason: "could not be read")
        }
    }
}

/// Picks the extractor for a file by extension; other files are indexed by name only.
public struct ExtractorSet: Sendable {
    public var extractors: [any ContentExtractor]

    public init(_ extractors: [any ContentExtractor] = [PlainTextExtractor(), PDFTextExtractor(), OfficeTextExtractor()]) {
        self.extractors = extractors
    }

    public func extract(path: String, size: Int64) -> Extraction {
        let ext = (path as NSString).pathExtension.lowercased()
        guard let extractor = extractors.first(where: { $0.handles(extension: ext) }) else { return .nameOnly(reason: nil) }
        return extractor.extract(path: path, size: size)
    }

    public static func kind(of path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "pdf" { return "pdf" }
        if PlainTextExtractor.extensions.contains(ext) { return "text" }
        if OfficeTextExtractor.extensions.contains(ext) { return "office" }
        return "other"
    }
}
