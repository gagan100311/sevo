import Foundation
import OpCore

/// The sources a result card lists under an answer: files that searches and reads in the task
/// returned. Files the answer names come first; with none named, the files that were read, then
/// the top search results. Shared by the Mac and Windows result cards.
public enum KnowledgeCitations {
    public struct Source: Sendable, Hashable {
        /// As the tool returned it: absolute for indexed folders, relative for the task folder.
        public var path: String
        public var page: Int?
        public var lines: String?
        public var name: String { (path as NSString).lastPathComponent }

        /// "report.pdf, page 4" / "notes.md, lines 120-160" / "notes.md".
        public var label: String {
            if let page { return "\(name), page \(page)" }
            if let lines { return "\(name), lines \(lines)" }
            return name
        }
    }

    public static let limit = 5
    static let readTools: Set<String> = ["file.readText", "pdf.readText"]

    /// `steps`: tool id and output of each step that ran, in order.
    public static func sources(steps: [(tool: String, output: JSONValue?)], answer: String?) -> [Source] {
        var read: [Source] = []
        var found: [Source] = []
        for step in steps {
            guard case .object(let o)? = step.output else { continue }
            if readTools.contains(step.tool), case .string(let path)? = o["path"] {
                read.append(Source(path: path))
            } else if step.tool == "knowledge.search", case .array(let results)? = o["results"] {
                for case .object(let r) in results {
                    guard case .string(let path)? = r["path"] else { continue }
                    var page: Int?
                    if case .number(let n)? = r["page"] { page = Int(n) }
                    var lines: String?
                    if case .string(let l)? = r["lines"] { lines = l }
                    found.append(Source(path: path, page: page, lines: lines))
                }
            }
        }
        let all = read + found
        let named = Set(AnswerGrounding.fileNames(in: answer ?? ""))
        var ordered = all.filter { named.contains($0.name.lowercased()) }
        if ordered.isEmpty { ordered = read.isEmpty ? Array(found.prefix(3)) : read }
        var seen = Set<String>()
        var out: [Source] = []
        for s in ordered where seen.insert(s.label).inserted {
            out.append(s)
            if out.count == limit { break }
        }
        return out
    }
}
