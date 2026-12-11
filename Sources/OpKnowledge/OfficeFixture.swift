import CKnowledgeInflate
import Foundation

/// Builds small, valid .docx, .xlsx and .pptx files in memory, for tests and the knowledge
/// fixture. Only the parts the extractor reads, plus the content types Office needs to open them.
public enum OfficeFixture {
    public static func docx(paragraphs: [String]) -> Data {
        let body = paragraphs.map { "<w:p><w:r><w:t xml:space=\"preserve\">\(escape($0))</w:t></w:r></w:p>" }.joined()
        return zip([
            ("[Content_Types].xml", types(["/word/document.xml": "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"])),
            ("_rels/.rels", rels([("officeDocument", "word/document.xml")])),
            ("word/document.xml", #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>"# + body + "</w:body></w:document>"),
        ])
    }

    /// `sheets`: name and rows of cells. Text cells go through shared strings; numbers stay numbers.
    public static func xlsx(sheets: [(name: String, rows: [[String]])]) -> Data {
        var shared: [String] = []
        var parts: [(String, String)] = []
        var sheetTags = ""
        var relTags = ""
        var overrides: [String: String] = ["/xl/workbook.xml": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml",
                                           "/xl/sharedStrings.xml": "application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"]
        for (n, sheet) in sheets.enumerated() {
            var rowsXML = ""
            for (r, row) in sheet.rows.enumerated() {
                var cells = ""
                for (c, value) in row.enumerated() {
                    let ref = String(UnicodeScalar(UInt8(65 + c % 26))) + "\(r + 1)"
                    if Double(value) != nil {
                        cells += "<c r=\"\(ref)\"><v>\(value)</v></c>"
                    } else {
                        cells += "<c r=\"\(ref)\" t=\"s\"><v>\(shared.count)</v></c>"
                        shared.append(value)
                    }
                }
                rowsXML += "<row r=\"\(r + 1)\">\(cells)</row>"
            }
            parts.append(("xl/worksheets/sheet\(n + 1).xml", #"<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>"# + rowsXML + "</sheetData></worksheet>"))
            sheetTags += "<sheet name=\"\(escape(sheet.name))\" sheetId=\"\(n + 1)\" r:id=\"rId\(n + 1)\"/>"
            relTags += "<Relationship Id=\"rId\(n + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(n + 1).xml\"/>"
            overrides["/xl/worksheets/sheet\(n + 1).xml"] = "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
        }
        let sst = shared.map { "<si><t>\(escape($0))</t></si>" }.joined()
        return zip([
            ("[Content_Types].xml", types(overrides)),
            ("_rels/.rels", rels([("officeDocument", "xl/workbook.xml")])),
            ("xl/workbook.xml", #"<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>"# + sheetTags + "</sheets></workbook>"),
            ("xl/_rels/workbook.xml.rels", #"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"# + relTags + "</Relationships>"),
            ("xl/sharedStrings.xml", #"<?xml version="1.0" encoding="UTF-8"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\#(shared.count)" uniqueCount="\#(shared.count)">"# + sst + "</sst>"),
        ] + parts)
    }

    /// `slides`: the text lines of each slide, and optional speaker notes.
    public static func pptx(slides: [(lines: [String], notes: String?)]) -> Data {
        var parts: [(String, String)] = []
        var overrides: [String: String] = ["/ppt/presentation.xml": "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"]
        for (n, slide) in slides.enumerated() {
            let paras = slide.lines.map { "<a:p><a:r><a:t>\(escape($0))</a:t></a:r></a:p>" }.joined()
            parts.append(("ppt/slides/slide\(n + 1).xml", #"<?xml version="1.0" encoding="UTF-8"?><p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:sp><p:txBody>"# + paras + "</p:txBody></p:sp></p:spTree></p:cSld></p:sld>"))
            overrides["/ppt/slides/slide\(n + 1).xml"] = "application/vnd.openxmlformats-officedocument.presentationml.slide+xml"
            if let notes = slide.notes {
                parts.append(("ppt/notesSlides/notesSlide\(n + 1).xml", #"<?xml version="1.0" encoding="UTF-8"?><p:notes xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>"# + escape(notes) + "</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:notes>"))
            }
        }
        return zip([
            ("[Content_Types].xml", types(overrides)),
            ("_rels/.rels", rels([("officeDocument", "ppt/presentation.xml")])),
            ("ppt/presentation.xml", #"<?xml version="1.0" encoding="UTF-8"?><p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"/>"#),
        ] + parts)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func types(_ overrides: [String: String]) -> String {
        #"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>"#
            + overrides.sorted { $0.key < $1.key }.map { "<Override PartName=\"\($0.key)\" ContentType=\"\($0.value)\"/>" }.joined() + "</Types>"
    }

    static func rels(_ items: [(String, String)]) -> String {
        #"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#
            + items.enumerated().map { "<Relationship Id=\"rId\($0.offset + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/\($0.element.0)\" Target=\"\($0.element.1)\"/>" }.joined()
            + "</Relationships>"
    }

    /// A zip with each entry deflated (method 8), or stored when `store` is true.
    public static func zip(_ entries: [(String, String)], store: Bool = false) -> Data {
        var out = [UInt8]()
        var central = [UInt8]()
        for (name, text) in entries {
            let raw = Array(text.utf8)
            var body = raw
            var method: UInt16 = 0
            if !store {
                var buffer = [UInt8](repeating: 0, count: raw.count + 1024)
                let n = raw.withUnsafeBufferPointer { i in
                    buffer.withUnsafeMutableBufferPointer { o in knowledge_deflate_raw(i.baseAddress, i.count, o.baseAddress, o.count) }
                }
                if n > 0 { body = Array(buffer.prefix(n)); method = 8 }
            }
            let crc = crc32(raw)
            let nameBytes = Array(name.utf8)
            let offset = UInt32(out.count)
            out += le32(0x0403_4B50) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0x21)
            out += le32(crc) + le32(UInt32(body.count)) + le32(UInt32(raw.count)) + le16(UInt16(nameBytes.count)) + le16(0)
            out += nameBytes + body
            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0x21)
            central += le32(crc) + le32(UInt32(body.count)) + le32(UInt32(raw.count)) + le16(UInt16(nameBytes.count))
            central += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + nameBytes
        }
        let centralOffset = UInt32(out.count)
        out += central
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(UInt16(entries.count)) + le16(UInt16(entries.count))
        out += le32(UInt32(central.count)) + le32(centralOffset) + le16(0)
        return Data(out)
    }

    static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
