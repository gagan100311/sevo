import AppKit
import SwiftUI

@main
struct OpMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Sevo", systemImage: "checkmark.shield") {
            MenuContent(model: AppModel.shared)
        }
        Window("Task Workspace", id: "workspace") {
            WorkspaceView(model: AppModel.shared)
        }
        .defaultSize(width: 720, height: 480)
        Window("Network Activity", id: "network") {
            NetworkActivityView(center: NetworkCenter.shared)
        }
        .defaultSize(width: 960, height: 480)
        Window("About Sevo", id: "acknowledgements") {
            AcknowledgementsView()
        }
        .defaultSize(width: 640, height: 560)
        Settings {
            SettingsView(model: AppModel.shared)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Packaging check (RuntimeCheck.swift): runs before anything else starts, then quits.
        if CommandLine.arguments.contains("--check-runtimes") { RuntimeCheck.checkAndExit() }
        NSApp.setActivationPolicy(.accessory)
        MainActor.assumeIsolated {
            let model = AppModel.shared
            model.start()
            UpdateController.shared.start()
            QuickPanelController.shared.prepare(model: model)
            FirstRunController.shared.showIfNeeded()
            VoiceCenter.shared.start()
            // Tap: open or close the panel. Hold: talk (VoiceCenter decides which).
            HotKey.shared.register(onPress: { VoiceCenter.shared.shortcutDown() },
                                   onRelease: { VoiceCenter.shared.shortcutUp() })
            if let index = CommandLine.arguments.firstIndex(of: "--download-model"),
               let id = CommandLine.arguments.dropFirst(index + 1).first {
                NetworkCenter.shared.downloadForTesting(id)
            }
            if let index = CommandLine.arguments.firstIndex(of: "--infer"),
               let id = CommandLine.arguments.dropFirst(index + 1).first {
                RuntimeCheck.inferAndExit(modelID: id)
            }
            if let index = CommandLine.arguments.firstIndex(of: "--web-search"),
               let question = CommandLine.arguments.dropFirst(index + 1).first {
                WebLookupCenter.shared.searchForTesting(question)
            }
            if let index = CommandLine.arguments.firstIndex(of: "--measure-open") {
                let runs = CommandLine.arguments.dropFirst(index + 1).first.flatMap(Int.init) ?? 20
                LatencyBenchmark.run(runs: runs)
            }
        }
    }
}

struct MenuContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var network = NetworkCenter.shared
    @ObservedObject var updates = UpdateController.shared
    @ObservedObject var tasks = TaskCenter.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Open Quick Panel  ⌥Space") { QuickPanelController.shared.toggle(trigger: .menu) }
        Button("Set Up Sevo…") { FirstRunController.shared.show() }
        if tasks.hasRun {
            Button("Last Task") { tasks.showWindow() }
        }
        Button("Task Workspace") {
            openWindow(id: "workspace")
            Foreground.activate()
        }
        Button("Network Activity") {
            openWindow(id: "network")
            Foreground.activate()
        }
        Button("Recovery…") { RecoveryCenter.shared.show() }
        Toggle("Offline", isOn: Binding(get: { network.offline }, set: { network.setOffline($0) }))
        // SettingsLink does nothing from a menu bar extra in an accessory app: the app is
        // never activated, so the Settings scene doesn't come forward. Activate, open, and
        // bring the window to the front once it exists.
        Button("Settings…") { SettingsOpener.open(openSettings) }
            .keyboardShortcut(",")
        if updates.isAvailable {
            Button("Check for Updates…") { updates.checkForUpdates() }
        }
        Button("About and Acknowledgements") {
            openWindow(id: "acknowledgements")
            Foreground.activate()
        }
        Divider()
        if let ms = model.lastOpenLatencyMs {
            Text(String(format: "Last panel open: %.0f ms", ms))
        }
        Button("Quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@MainActor
enum SettingsOpener {
    static func open(_ openSettings: OpenSettingsAction) {
        Foreground.activate()
        openSettings()
        DispatchQueue.main.async { bringForward(attempt: 0) }
    }

    private static func bringForward(attempt: Int) {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("Settings") == true || $0.title.hasSuffix("Settings") }) {
            Foreground.show(window)
        } else if attempt < 10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { bringForward(attempt: attempt + 1) }
        }
    }
}

/// Op is a menu bar (accessory) app, and the Quick Panel never activates it, so another app is
/// usually frontmost. The cooperative `NSApp.activate()` of macOS 14+ then does nothing, and
/// Op's windows open behind that app (found in the hands-on test on macOS 27.2). Force it.
@MainActor
enum Foreground {
    static func activate() {
        NSApp.activate(ignoringOtherApps: true)
    }

    static func show(_ window: NSWindow) {
        activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}
