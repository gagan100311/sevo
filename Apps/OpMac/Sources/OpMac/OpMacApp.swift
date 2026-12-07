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
            HotKey.shared.register { QuickPanelController.shared.toggle(trigger: .hotKey) }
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
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Quick Panel  ⌥Space") { QuickPanelController.shared.toggle(trigger: .menu) }
        Button("Set Up Sevo…") { FirstRunController.shared.show() }
        Button("Task Workspace") {
            openWindow(id: "workspace")
            NSApp.activate()
        }
        Button("Network Activity") {
            openWindow(id: "network")
            NSApp.activate()
        }
        Toggle("Offline", isOn: Binding(get: { network.offline }, set: { network.setOffline($0) }))
        SettingsLink { Text("Settings…") }
        if updates.isAvailable {
            Button("Check for Updates…") { updates.checkForUpdates() }
        }
        Button("About and Acknowledgements") {
            openWindow(id: "acknowledgements")
            NSApp.activate()
        }
        Divider()
        if let ms = model.lastOpenLatencyMs {
            Text(String(format: "Last panel open: %.0f ms", ms))
        }
        Button("Quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
