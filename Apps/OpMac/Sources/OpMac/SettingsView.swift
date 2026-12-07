import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var network = NetworkCenter.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Quick Panel") {
                LabeledContent("Shortcut", value: "Option+Space")
                Picker("Default input", selection: $model.defaultInputMode) {
                    Text("Text").tag("text")
                    Text("Voice (arrives in M14)").tag("voice").disabled(true)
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
            Section("Network") {
                Toggle("Offline: block every network request", isOn: Binding(get: { network.offline }, set: { network.setOffline($0) }))
                LabeledContent("Activity log", value: "Every request is logged on this Mac for 30 days")
                Button("Open Network Activity") { openWindow(id: "network") }
            }
            WebLookupSection(center: WebLookupCenter.shared)
            ModelsSection(center: network)
            Section("Privacy") {
                LabeledContent("Telemetry", value: "None")
                LabeledContent("Local store", value: AppModel.storeURL.path)
            }
            Section("About") {
                LabeledContent("Licence", value: "Mozilla Public License 2.0")
                Button("Acknowledgements") { openWindow(id: "acknowledgements") }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding()
    }
}
