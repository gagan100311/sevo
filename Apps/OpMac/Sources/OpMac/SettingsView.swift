import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel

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
            Section("Privacy") {
                LabeledContent("Network", value: "Off: nothing in this build uses the network")
                LabeledContent("Telemetry", value: "None")
                LabeledContent("Local store", value: AppModel.storeURL.path)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding()
    }
}
