import AppKit
import OpCore
import OpJournal
import OpRecovery
import SwiftUI

/// The Recovery window: past tasks on the left, the selected task's steps on the right,
/// a restore sheet that lists exactly what will happen, and the journal usage at the bottom.
struct RecoveryView: View {
    @ObservedObject var center: RecoveryCenter
    @State private var confirmForget: RecoveryTask?

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                list.frame(minWidth: 280, idealWidth: 320, maxWidth: 420)
                detail.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 440)
        .sheet(item: $center.pending) { _ in RestoreSheet(center: center) }
        .confirmationDialog("Forget this task's restore copies?", isPresented: Binding(
            get: { confirmForget != nil }, set: { if !$0 { confirmForget = nil } }), presenting: confirmForget) { task in
            // Removing copies can't be undone: a click on this button (Level 3).
            Button("Forget Copies", role: .destructive) { center.forget(taskId: task.id) }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text("Frees \(RecoveryCenter.bytes(task.journalBytes)). The task can't be restored afterwards. \(Voice.irreversibleNotice)")
        }
    }

    // MARK: List

    var list: some View {
        VStack(spacing: 0) {
            TextField("Search tasks and files", text: $center.query)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            List(selection: Binding(get: { center.selectedId }, set: { center.select($0) })) {
                ForEach(Self.groups(center.tasks), id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.tasks) { task in
                            TaskRow(task: task).tag(task.id)
                        }
                    }
                }
            }
            .overlay {
                if center.tasks.isEmpty {
                    Text(center.query.isEmpty ? "No tasks yet." : "No tasks match.").foregroundStyle(.secondary)
                }
            }
        }
    }

    struct Group { let title: String; let tasks: [RecoveryTask] }

    static func groups(_ tasks: [RecoveryTask], now: Date = Date()) -> [Group] {
        let cal = Calendar.current
        var buckets: [(String, [RecoveryTask])] = [("Today", []), ("Yesterday", []), ("This week", []), ("Older", [])]
        for t in tasks {
            let i: Int
            if cal.isDateInToday(t.createdAt) { i = 0 }
            else if cal.isDateInYesterday(t.createdAt) { i = 1 }
            else if now.timeIntervalSince(t.createdAt) < 7 * 86_400 { i = 2 }
            else { i = 3 }
            buckets[i].1.append(t)
        }
        return buckets.filter { !$0.1.isEmpty }.map { Group(title: $0.0, tasks: $0.1) }
    }

    // MARK: Detail

    @ViewBuilder var detail: some View {
        if let task = center.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.request).font(.title3).textSelection(.enabled)
                        Text(task.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        StateBadge(task: task)
                    }
                    if let text = center.lastResult { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    HStack {
                        if task.state == .restorable || task.state == .partlyRestorable {
                            Button("Restore Task…") { center.beginRestore(taskId: task.id, title: task.request) }
                                .keyboardShortcut(.defaultAction)
                        }
                        if task.journalBytes > 0 || task.steps.contains(where: \.restorableNow) {
                            Button("Forget Copies…") { confirmForget = task }
                                .help("Frees \(RecoveryCenter.bytes(task.journalBytes)). The task can't be restored afterwards.")
                        }
                    }
                    Divider()
                    ForEach(task.steps) { step in StepRow(task: task, step: step, center: center) }
                    if task.steps.isEmpty { Text("This task changed nothing.").foregroundStyle(.secondary) }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("Choose a task to see what it changed.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Footer

    var footer: some View {
        HStack(spacing: 12) {
            Text("Restore copies: \(RecoveryCenter.bytes(center.usageBytes)) of \(center.retention.gigabytes) GB · kept \(center.retention.days) days")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Picker("Keep for", selection: Binding(get: { center.retention.days }, set: { center.setRetention(days: $0) })) {
                ForEach(RetentionSettings.dayChoices, id: \.self) { Text("\($0) days").tag($0) }
            }
            .fixedSize()
            Picker("Up to", selection: Binding(get: { center.retention.gigabytes }, set: { center.setRetention(gigabytes: $0) })) {
                ForEach(RetentionSettings.gigabyteChoices, id: \.self) { Text("\($0) GB").tag($0) }
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct TaskRow: View {
    let task: RecoveryTask

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(task.request).lineLimit(1)
            HStack(spacing: 6) {
                Text(task.createdAt.formatted(date: .omitted, time: .shortened))
                Text("·")
                Text(StateBadge.text(task))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct StateBadge: View {
    let task: RecoveryTask

    var body: some View {
        Label(Self.text(task), systemImage: Self.symbol(task.state))
            .font(.caption.weight(.medium))
            .foregroundStyle(Self.color(task.state))
    }

    static func text(_ task: RecoveryTask) -> String {
        switch task.state {
        case .restorable:
            if let until = task.restorableUntil { return "Restorable until \(until.formatted(.dateTime.day().month()))" }
            return "Restorable"
        case .partlyRestorable: return "Partly restorable"
        case .notRestorable: return "Can't be restored"
        case .restored: return "Restored"
        case .expired: return "Restore window ended"
        case .nothingChanged: return task.restoresTaskId == nil ? "Changed nothing" : "Restore"
        }
    }

    static func symbol(_ s: RecoveryState) -> String {
        switch s {
        case .restorable: "arrow.uturn.backward.circle"
        case .partlyRestorable: "circle.lefthalf.filled"
        case .notRestorable: "exclamationmark.circle"
        case .restored: "checkmark.circle"
        case .expired: "clock.badge.xmark"
        case .nothingChanged: "circle"
        }
    }

    static func color(_ s: RecoveryState) -> Color {
        switch s {
        case .restorable, .partlyRestorable: .accentColor
        case .notRestorable: .orange
        case .restored, .expired, .nothingChanged: .secondary
        }
    }
}

struct StepRow: View {
    let task: RecoveryTask
    let step: RecoveryStep
    @ObservedObject var center: RecoveryCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.title(step)).font(.headline)
                Spacer()
                if step.restorableNow {
                    Button("Restore This Step…") {
                        center.beginRestore(taskId: task.id, stepId: step.stepId, title: Self.title(step))
                    }
                    .controlSize(.small)
                }
            }
            Text(Self.recoveryText(step)).font(.caption).foregroundStyle(step.recoveryClass == .irreversible ? .orange : .secondary)
            ForEach(Array(step.objects.groups.flatMap(\.samples).prefix(5).enumerated()), id: \.offset) { _, ref in
                HStack(spacing: 6) {
                    Text(ref.path ?? ref.label ?? ref.id).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    if FileManager.default.fileExists(atPath: ref.id) {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ref.id)]) }
                            .buttonStyle(.link).controlSize(.small)
                    }
                }
            }
            if step.objects.total > 5 { Text("and \(step.objects.total - 5) more").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 4)
    }

    static func title(_ step: RecoveryStep) -> String {
        let labels = step.objects.groups.map(\.label)
        if !labels.isEmpty { return labels.joined(separator: ", ") }
        return step.tool == RestoreTool.id ? "Restore" : step.tool
    }

    static func recoveryText(_ step: RecoveryStep) -> String {
        if let reason = step.reclassifiedReason {
            switch reason {
            case .lowDiskSpace: return "Can't be restored: the disk was nearly full, so no copy was kept."
            case .journalSizeCap: return "Can't be restored: the files were larger than the copy limit for one task."
            case .journalUnavailable, .unsupportedVolume, .permissionDenied: return "Can't be restored: no copy could be kept here."
            }
        }
        switch step.recoveryClass {
        case .restorable:
            if step.restorableNow {
                if let until = step.restorableUntil { return "Restorable until \(until.formatted(date: .abbreviated, time: .omitted))." }
                return "Restorable."
            }
            return "Already restored, or its copy was removed."
        case .compensatable:
            return step.compensation.map { "Can't be undone directly. \($0.description)." } ?? "Can't be undone directly."
        case .irreversible:
            return Voice.irreversibleNotice
        }
    }
}

/// Lists what the restore will do. Conflicts come first, each with its choices; nothing is
/// overwritten silently.
struct RestoreSheet: View {
    @ObservedObject var center: RecoveryCenter

    var body: some View {
        if let p = center.pending {
            VStack(alignment: .leading, spacing: 12) {
                Text("Restore “\(p.title)”?").font(.headline)
                if !p.plan.laterSteps.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Label("\(p.plan.laterSteps.count) later step\(p.plan.laterSteps.count == 1 ? "" : "s") changed the same files. Restoring \(p.plan.laterSteps.count == 1 ? "it" : "them") too makes this exact.",
                              systemImage: "info.circle")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Include") { center.includeLaterSteps() }.controlSize(.small)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(p.plan.conflicts) { item in ConflictRow(item: item, center: center) }
                        ForEach(p.plan.items.filter { $0.status == .ready }) { item in
                            Label(Self.readyText(item), systemImage: "arrow.uturn.backward").font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: 320)
                Text("You can restore this restore later if you change your mind.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    if p.plan.conflicts.count > 1 {
                        Menu("Same for All") {
                            Button("Keep Current") { setAll(.keepCurrent) }
                            Button("Restore as Copies") { setAll(.restoreAsCopy) }
                        }
                        .fixedSize()
                    }
                    Spacer()
                    Button("Cancel") { center.pending = nil }.keyboardShortcut(.cancelAction)
                    Button(p.running ? "Restoring…" : "Restore") { Task { await center.confirmRestore() } }
                        .keyboardShortcut(.defaultAction).disabled(p.running)
                }
            }
            .padding(20)
            .frame(width: 560)
        }
    }

    func setAll(_ choice: RestorePlan.Choice) {
        guard var p = center.pending else { return }
        for item in p.plan.conflicts where item.choices.contains(choice) { p.choices[item.entryId] = choice }
        center.pending = p
    }

    static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    static func readyText(_ item: RestorePlan.Item) -> String {
        switch item.action {
        case .putBack: return "Put back the earlier version of \(name(item.path))"
        case .moveBack: return "Move \(name(item.currentPath ?? item.path)) back to \(item.path)"
        case .removeCreated: return "Remove \(name(item.path)), which the task created"
        case .writeSetting: return "Set \(item.path) back to its earlier value"
        }
    }
}

struct ConflictRow: View {
    let item: RestorePlan.Item
    @ObservedObject var center: RecoveryCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("\(RestoreSheet.name(item.path)): \(item.reason ?? "changed since")", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
            if item.choices.count > 1 {
                Picker("", selection: Binding(
                    get: { center.pending?.choices[item.entryId] ?? item.choices.first ?? .keepCurrent },
                    set: { center.pending?.choices[item.entryId] = $0 })) {
                    ForEach(item.choices, id: \.self) { Text(Self.label($0, item)).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            } else {
                Text("It will be left as it is.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func label(_ c: RestorePlan.Choice, _ item: RestorePlan.Item) -> String {
        switch c {
        case .keepCurrent: return "Keep the current file"
        case .restoreAsCopy: return "Restore as a copy (\(RestoreSheet.name(item.copyPath ?? "copy")))"
        case .moveToTrash: return "Move it to the Trash"
        }
    }
}

/// Settings > Recovery.
struct RecoverySection: View {
    @ObservedObject var center = RecoveryCenter.shared
    @State private var confirmClear = false
    @State private var confirmHistory = false

    var body: some View {
        Section("Recovery") {
            Picker("Keep restore copies for", selection: Binding(get: { center.retention.days }, set: { center.setRetention(days: $0) })) {
                ForEach(RetentionSettings.dayChoices, id: \.self) { Text("\($0) days").tag($0) }
            }
            Picker("Use at most", selection: Binding(get: { center.retention.gigabytes }, set: { center.setRetention(gigabytes: $0) })) {
                ForEach(RetentionSettings.gigabyteChoices, id: \.self) { Text("\($0) GB").tag($0) }
            }
            LabeledContent("In use", value: RecoveryCenter.bytes(center.usageBytes))
            HStack {
                Button("Open Recovery") { center.show() }
                Spacer()
                Button("Clear All Copies…", role: .destructive) { confirmClear = true }
                Button("Clear History…", role: .destructive) { confirmHistory = true }
            }
            Text("Oldest copies are removed first when either limit is reached. Tasks and their receipts stay in the history for a year after their copies are gone.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .confirmationDialog("Remove all restore copies?", isPresented: $confirmClear) {
            // Level 3: a click on this button, never a key.
            Button("Remove All Copies", role: .destructive) { center.clearAllCopies() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(RecoveryCenter.bytes(center.usageBytes)). Past tasks can't be restored after this. \(Voice.irreversibleNotice)")
        }
        .confirmationDialog("Clear the task history?", isPresented: $confirmHistory) {
            // Level 3: a click on this button, never a key.
            Button("Clear History", role: .destructive) { center.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes every past task, its receipts and its restore copies. Nothing can be restored afterwards. \(Voice.irreversibleNotice)")
        }
        .task { await center.reload() }
    }
}
