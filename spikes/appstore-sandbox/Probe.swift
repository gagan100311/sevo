// M0 App Store feasibility probe. Built twice by build.sh: once sandboxed (as the
// App Store edition would be) and once unsandboxed (as the Direct edition), then
// both results are compared. Prints one JSON object to stdout.
import AppKit
import ApplicationServices
import Foundation
import ServiceManagement
#if canImport(FoundationModels)
import FoundationModels
#endif

struct Probe: Encodable {
    var name: String
    var ok: Bool
    var detail: String
}

var results: [Probe] = []
func record(_ name: String, _ ok: Bool, _ detail: String) { results.append(Probe(name: name, ok: ok, detail: detail)) }

let env = ProcessInfo.processInfo.environment
let sandboxed = env["APP_SANDBOX_CONTAINER_ID"] != nil
record("sandboxed", sandboxed, env["APP_SANDBOX_CONTAINER_ID"] ?? "not sandboxed")
record("macOSVersion", true, ProcessInfo.processInfo.operatingSystemVersionString)

// 1. Accessibility (app and window automation)
let trusted = AXIsProcessTrusted()
var axDetail = "AXIsProcessTrusted=\(trusted)"
if let front = NSWorkspace.shared.frontmostApplication {
    let app = AXUIElementCreateApplication(front.processIdentifier)
    var value: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
    axDetail += "; read focused window of \(front.localizedName ?? "?"): AXError \(err.rawValue)"
    record("accessibility", trusted && err == .success, axDetail)
} else {
    record("accessibility", false, axDetail + "; no frontmost app")
}

// 2. Event posting (auto-paste)
let canPost = CGPreflightPostEventAccess()
record("eventPosting", canPost, "CGPreflightPostEventAccess=\(canPost)")
let canListen = CGPreflightListenEventAccess()
record("eventListening", canListen, "CGPreflightListenEventAccess=\(canListen)")

// 3. Background work and login items
let status = SMAppService.mainApp.status
record("loginItemStatus", true, "SMAppService.mainApp.status=\(status.rawValue) (0 notRegistered, 1 enabled, 2 requiresApproval, 3 notFound)")
let scheduler = NSBackgroundActivityScheduler(identifier: "dev.op.probe.bg")
scheduler.interval = 60
scheduler.tolerance = 10
record("backgroundScheduler", true, "NSBackgroundActivityScheduler created; firing needs the app to stay alive (checked manually)")

// 4. Clipboard read
let pb = NSPasteboard.general
let types = pb.types?.map(\.rawValue) ?? []
record("clipboardRead", true, "changeCount=\(pb.changeCount); types=\(types.prefix(5).joined(separator: ","))")

// 5. File access outside user-selected folders
let docs = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Documents")
let realDocs = URL(fileURLWithPath: NSHomeDirectoryForUser(NSUserName()) ?? "/Users/\(NSUserName())").appendingPathComponent("Documents")
do {
    let items = try FileManager.default.contentsOfDirectory(atPath: realDocs.path)
    // In the sandbox the home path resolves to the app container, which is not the user's Documents.
    let reachedRealFolder = !realDocs.path.contains("/Library/Containers/")
    record("readDocumentsWithoutPicker", reachedRealFolder, "listed \(items.count) items in \(realDocs.path)")
} catch {
    record("readDocumentsWithoutPicker", false, "\(realDocs.path): \(error.localizedDescription)")
}
record("homeDirectoryAsSeen", true, docs.path)

// 6. Model download into the app's own storage
let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("OpProbe", isDirectory: true)
try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
let url = URL(string: env["PROBE_DOWNLOAD_URL"] ?? "https://huggingface.co/Qwen/Qwen3-0.6B/resolve/main/config.json")!
let sem = DispatchSemaphore(value: 0)
let task = URLSession.shared.downloadTask(with: url) { file, response, error in
    defer { sem.signal() }
    if let file {
        let dest = support.appendingPathComponent("download-test.json")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: file, to: dest)
            let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? -1
            record("modelDownload", true, "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0); \(size) bytes to \(dest.path)")
        } catch {
            record("modelDownload", false, "move failed: \(error.localizedDescription)")
        }
    } else {
        record("modelDownload", false, error?.localizedDescription ?? "no file")
    }
}
task.resume()
_ = sem.wait(timeout: .now() + 30)

// 7. Apple Foundation Models (candidate provider)
#if canImport(FoundationModels)
switch SystemLanguageModel.default.availability {
case .available: record("foundationModels", true, "available")
case .unavailable(let reason): record("foundationModels", false, "unavailable: \(reason)")
}
#else
record("foundationModels", false, "framework not in SDK")
#endif

// 8. Optional: security-scoped folder access via the open panel (needs a person)
if CommandLine.arguments.contains("--interactive") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.activate()
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.message = "Probe: pick any folder to test user-selected folder access"
    if panel.runModal() == .OK, let folder = panel.url {
        do {
            let bookmark = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            var stale = false
            let resolved = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
            let started = resolved.startAccessingSecurityScopedResource()
            defer { if started { resolved.stopAccessingSecurityScopedResource() } }
            let count = try FileManager.default.contentsOfDirectory(atPath: resolved.path).count
            let probe = resolved.appendingPathComponent(".op-probe-write-test")
            try Data("ok".utf8).write(to: probe)
            try FileManager.default.trashItem(at: probe, resultingItemURL: nil)
            record("userSelectedFolder", true, "bookmark ok; listed \(count) items; wrote and trashed a test file")
        } catch {
            record("userSelectedFolder", false, error.localizedDescription)
        }
    } else {
        record("userSelectedFolder", false, "panel cancelled")
    }
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(["probes": results]), as: UTF8.self))
