import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var network = NetworkCenter.shared
    @ObservedObject var updates = UpdateController.shared
    @ObservedObject var loginItem = LoginItem.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.set($0) }))
                if let text = loginItem.statusText {
                    LabeledContent("Status") {
                        HStack {
                            Text(text).foregroundStyle(.secondary)
                            if loginItem.status == .requiresApproval {
                                Button("Open Login Items") { loginItem.openSystemSettings() }
                            }
                        }
                    }
                }
                if let error = loginItem.error {
                    Text(error).foregroundStyle(.red)
                }
            }
            Section("Quick Panel") {
                LabeledContent("Shortcut", value: "Option+Space")
                Picker("Default input", selection: $model.defaultInputMode) {
                    Text("Text").tag("text")
                    Text("Voice").tag("voice")
                    Text("Last used").tag("lastUsed")
                }
                LabeledContent("Last warm open") {
                    if let ms = model.lastOpenLatencyMs {
                        Text(String(format: "%.0f ms (target under 200 ms)", ms))
                    } else {
                        Text("Not measured yet")
                    }
                }
            }
            VoiceSection(voice: VoiceCenter.shared, center: network)
            TaskFolderSection(tasks: TaskCenter.shared)
            KnowledgeSection(center: KnowledgeCenter.shared)
            RecoverySection()
            Section("Network") {
                Toggle("Offline: block every network request", isOn: Binding(get: { network.offline }, set: { network.setOffline($0) }))
                LabeledContent("Activity log", value: "Every request is logged on this Mac for 30 days")
                Button("Open Network Activity") { openWindow(id: "network") }
            }
            WebLookupSection(center: WebLookupCenter.shared)
            ModelsSection(center: network)
            ModelEndpointSection(center: ModelEndpointCenter.shared)
            Section("Privacy") {
                LabeledContent("Telemetry", value: "None")
                LabeledContent("Local store", value: AppModel.storeURL.path)
            }
            Section("Updates") {
                LabeledContent("Version", value: updates.version)
                if updates.isAvailable {
                    Toggle("Check for updates automatically (daily)", isOn: Binding(
                        get: { updates.automaticallyChecks }, set: { updates.automaticallyChecks = $0 }))
                    LabeledContent("Network", value: "Blocked while Offline is on; each check is in Network Activity")
                    if let result = updates.lastResult {
                        LabeledContent("Last check", value: result)
                    }
                    Button("Check for Updates…") { updates.checkForUpdates() }
                } else {
                    LabeledContent("Updates", value: "Not available in this build")
                }
            }
            Section("About") {
                LabeledContent("Licence", value: "Mozilla Public License 2.0")
                Button("Acknowledgements") { openWindow(id: "acknowledgements") }
            }
        }
        .formStyle(.grouped)
        .onAppear { loginItem.refresh() }
        .frame(width: 520)
        .padding()
    }
}
