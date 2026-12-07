import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Text extraction with PDFium (prebuilt by the pdfium-binaries project), loaded at run time
/// from the app bundle or next to the executable. Nothing links against it, so the package
/// builds everywhere; `scripts/fetch_pdfium.py` downloads the pinned build for tests and apps.
/// PDFium is not thread-safe: every call holds one process-wide lock.
public final class PDFium: @unchecked Sendable {
    public enum LoadError: Error, Equatable, CustomStringConvertible {
        case notFound([String])
        case missingSymbol(String)
        public var description: String {
            switch self {
            case .notFound(let tried): return "PDFium is not installed (looked in \(tried.joined(separator: ", ")))"
            case .missingSymbol(let s): return "The PDFium library has no \(s)"
            }
        }
    }

    typealias InitLibrary = @convention(c) () -> Void
    typealias LoadDocument = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> OpaquePointer?
    typealias CloseDocument = @convention(c) (OpaquePointer?) -> Void
    typealias GetPageCount = @convention(c) (OpaquePointer?) -> Int32
    typealias LoadPage = @convention(c) (OpaquePointer?, Int32) -> OpaquePointer?
    typealias ClosePage = @convention(c) (OpaquePointer?) -> Void
    typealias GetLastError = @convention(c) () -> UInt
    typealias TextLoadPage = @convention(c) (OpaquePointer?) -> OpaquePointer?
    typealias TextClosePage = @convention(c) (OpaquePointer?) -> Void
    typealias TextCountChars = @convention(c) (OpaquePointer?) -> Int32
    typealias TextGetText = @convention(c) (OpaquePointer?, Int32, Int32, UnsafeMutablePointer<UInt16>?) -> Int32

    let loadDocument: LoadDocument
    let closeDocument: CloseDocument
    let getPageCount: GetPageCount
    let loadPage: LoadPage
    let closePage: ClosePage
    let getLastError: GetLastError
    let textLoadPage: TextLoadPage
    let textClosePage: TextClosePage
    let textCountChars: TextCountChars
    let textGetText: TextGetText
    public let path: String
    private let lock = NSLock()

    /// File name of the library on this platform.
    public static var libraryName: String {
        #if os(Windows)
        return "pdfium.dll"
        #elseif canImport(Darwin)
        return "libpdfium.dylib"
        #else
        return "libpdfium.so"
        #endif
    }

    /// Where to look, in order: `OP_PDFIUM_PATH`, the app bundle's Frameworks folder, next to
    /// the executable, then `vendor/pdfium/<platform>` under the working directory (tests).
    public static func candidatePaths() -> [String] {
        var paths: [String] = []
        if let env = ProcessInfo.processInfo.environment["OP_PDFIUM_PATH"], !env.isEmpty { paths.append(env) }
        if let frameworks = Bundle.main.privateFrameworksPath {
            paths.append((frameworks as NSString).appendingPathComponent(libraryName))
        }
        let exeDir = (CommandLine.arguments.first.map { ($0 as NSString).deletingLastPathComponent }) ?? "."
        paths.append((exeDir as NSString).appendingPathComponent(libraryName))
        let cwd = FileManager.default.currentDirectoryPath
        paths.append((cwd as NSString).appendingPathComponent("vendor/pdfium/\(platformFolder)/\(libraryName)"))
        return paths
    }

    static var platformFolder: String {
        #if os(Windows)
        return "win-x64"
        #elseif os(macOS)
        return "mac-arm64"
        #else
        return "linux-x64"
        #endif
    }

    nonisolated(unsafe) private static var cached: PDFium?
    private static let cacheLock = NSLock()

    /// The process-wide instance, loaded on first use.
    public static func shared() throws -> PDFium {
        try cacheLock.withLock {
            if let cached { return cached }
            let tried = candidatePaths()
            for path in tried where FileManager.default.fileExists(atPath: path) {
                let lib = try PDFium(path: path)
                cached = lib
                return lib
            }
            throw LoadError.notFound(tried)
        }
    }

    init(path: String) throws {
        #if os(Windows)
        guard let handle = path.withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }) else { throw LoadError.notFound([path]) }
        func symbol<T>(_ name: String, _ type: T.Type) throws -> T {
            guard let p = GetProcAddress(handle, name) else { throw LoadError.missingSymbol(name) }
            return unsafeBitCast(p, to: type)
        }
        #else
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { throw LoadError.notFound([path]) }
        func symbol<T>(_ name: String, _ type: T.Type) throws -> T {
            guard let p = dlsym(handle, name) else { throw LoadError.missingSymbol(name) }
            return unsafeBitCast(p, to: type)
        }
        #endif
        let initLibrary = try symbol("FPDF_InitLibrary", InitLibrary.self)
        loadDocument = try symbol("FPDF_LoadDocument", LoadDocument.self)
        closeDocument = try symbol("FPDF_CloseDocument", CloseDocument.self)
        getPageCount = try symbol("FPDF_GetPageCount", GetPageCount.self)
        loadPage = try symbol("FPDF_LoadPage", LoadPage.self)
        closePage = try symbol("FPDF_ClosePage", ClosePage.self)
        getLastError = try symbol("FPDF_GetLastError", GetLastError.self)
        textLoadPage = try symbol("FPDFText_LoadPage", TextLoadPage.self)
        textClosePage = try symbol("FPDFText_ClosePage", TextClosePage.self)
        textCountChars = try symbol("FPDFText_CountChars", TextCountChars.self)
        textGetText = try symbol("FPDFText_GetText", TextGetText.self)
        self.path = path
        initLibrary()
    }

    /// FPDF_ERR_PASSWORD
    static let passwordError: UInt = 4

    /// Text of the given pages (1-based; all when nil), one string per page, stopping once
    /// `limit` characters are collected. Returns the page count too.
    public func text(of file: String, pages: [Int]? = nil, limit: Int = 200_000) throws -> (pageCount: Int, pages: [(number: Int, text: String)], truncated: Bool) {
        try lock.withLock {
            guard let doc = loadDocument(QPDF.nativePath(file), nil) else {
                if getLastError() == Self.passwordError { throw PDFToolError.passwordProtected(file) }
                throw PDFToolError.unreadable(file, "PDFium error \(getLastError())")
            }
            defer { closeDocument(doc) }
            let count = Int(getPageCount(doc))
            var result: [(Int, String)] = []
            var total = 0
            var truncated = false
            for number in pages ?? Array(stride(from: 1, through: count, by: 1)) {
                guard number >= 1, number <= count else { throw PDFToolError.pageOutOfRange(String(number), count) }
                if total >= limit { truncated = true; break }
                guard let page = loadPage(doc, Int32(number - 1)) else { continue }
                defer { closePage(page) }
                guard let textPage = textLoadPage(page) else { continue }
                defer { textClosePage(textPage) }
                let chars = textCountChars(textPage)
                guard chars > 0 else { result.append((number, "")); continue }
                var buffer = [UInt16](repeating: 0, count: Int(chars) + 1)
                let written = textGetText(textPage, 0, chars, &buffer)
                var text = String(decoding: buffer.prefix(max(0, Int(written) - 1)), as: UTF16.self)
                text = text.replacingOccurrences(of: "\r\n", with: "\n")
                if total + text.count > limit {
                    text = String(text.prefix(limit - total))
                    truncated = true
                }
                total += text.count
                result.append((number, text))
            }
            return (count, result, truncated)
        }
    }
}
