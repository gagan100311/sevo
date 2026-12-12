import AppKit
import Foundation

/// Requests the Quick Panel answers on its own, before the model: the clock, opening an app,
/// and live information Sevo has no source for. Each answer is one plain line.
enum QuickActions {
    static func answer(_ request: String, now: Date = Date()) -> String? {
        let text = request.lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        if isTimeQuestion(text) {
            let f = DateFormatter()
            f.dateStyle = .full
            f.timeStyle = .short
            return "It's \(f.string(from: now))."
        }
        if let name = appName(text) {
            guard let url = appURL(named: name) else { return nil }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return "Opened \(url.deletingPathExtension().lastPathComponent)."
        }
        if live.contains(where: { text.contains($0) }) {
            return "Sevo can't check live information like weather, news or prices: it has no source for them on this Mac."
        }
        return nil
    }

    static let live = ["weather", "temperature outside", "forecast", "news", "stock price", "share price", "live score"]

    static func isTimeQuestion(_ text: String) -> Bool {
        ["what time is it", "what's the time", "whats the time", "what is the time", "time now", "current time",
         "tell me the time"].contains { text.contains($0) }
    }

    /// "open calendar", "launch the calendar app", "start safari".
    static func appName(_ text: String) -> String? {
        for verb in ["open ", "launch ", "start "] where text.hasPrefix(verb) {
            var name = String(text.dropFirst(verb.count))
            if name.hasPrefix("the ") { name.removeFirst(4) }
            if name.hasSuffix(" app") { name.removeLast(4) }
            name = name.trimmingCharacters(in: .whitespaces)
            // A file or folder ("open report.pdf", "open my documents folder") is a task, not an app.
            guard !name.isEmpty, !name.contains("."), !name.contains("/"), !name.contains("folder"), !name.contains("file") else { return nil }
            return name
        }
        return nil
    }

    static func appURL(named name: String) -> URL? {
        let fm = FileManager.default
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                    (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            if let hit = items.first(where: { $0.lowercased() == name + ".app" }) {
                return URL(fileURLWithPath: dir).appendingPathComponent(hit)
            }
        }
        return nil
    }
}
