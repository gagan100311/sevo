import Foundation

/// Writes small valid PDFs for tests, conformance flows and eval fixtures. Page n shows
/// `texts[n]` in Helvetica, so PDF text readers return it.
public enum SamplePDF {
    /// A PDF with `pages` pages; page n shows "Page n".
    public static func make(pages: Int) -> Data {
        make(texts: (1...max(pages, 1)).map { "Page \($0)" })
    }

    /// A PDF with one page per entry of `texts`.
    public static func make(texts: [String]) -> Data {
        let pages = texts.count
        var objects: [String] = []
        let kids = (0..<pages).map { "\(3 + $0 * 2) 0 R" }.joined(separator: " ")
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(kids)] /Count \(pages) >>")
        for (n, text) in texts.enumerated() {
            let content = "BT /F1 24 Tf 72 720 Td (\(escape(text))) Tj ET"
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents \(4 + n * 2) 0 R /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >>")
            objects.append("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
        }
        var out = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(i + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { out += String(format: "%010d 00000 n \n", o) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }

    /// PDF literal strings: backslash, parentheses escaped; ASCII only (Helvetica, no encoding).
    static func escape(_ text: String) -> String {
        var s = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": s += "\\\\"
            case "(": s += "\\("
            case ")": s += "\\)"
            default: s += scalar.isASCII && scalar.value >= 32 ? String(scalar) : "?"
            }
        }
        return s
    }
}
