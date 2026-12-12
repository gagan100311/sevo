import Foundation
import OpCompute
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
        return base.appendingPathComponent("Sevo", isDirectory: true).appendingPathComponent("op.sqlite")
    }

    /// Before the product was named Sevo, the data folder was called "Op". Alpha builds from
    /// then keep their tasks, settings and downloaded models by moving that folder once.
    static let legacyFolderName = "Op"

    static func moveLegacyFolderIfNeeded(fileManager: FileManager = .default) {
        let folder = storeURL.deletingLastPathComponent()
        let legacy = folder.deletingLastPathComponent().appendingPathComponent(legacyFolderName, isDirectory: true)
        guard fileManager.fileExists(atPath: legacy.path) else { return }
        guard fileManager.fileExists(atPath: folder.path) else {
            do {
                try fileManager.moveItem(at: legacy, to: folder)
            } catch {
                print("Sevo: could not move the old data folder \(legacy.path): \(error)")
            }
            return
        }
        // Both exist (a newer build ran first): bring across the downloaded models the new
        // folder doesn't have, so nothing is downloaded twice. The old folder keeps the rest.
        let oldModels = legacy.appendingPathComponent("Models", isDirectory: true)
        let newModels = folder.appendingPathComponent("Models", isDirectory: true)
        guard let names = try? fileManager.contentsOfDirectory(atPath: oldModels.path) else { return }
        try? fileManager.createDirectory(at: newModels, withIntermediateDirectories: true)
        for name in names where !name.hasPrefix(".") && !fileManager.fileExists(atPath: newModels.appendingPathComponent(name).path) {
            do {
                try fileManager.moveItem(at: oldModels.appendingPathComponent(name), to: newModels.appendingPathComponent(name))
            } catch {
                print("Sevo: could not move the model \(name) from the old data folder: \(error)")
            }
        }
    }

    /// Settings from the old folder's store that the new store lacks (the task folder, mainly).
    static let carriedSettings = [TaskCenter.folderKey, "firstRunCompleted", "defaultInputMode"]

    static func carryLegacySettings(into store: SQLiteStore) async {
        let legacy = storeURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(legacyFolderName, isDirectory: true).appendingPathComponent("op.sqlite")
        guard FileManager.default.fileExists(atPath: legacy.path), let old = try? SQLiteStore(path: legacy.path) else { return }
        for key in carriedSettings {
            let current: String? = (try? await store.setting(key)) ?? nil
            let previous: String? = (try? await old.setting(key)) ?? nil
            guard current == nil, let value = previous else { continue }
            try? await store.setSetting(key, value)
        }
    }

    func start() {
        Self.moveLegacyFolderIfNeeded()
        do {
            try FileManager.default.createDirectory(at: Self.storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            store = try SQLiteStore(path: Self.storeURL.path)
        } catch {
            storeError = "Could not open the local store: \(error)"
            return
        }
        if let store {
            Task { await Self.carryLegacySettings(into: store); TaskCenter.shared.start(store: store) }
            NetworkCenter.shared.start(store: store)
            RecoveryCenter.shared.start(store: store)
            TaskCenter.shared.start(store: store)
            KnowledgeCenter.shared.start()
        }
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

    /// Records the request as a task. Calculations, dates, unit conversions, percentages and
    /// loan payments are answered on the spot by the deterministic router (no model call) and
    /// returned so the Quick Panel can show them. Other requests are saved for later milestones.
    @discardableResult
    func submit(_ text: String, inputMode: String = "text") -> ComputeAnswer? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let answer = ComputeRouter(today: .today()).answer(trimmed)
        guard let store else { return answer }
        let now = Date().timeIntervalSince1970
        let task = TaskRecord(id: UUID().uuidString.lowercased(), createdAt: now, input: trimmed, inputMode: inputMode)
        Task {
            do {
                try await store.insert(task)
                if answer != nil { try await store.updateStatus(taskId: task.id, to: .succeeded, at: now) }
                await reload()
            } catch {
                storeError = "Could not save the task: \(error)"
            }
        }
        return answer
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
