import CQPDFVendored
import Foundation

public enum PDFToolError: Error, Equatable, Sendable, CustomStringConvertible {
    case notPDF(String)
    case passwordProtected(String)
    case unreadable(String, String)
    case invalidPages(String)
    case pageOutOfRange(String, Int)
    case invalidDegrees(Int)
    case needsTwoFiles
    case failed(String)

    public var description: String {
        switch self {
        case .notPDF(let p): return "\(p) is not a PDF"
        case .passwordProtected(let p): return "\(p) is password-protected"
        case .unreadable(let p, let why): return "\(p) could not be read as a PDF (\(why))"
        case .invalidPages(let s): return "\"\(s)\" is not a page range (use forms like 1-3,5 or 2-z)"
        case .pageOutOfRange(let p, let n): return "\(p) has only \(n) \(n == 1 ? "page" : "pages")"
        case .invalidDegrees(let d): return "Pages can turn by 90, 180 or 270 degrees, not \(d)"
        case .needsTwoFiles: return "Merging needs at least two PDFs"
        case .failed(let why): return "The PDF engine reported an error: \(why)"
        }
    }
}

/// The bundled qpdf, through its C API. Every call opens its own qpdf objects, so calls can
/// run concurrently. File names go in as absolute paths, so none can be read as an option
/// (`-x`) or a response file (`@x`).
public enum QPDF {
    /// The path as C file APIs expect it. Foundation on Windows spells paths "/C:/x" or
    /// "/C:\\x"; qpdf and PDFium want "C:\\x". Other systems use the path as is.
    static func nativePath(_ path: String) -> String {
        #if os(Windows)
        var p = path
        let chars = Array(p.utf8)
        if chars.count >= 3, chars[0] == UInt8(ascii: "/"), chars[2] == UInt8(ascii: ":"),
           (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(chars[1] & 0xDF) {
            p.removeFirst()
        }
        return p.replacingOccurrences(of: "/", with: "\\")
        #else
        return path
        #endif
    }

    /// An argument for qpdf: absolute paths become native ones, flags stay as they are.
    static func nativeArgument(_ argument: String) -> String {
        argument.hasPrefix("/") ? nativePath(argument) : argument
    }

    public static var version: String { String(cString: qpdf_get_qpdf_version()) }

    /// Number of pages, or why the file can't be read.
    public static func pageCount(_ path: String) throws -> Int {
        var q: qpdf_data? = qpdf_init()
        defer { qpdf_cleanup(&q) }
        qpdf_silence_errors(q)
        qpdf_set_suppress_warnings(q, QPDF_TRUE)
        let status = qpdf_read(q, nativePath(path), "")
        if status & QPDF_ERRORS != 0 || qpdf_has_error(q) != QPDF_FALSE {
            let message = qpdf_has_error(q) != QPDF_FALSE
                ? String(cString: qpdf_get_error_full_text(q, qpdf_get_error(q))) : "unknown error"
            throw classify(message, path: path)
        }
        let n = qpdf_get_num_pages(q)
        guard n >= 0 else { throw PDFToolError.unreadable(path, "no page tree") }
        return Int(n)
    }

    /// Runs qpdf as its command line would, with `arguments` after the program name. Errors
    /// and warnings are captured instead of printed. Exit code 3 (warnings only) succeeds.
    @discardableResult
    public static func run(_ arguments: [String]) throws -> [String] {
        final class Messages { var text = "" }
        let messages = Messages()
        let unmanaged = Unmanaged.passRetained(messages)
        defer { unmanaged.release() }
        let collect: qpdf_log_fn_t = { data, length, context in
            guard let data, let context else { return 0 }
            let box = Unmanaged<Messages>.fromOpaque(context).takeUnretainedValue()
            box.text += String(decoding: UnsafeRawBufferPointer(start: data, count: length), as: UTF8.self)
            return 0
        }
        var logger: qpdflogger_handle? = qpdflogger_create()
        defer { qpdflogger_cleanup(&logger) }
        qpdflogger_set_info(logger, qpdf_log_dest_discard, nil, nil)
        qpdflogger_set_warn(logger, qpdf_log_dest_custom, collect, unmanaged.toOpaque())
        qpdflogger_set_error(logger, qpdf_log_dest_custom, collect, unmanaged.toOpaque())

        var job: qpdfjob_handle? = qpdfjob_init()
        defer { qpdfjob_cleanup(&job) }
        qpdfjob_set_logger(job, logger)

        let argv = (["qpdf"] + arguments.map(nativeArgument)).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        var pointers: [UnsafePointer<CChar>?] = argv.map { UnsafePointer($0) } + [nil]
        let initialized = pointers.withUnsafeMutableBufferPointer { qpdfjob_initialize_from_argv(job, $0.baseAddress) }
        guard initialized == 0 else { throw PDFToolError.failed(clean(messages.text)) }
        let code = qpdfjob_run(job)
        let lines = messages.text.split(whereSeparator: \.isNewline).map(String.init)
        guard code == 0 || code == 3 else { throw PDFToolError.failed(clean(messages.text)) }
        return lines
    }

    static func clean(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "unknown error" : String(t.prefix(300))
    }

    static func classify(_ message: String, path: String) -> PDFToolError {
        if message.localizedCaseInsensitiveContains("password") { return .passwordProtected(path) }
        if message.localizedCaseInsensitiveContains("not a PDF") || message.localizedCaseInsensitiveContains("can't find PDF header") {
            return .notPDF(path)
        }
        return .unreadable(path, clean(message))
    }
}

/// Page ranges as people write them: `1-3,5`, `2-z` (z is the last page), `4`. Validated and
/// expanded here so previews can count pages and nothing odd reaches qpdf.
public struct PageRange: Sendable, Hashable {
    public let spec: String
    public let pages: [Int]

    public init(_ spec: String, pageCount: Int) throws {
        let trimmed = spec.replacingOccurrences(of: " ", with: "").lowercased()
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "," || $0 == "z" }) else {
            throw PDFToolError.invalidPages(spec)
        }
        func page(_ s: Substring) throws -> Int {
            if s == "z" { return pageCount }
            guard let n = Int(s), n >= 1 else { throw PDFToolError.invalidPages(spec) }
            guard n <= pageCount else { throw PDFToolError.pageOutOfRange(spec, pageCount) }
            return n
        }
        var result: [Int] = []
        for part in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false)
            switch ends.count {
            case 1: result.append(try page(ends[0]))
            case 2:
                let a = try page(ends[0]), b = try page(ends[1])
                result += a <= b ? Array(a...b) : Array((b...a).reversed())
            default: throw PDFToolError.invalidPages(spec)
            }
        }
        self.spec = trimmed
        self.pages = result
    }
}
