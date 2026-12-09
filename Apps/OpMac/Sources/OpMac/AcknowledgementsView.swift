import AppKit
import SwiftUI

/// About and acknowledgements: Sevo's own licence plus THIRD_PARTY_NOTICES.md, which
/// make-app.sh copies into the app bundle. Generated from third_party/components.json.
struct AcknowledgementsView: View {
    private let notices = Acknowledgements.load()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sevo").font(.title2.weight(.semibold))
                Text("Version \(Acknowledgements.version)").foregroundStyle(.secondary)
                Text("Free and open source under the Mozilla Public License 2.0. Built with the open-source software and models listed below, each under its own licence.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            NoticesTextView(text: notices)
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 420)
    }
}

enum Acknowledgements {
    static let fileName = "THIRD_PARTY_NOTICES"

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development build"
    }

    /// The bundled notices; in a development build (`swift run`), the repository copy.
    static func load() -> String {
        if let url = Bundle.main.url(forResource: fileName, withExtension: "md"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return plain(text)
        }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("\(fileName).md")
            if let text = try? String(contentsOf: candidate, encoding: .utf8) { return plain(text) }
            dir.deleteLastPathComponent()
        }
        return "Third-party notices are missing from this build. They are published in THIRD_PARTY_NOTICES.md in the source repository."
    }

    /// Drops Markdown code fences so licence texts read as plain text.
    static func plain(_ markdown: String) -> String {
        markdown.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("```") }
            .joined(separator: "\n")
    }
}

/// Selectable, scrollable monospaced text (NSTextView handles ~40 KB far better than Text).
private struct NoticesTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            view.textContainerInset = NSSize(width: 6, height: 6)
            view.string = text
        }
        scroll.borderType = .bezelBorder
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
