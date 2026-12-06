import OpStorage
import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var model: AppModel
    @State private var selection: TaskRecord.ID?

    var body: some View {
        NavigationSplitView {
            List(model.tasks, selection: $selection) { task in
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.input).lineLimit(2)
                    Text("\(task.status.rawValue) · \(Self.format(task.createdAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .overlay {
                if model.tasks.isEmpty {
                    ContentUnavailableView("No tasks yet", systemImage: "text.cursor",
                                           description: Text("Press Option+Space and type a request."))
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            if let task = model.tasks.first(where: { $0.id == selection }) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(task.input).font(.title3).textSelection(.enabled)
                    LabeledContent("Status", value: task.status.rawValue)
                    LabeledContent("Received", value: Self.format(task.createdAt))
                    Divider()
                    Text("Plan, preview diff and receipts appear here once the planner (M3) and safety engine (M5) land.")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding()
            } else {
                Text("Select a task").foregroundStyle(.secondary)
            }
        }
        .toolbar {
            Button { Task { await model.reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .task { await model.reload() }
        .safeAreaInset(edge: .bottom) {
            if let error = model.storeError {
                Text(error).font(.caption).foregroundStyle(.red).padding(6)
            }
        }
    }

    static func format(_ time: Double) -> String {
        Date(timeIntervalSince1970: time).formatted(date: .abbreviated, time: .shortened)
    }
}
