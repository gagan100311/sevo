import CKnowledgeInflate
import Foundation

/// Text of Word, Excel and PowerPoint files (.docx, .xlsx, .pptx), for the index (decision 3 of
/// docs/design/folder-knowledge.md). The zip is read in memory with the vendored zlib and the
/// XML scanned for its text runs; nothing is written to disk and no macro or link is followed.
/// Word text is chunked like a text file; a sheet or a slide is one chunk, with its number in
/// `page` ("page 3" in a citation is sheet 3 or slide 3).
public struct OfficeTextExtractor: ContentExtractor {
    public static let extensions: Set<String> = ["docx", "xlsx", "pptx"]
    /// The file on disk, and any one XML part once inflated (zip-bomb guard).
    public static let fileBytes: Int64 = 100 * 1024 * 1024
    public static let partBytes = 64 * 1024 * 1024

    public init() {}

    public func handles(extension ext: String) -> Bool { Self.extensions.contains(ext) }

    public func extract(path: String, size: Int64) -> Extraction {
        guard size <= Self.fileBytes else { return .nameOnly(reason: "larger than 100 MB") }
        guard let data = FileManager.default.contents(atPath: path) else { return .nameOnly(reason: "could not be read") }
        guard let zip = ZipArchive(data) else {
            // Encrypted Office files are an OLE container, not a zip.
            return .nameOnly(reason: data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) ? "password protected" : "could not be read")
        }
        let chunks: [KnowledgeChunk]
        switch (path as NSString).pathExtension.lowercased() {
        case "docx": chunks = Self.word(zip)
        case "xlsx": chunks = Self.excel(zip)
        case "pptx": chunks = Self.powerPoint(zip)
        default: return .nameOnly(reason: nil)
        }
        return chunks.isEmpty ? .nameOnly(reason: "no text") : .chunks(chunks)
    }

    // MARK: Formats

    static func word(_ zip: ZipArchive) -> [KnowledgeChunk] {
        guard let xml = zip.text("word/document.xml") else { return [] }
        var text = XMLText.runs(xml, textTag: "w:t", breaks: ["w:p": "\n", "w:tab": "\t", "w:br": "\n"])
        // Footnotes, headers and footers carry text people search for too.
        for name in zip.names.filter({ $0.hasPrefix("word/") && ($0.hasPrefix("word/header") || $0.hasPrefix("word/footer")
            || $0 == "word/footnotes.xml") && $0.hasSuffix(".xml") }).sorted() {
            if let part = zip.text(name) { text += "\n" + XMLText.runs(part, textTag: "w:t", breaks: ["w:p": "\n", "w:tab": "\t"]) }
        }
        return TextChunker.chunks(limited(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    static func excel(_ zip: ZipArchive) -> [KnowledgeChunk] {
        let shared: [String] = zip.text("xl/sharedStrings.xml").map { xml in
            XMLText.elements(xml, named: "si").map { XMLText.runs($0, textTag: "t", breaks: [:]) }
        } ?? []
        // Sheet names and files, in workbook order, through the workbook's relationships.
        let targets: [String: String] = zip.text("xl/_rels/workbook.xml.rels").map { rels in
            Dictionary(XMLText.tags(rels, named: "Relationship").compactMap { a in
                a["Id"].flatMap { id in a["Target"].map { (id, $0) } }
            }, uniquingKeysWith: { a, _ in a })
        } ?? [:]
        var sheets: [(name: String, part: String)] = []
        if let workbook = zip.text("xl/workbook.xml") {
            for a in XMLText.tags(workbook, named: "sheet") {
                guard let name = a["name"], let id = a["r:id"], let target = targets[id] else { continue }
                let part = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
                sheets.append((name, part))
            }
        }
        if sheets.isEmpty {
            sheets = zip.names.filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .enumerated().map { ("Sheet\($0.offset + 1)", $0.element) }
        }
        var chunks: [KnowledgeChunk] = []
        var budget = KnowledgeLimits.charactersPerFile
        for (n, sheet) in sheets.enumerated() {
            guard budget > 0, let xml = zip.text(sheet.part) else { continue }
            var lines: [String] = []
            for row in XMLText.elements(xml, named: "row") {
                var cells: [String] = []
                for cell in XMLText.elementsWithAttributes(row, named: "c") {
                    let type = cell.attributes["t"]
                    let value: String
                    switch type {
                    case "s":
                        let v = XMLText.elements(cell.body, named: "v").first.map(XMLText.decode) ?? ""
                        value = Int(v.trimmingCharacters(in: .whitespaces)).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? ""
                    case "inlineStr":
                        value = XMLText.runs(cell.body, textTag: "t", breaks: [:])
                    default:
                        value = XMLText.elements(cell.body, named: "v").first.map(XMLText.decode) ?? ""
                    }
                    if !value.isEmpty { cells.append(value) }
                }
                if !cells.isEmpty { lines.append(cells.joined(separator: "\t")) }
            }
            guard !lines.isEmpty else { continue }
            var text = "Sheet: \(sheet.name)\n" + lines.joined(separator: "\n")
            if text.count > budget { text = String(text.prefix(budget)) }
            budget -= text.count
            chunks.append(KnowledgeChunk(text: text, page: n + 1))
        }
        return chunks
    }

    static func powerPoint(_ zip: ZipArchive) -> [KnowledgeChunk] {
        let slides = zip.names.filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
            .compactMap { name -> (Int, String)? in
                let digits = name.dropFirst("ppt/slides/slide".count).dropLast(4)
                return Int(digits).map { ($0, name) }
            }
            .sorted { $0.0 < $1.0 }
        var chunks: [KnowledgeChunk] = []
        var budget = KnowledgeLimits.charactersPerFile
        for (number, name) in slides {
            guard budget > 0, let xml = zip.text(name) else { continue }
            var text = XMLText.runs(xml, textTag: "a:t", breaks: ["a:p": "\n", "a:br": "\n"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Speaker notes for this slide, when present.
            if let notes = zip.text("ppt/notesSlides/notesSlide\(number).xml") {
                let n = XMLText.runs(notes, textTag: "a:t", breaks: ["a:p": "\n"]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty { text += "\nNotes: " + n }
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if text.count > budget { text = String(text.prefix(budget)) }
            budget -= text.count
            chunks.append(KnowledgeChunk(text: text, page: number))
        }
        return chunks
    }

    static func limited(_ text: String) -> String {
        text.count > KnowledgeLimits.charactersPerFile ? String(text.prefix(KnowledgeLimits.charactersPerFile)) : text
    }
}

/// A zip read from memory: the central directory, and stored or deflated entries.
struct ZipArchive {
    struct Entry {
        var method: UInt16
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    let data: [UInt8]
    private(set) var entries: [String: Entry] = [:]
    var names: [String] { Array(entries.keys) }

    init?(_ data: Data) {
        self.data = [UInt8](data)
        let bytes = self.data
        guard bytes.count >= 22 else { return nil }
        // End of central directory: the last "PK\5\6" within the final 64 KiB + 22 bytes.
        var eocd = -1
        var i = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 65_535)
        while i >= floor {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return nil }
        let count = Int(Self.u16(bytes, eocd + 10))
        var p = Int(Self.u32(bytes, eocd + 16))
        guard p < bytes.count else { return nil }  // ZIP64 Office files are not expected below 100 MB
        for _ in 0..<count {
            guard p + 46 <= bytes.count, Self.u32(bytes, p) == 0x0201_4B50 else { return nil }
            let flags = Self.u16(bytes, p + 8)
            let method = Self.u16(bytes, p + 10)
            let compressed = Int(Self.u32(bytes, p + 20))
            let uncompressed = Int(Self.u32(bytes, p + 24))
            let nameLength = Int(Self.u16(bytes, p + 28))
            let extraLength = Int(Self.u16(bytes, p + 30))
            let commentLength = Int(Self.u16(bytes, p + 32))
            let offset = Int(Self.u32(bytes, p + 42))
            guard p + 46 + nameLength <= bytes.count else { return nil }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            if flags & 1 == 0 {  // encrypted entries are left out
                entries[name] = Entry(method: method, compressedSize: compressed, uncompressedSize: uncompressed,
                                      localHeaderOffset: offset)
            }
            p += 46 + nameLength + extraLength + commentLength
        }
    }

    /// The entry's bytes as UTF-8 text, nil when missing, too large or unreadable.
    func text(_ name: String) -> String? {
        guard let bytes = self.bytes(name) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    func bytes(_ name: String) -> [UInt8]? {
        guard let e = entries[name] else { return nil }
        let h = e.localHeaderOffset
        guard h + 30 <= data.count, Self.u32(data, h) == 0x0403_4B50 else { return nil }
        let start = h + 30 + Int(Self.u16(data, h + 26)) + Int(Self.u16(data, h + 28))
        guard start <= data.count, e.compressedSize <= data.count - start else { return nil }
        let input = data[start..<(start + e.compressedSize)]
        switch e.method {
        case 0:
            return e.compressedSize <= OfficeTextExtractor.partBytes ? Array(input) : nil
        case 8:
            // The declared size can lie: one byte of room past it (and past partBytes) shows when
            // the data inflates further, and that part is not read.
            guard e.uncompressedSize <= OfficeTextExtractor.partBytes else { return nil }
            let capacity = e.uncompressedSize + 1
            var output = [UInt8](repeating: 0, count: capacity)
            var written = 0
            let status = input.withUnsafeBufferPointer { inBuf in
                output.withUnsafeMutableBufferPointer { outBuf in
                    knowledge_inflate_raw(inBuf.baseAddress, inBuf.count, outBuf.baseAddress, outBuf.count, &written)
                }
            }
            guard status == 0, written == e.uncompressedSize else { return nil }
            return Array(output.prefix(written))
        default:
            return nil
        }
    }

    static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}

/// Just enough XML scanning for Office text: no DTDs or entities beyond the five standard ones
/// and character references, so nothing external is ever loaded.
enum XMLText {
    /// Text inside every `<textTag>`, with `breaks` written at each closing (or empty) tag named.
    static func runs(_ xml: String, textTag: String, breaks: [String: String]) -> String {
        var out = ""
        var inText = false
        scan(xml) { token in
            switch token {
            case .open(let name, _, let selfClosing):
                if name == textTag, !selfClosing { inText = true }
                if selfClosing, let b = breaks[name] { out += b }
            case .close(let name):
                if name == textTag { inText = false }
                if let b = breaks[name] { out += b }
            case .text(let t):
                if inText { out += decode(t) }
            }
        }
        return out
    }

    /// The inner XML of each `<name>…</name>` (not nested in itself).
    static func elements(_ xml: String, named name: String) -> [String] {
        elementsWithAttributes(xml, named: name).map(\.body)
    }

    static func elementsWithAttributes(_ xml: String, named name: String) -> [(attributes: [String: String], body: String)] {
        var out: [(attributes: [String: String], body: String)] = []
        var cursor = xml.startIndex
        let openPrefix = "<" + name
        while let r = xml.range(of: openPrefix, range: cursor..<xml.endIndex) {
            // The tag name must end here (so "<c" does not match "<col").
            guard r.upperBound < xml.endIndex else { break }
            let next = xml[r.upperBound]
            guard next == ">" || next == "/" || next == " " || next == "\t" || next == "\n" || next == "\r" else {
                cursor = r.upperBound
                continue
            }
            guard let tagEnd = xml.range(of: ">", range: r.upperBound..<xml.endIndex) else { break }
            let tag = xml[r.upperBound..<tagEnd.lowerBound]
            let attributes = parseAttributes(String(tag))
            if tag.hasSuffix("/") {
                out.append((attributes, ""))
                cursor = tagEnd.upperBound
                continue
            }
            guard let close = xml.range(of: "</" + name + ">", range: tagEnd.upperBound..<xml.endIndex) else { break }
            out.append((attributes, String(xml[tagEnd.upperBound..<close.lowerBound])))
            cursor = close.upperBound
        }
        return out
    }

    /// The attributes of each `<name …>` tag.
    static func tags(_ xml: String, named name: String) -> [[String: String]] {
        var out: [[String: String]] = []
        scan(xml) { token in
            if case .open(let n, let attributes, _) = token, n == name { out.append(attributes) }
        }
        return out
    }

    enum Token {
        case open(String, [String: String], selfClosing: Bool)
        case close(String)
        case text(Substring)
    }

    static func scan(_ xml: String, _ visit: (Token) -> Void) {
        var i = xml.startIndex
        while i < xml.endIndex {
            guard let lt = xml[i...].firstIndex(of: "<") else {
                visit(.text(xml[i...]))
                break
            }
            if lt > i { visit(.text(xml[i..<lt])) }
            // Comments, processing instructions, CDATA and declarations.
            if xml[lt...].hasPrefix("<!--") {
                i = xml.range(of: "-->", range: lt..<xml.endIndex)?.upperBound ?? xml.endIndex
                continue
            }
            if xml[lt...].hasPrefix("<![CDATA[") {
                let start = xml.index(lt, offsetBy: 9)
                let end = xml.range(of: "]]>", range: start..<xml.endIndex)
                // CDATA is literal text: escape it so decode() leaves it as it was.
                let raw = String(xml[start..<(end?.lowerBound ?? xml.endIndex)])
                visit(.text(Substring(raw.replacingOccurrences(of: "&", with: "&amp;"))))
                i = end?.upperBound ?? xml.endIndex
                continue
            }
            guard let gt = xml[lt...].firstIndex(of: ">") else { break }
            let inner = xml[xml.index(after: lt)..<gt]
            i = xml.index(after: gt)
            guard let first = inner.first, first != "?", first != "!" else { continue }
            if first == "/" {
                visit(.close(String(inner.dropFirst()).trimmingCharacters(in: .whitespaces)))
                continue
            }
            let selfClosing = inner.hasSuffix("/")
            let body = selfClosing ? inner.dropLast() : inner
            let name = body.prefix { !$0.isWhitespace }
            visit(.open(String(name), parseAttributes(String(body.dropFirst(name.count))), selfClosing: selfClosing))
        }
    }

    static func parseAttributes(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        var rest = Substring(s)
        while let eq = rest.firstIndex(of: "=") {
            let key = rest[..<eq].trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
            var after = rest[rest.index(after: eq)...].drop { $0.isWhitespace }
            guard let quote = after.first, quote == "\"" || quote == "'" else { break }
            after = after.dropFirst()
            guard let end = after.firstIndex(of: quote) else { break }
            out[key] = decode(after[..<end])
            rest = after[after.index(after: end)...]
        }
        return out
    }

    /// The five standard entities and numeric character references.
    static func decode<S: StringProtocol>(_ s: S) -> String {
        guard s.contains("&") else { return String(s) }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            guard c == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") else {
                out.append(c)
                i = s.index(after: i)
                continue
            }
            let entity = s[s.index(after: i)..<semi]
            var replacement: String?
            switch entity {
            case "amp": replacement = "&"
            case "lt": replacement = "<"
            case "gt": replacement = ">"
            case "quot": replacement = "\""
            case "apos": replacement = "'"
            default:
                if entity.hasPrefix("#x") || entity.hasPrefix("#X"), let v = UInt32(entity.dropFirst(2), radix: 16) {
                    replacement = Unicode.Scalar(v).map { String(Character($0)) }
                } else if entity.hasPrefix("#"), let v = UInt32(entity.dropFirst()) {
                    replacement = Unicode.Scalar(v).map { String(Character($0)) }
                }
            }
            if let replacement {
                out += replacement
                i = s.index(after: semi)
            } else {
                out.append(c)
                i = s.index(after: i)
            }
        }
        return out
    }
}
