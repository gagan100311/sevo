import AppKit
import OpNetwork
import SwiftUI

/// The guided first run (M6): explains what Sevo is, offers the default model through the
/// bundled catalogue and ModelDownloader (size, progress, SHA-256 check, Offline respected,
/// every request in Network Activity), and shows how to open the Quick Panel. Shown at launch
/// until the user finishes or skips it, and again from the menu ("Set Up Sevo…").
@MainActor
final class FirstRunController: NSObject, NSWindowDelegate {
    static let shared = FirstRunController()
    static let completedKey = "firstRunCompleted"

    private var window: NSWindow?

    /// Called at launch, after the store and the network centre started.
    func showIfNeeded() {
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--") }) else { return }  // headless checks
        Task {
            let completed = (try? await AppModel.shared.store?.setting(Self.completedKey)) == "true"
            let center = NetworkCenter.shared
            let installed = center.catalogue?.defaultModel.map { center.isInstalled($0) } ?? false
            if Self.shouldShow(completed: completed, defaultModelInstalled: installed) { show() }
        }
    }

    /// First run is for people without the default model who have not finished or skipped it.
    nonisolated static func shouldShow(completed: Bool, defaultModelInstalled: Bool) -> Bool {
        !completed && !defaultModelInstalled
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: FirstRunView(center: NetworkCenter.shared) { [weak self] in self?.finish() })
            let w = NSWindow(contentViewController: hosting)
            w.title = "Welcome to Sevo"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        if let window { Foreground.show(window) }
    }

    /// Done or Skip: never shown again at launch. A running download carries on (Settings > Models shows it).
    func finish() {
        if let store = AppModel.shared.store { Task { try? await store.setSetting(Self.completedKey, "true") } }
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window is not finishing: it comes back at the next launch until the model is in place.
    }
}

struct FirstRunView: View {
    @ObservedObject var center: NetworkCenter
    let onFinish: () -> Void
    @State private var licenceShown = false

    var model: ModelCatalogue.Model? { center.catalogue?.defaultModel }
    var state: NetworkCenter.DownloadState? { model.flatMap { center.downloads[$0.id] } }
    var installed: Bool { model.map { center.isInstalled($0) && state?.running != true } ?? false }
    /// Another model is ready, such as the one the full DMG ships: Sevo works now and the default
    /// model is an optional upgrade.
    var otherModelReady: Bool {
        center.catalogue?.models.contains { $0.id != model?.id && center.isInstalled($0) } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.shield").font(.system(size: 34)).foregroundStyle(Color(nsColor: QuickPanelTheme.coral))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Sevo").font(.title2.weight(.semibold))
                    Text("Sevo does tasks on this Mac. Your files and requests stay here.").foregroundStyle(.secondary)
                }
            }

            if otherModelReady && !installed {
                step(1, "Your model is ready") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sevo came with a model that plans tasks and answers questions on this Mac, with nothing to download. For better results you can download the larger default model now or later in Settings > Models.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        modelCard
                    }
                }
            } else {
                step(1, "Download the model") { modelCard }
            }
            step(2, "Open the Quick Panel") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Press Option+Space anywhere, type what you need, then press Return.")
                    Text("Calculations, dates and unit conversions work now, without the model.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("You can download models later in Settings > Models.").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if installed || otherModelReady {
                    Button("Done", action: onFinish).keyboardShortcut(.defaultAction)
                } else {
                    Button("Skip for Now", action: onFinish)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .alert("Download \(model?.name ?? "the model")?", isPresented: $licenceShown, presenting: model) { m in
            Button("Accept Licence and Download") { center.download(m) }
            Button("Cancel", role: .cancel) {}
        } message: { m in
            Text("Licence: \(m.licence) (\(m.licenceURL))\nSource: huggingface.co/\(m.repo) at \(m.revision.prefix(12))\nSize: \(Self.size(m.totalBytes)). Every file is checked against its SHA-256 fingerprint before use, and each request appears in Network Activity.")
        }
    }

    @ViewBuilder var modelCard: some View {
        if let error = center.catalogueError {
            Text(error).foregroundStyle(.red)
        } else if let model {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.name).font(.headline)
                    Text("\(Self.size(model.totalBytes)) · \(model.licence)").foregroundStyle(.secondary)
                    Spacer()
                }
                Text("Sevo uses it to plan tasks and answer questions. It runs on this Mac and is downloaded once from Hugging Face.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if installed {
                    Label("Downloaded and verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if let state, state.running {
                    ProgressView(value: state.fraction)
                    Text(state.text).font(.caption).foregroundStyle(.secondary)
                } else if center.offline {
                    Text("Offline is on, so Sevo will not use the network. Turn it off to download the model.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button("Turn Off Offline") { center.setOffline(false) }
                } else {
                    if let state { Text(state.text).font(.caption).foregroundStyle(.red) }
                    Button(state == nil ? "Download…" : "Try Again…") { licenceShown = true }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        }
    }

    func step<Content: View>(_ n: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).frame(width: 26, height: 26)
                .background(Circle().fill(Color(nsColor: QuickPanelTheme.coral).opacity(0.18)))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content()
            }
        }
    }

    static func size(_ bytes: Int64) -> String { String(format: "%.1f GB", Double(bytes) / 1e9) }
}
