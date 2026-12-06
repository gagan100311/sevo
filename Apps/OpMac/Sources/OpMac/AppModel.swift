import Foundation
import OpStorage
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var tasks: [TaskRecord] = []
    @Published private(set) var lastOpenLatencyMs: Double?
    @Published private(set) var storeError: String?
    @Published var defaultInputMode: String = "text" {
        didSet { saveSetting("defaultInputMode", defaultInputMode) }
    }

    private(set) var store: SQLiteStore?

    static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Op", isDirectory: true).appendingPathComponent("op.sqlite")
    }

    func start() {
        do {
            try FileManager.default.createDirectory(at: Self.storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            store = try SQLiteStore(path: Self.storeURL.path)
        } catch {
            storeError = "Could not open the local store: \(error)"
            return
        }
        if let store { NetworkCenter.shared.start(store: store) }
        Task {
            if let mode = try? await store?.setting("defaultInputMode") { defaultInputMode = mode }
            if let value = try? await store?.setting("lastQuickPanelOpenMs"), let ms = Double(value) { lastOpenLatencyMs = ms }
            await reload()
        }
    }

    func reload() async {
        guard let store else { return }
        do {
            tasks = try await store.recentTasks()
        } catch {
            storeError = "Could not read tasks: \(error)"
        }
    }

    /// Records the request as a task. Planning and execution arrive in later milestones.
    func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let store else { return }
        let now = Date().timeIntervalSince1970
        let task = TaskRecord(id: UUID().uuidString.lowercased(), createdAt: now, input: trimmed, inputMode: "text")
        Task {
            do {
                try await store.insert(task)
                await reload()
            } catch {
                storeError = "Could not save the task: \(error)"
            }
        }
    }

    func recordOpenLatency(_ ms: Double) {
        lastOpenLatencyMs = ms
        saveSetting("lastQuickPanelOpenMs", String(format: "%.1f", ms))
    }

    private func saveSetting(_ key: String, _ value: String) {
        guard let store else { return }
        Task { try? await store.setSetting(key, value) }
    }
}
