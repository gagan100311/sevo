import AppKit
import Foundation
import OpCore
import OpInferenceRemote
import OpNetwork
import OpStorage
import OpWeb
import SwiftUI

/// A model server the user added on their own network (approved design,
/// docs/design/network-model-provider.md). One endpoint at a time. Its settings are rows in the
/// existing settings table (no schema change); the API key is in the Keychain. Adding it needs the
/// user's consent to send task text there; it can plan tasks only after a Test passed for the
/// model it names, and only when the user turns on "Use for tasks".
@MainActor
final class ModelEndpointCenter: ObservableObject {
    static let shared = ModelEndpointCenter()
    static let endpointKey = "modelEndpoint"
    static let consentKey = "modelEndpoint.consent"
    static let activeKey = "modelEndpoint.active"
    static let testKey = "modelEndpoint.lastTest"
    static let keychainService = "app.sevo.op.model-endpoint"
    static let endpointId = "lan"

    @Published private(set) var endpoint: ModelEndpoint?
    @Published private(set) var consent = false
    @Published private(set) var active = false
    @Published private(set) var lastTest: EndpointProbe.Result?
    @Published private(set) var testing = false
    @Published var error: String?

    private var store: SQLiteStore?
    private var gate: NetworkGate?
    let keys = KeychainKeyStore(service: ModelEndpointCenter.keychainService)

    /// A test passed for the model the endpoint names.
    var usable: Bool {
        guard let endpoint, consent, let t = lastTest, t.passed else { return false }
        return t.testedModel == endpoint.model
    }
    var inUse: Bool { active && usable }
    var endpointInUse: ModelEndpoint? { inUse ? endpoint : nil }
    var hasKey: Bool { !(keys.key(for: Self.endpointId) ?? "").isEmpty }

    func start(store: SQLiteStore, gate: NetworkGate) async {
        self.store = store
        self.gate = gate
        let decoder = JSONDecoder()
        if let text = try? await store.setting(Self.endpointKey), !text.isEmpty {
            endpoint = try? decoder.decode(ModelEndpoint.self, from: Data(text.utf8))
        }
        consent = (try? await store.setting(Self.consentKey)) == "true"
        active = (try? await store.setting(Self.activeKey)) == "true"
        if let text = try? await store.setting(Self.testKey), !text.isEmpty {
            lastTest = try? decoder.decode(EndpointProbe.Result.self, from: Data(text.utf8))
        }
        await applyRule()
    }

    func providerInUse() -> OpenAICompatibleProvider? {
        guard let endpoint = endpointInUse, let gate else { return nil }
        return OpenAICompatibleProvider(endpoint: endpoint, gate: gate, apiKey: keys.key(for: Self.endpointId))
    }

    /// Saves the endpoint from the Add/Edit sheet. Returns a message to show, or nil when saved.
    /// `apiKey` nil keeps the stored key; an empty string removes it.
    func save(name: String, address: String, model: String, timeout: Double, tailscale: Bool,
              apiKey: String?, consent agreed: Bool) -> String? {
        guard agreed else { return "Agree to send task text to this server first." }
        let url: URL
        switch ModelEndpoint.validate(baseURL: address, allowTailscale: tailscale) {
        case .success(let u): url = u
        case .failure(let problem): return problem.description
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = ModelEndpoint(id: Self.endpointId, name: trimmedName.isEmpty ? (url.host ?? "Model server") : trimmedName,
                                baseURL: url, model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                                timeoutSeconds: max(30, timeout), contextTokens: endpoint?.contextTokens, allowTailscale: tailscale)
        if let apiKey {
            do { try keys.setKey(apiKey.isEmpty ? nil : apiKey, for: Self.endpointId) } catch {
                return "Couldn't save the key in the Keychain: \(error)"
            }
        }
        // A new address or model must be tested again before it plans tasks.
        if endpoint?.baseURL != new.baseURL || endpoint?.model != new.model || endpoint?.allowTailscale != new.allowTailscale {
            lastTest = nil
            active = false
        }
        endpoint = new
        consent = true
        persist()
        return nil
    }

    func test() {
        guard let endpoint, let gate, !testing else { return }
        testing = true
        error = nil
        let key = keys.key(for: Self.endpointId)
        Task {
            await applyRule()  // a just-saved endpoint's rule is in place before the first request
            let result = await EndpointProbe(gate: gate, apiKey: key).run(endpoint)
            if result.passed, var e = self.endpoint {
                if e.model.isEmpty, let m = result.testedModel { e.model = m }
                e.contextTokens = result.contextTokens ?? e.contextTokens
                self.endpoint = e
            }
            lastTest = result
            if !result.passed { active = false }
            testing = false
            persist()
        }
    }

    func setActive(_ on: Bool) {
        active = on && usable
        persist()
    }

    /// Removes the endpoint, its key, its consent and its network rule.
    func remove() {
        try? keys.setKey(nil, for: Self.endpointId)
        endpoint = nil
        consent = false
        active = false
        lastTest = nil
        persist()
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let endpointText = endpoint.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let testText = lastTest.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let values = [(Self.endpointKey, endpointText), (Self.consentKey, consent ? "true" : ""),
                      (Self.activeKey, active ? "true" : ""), (Self.testKey, testText)]
        Task {
            for (k, v) in values { try? await store?.setSetting(k, v) }
            await applyRule()
        }
    }

    /// Keeps the gate's rule in step: exactly this endpoint, with the consent the user gave.
    private func applyRule() async {
        let rule = consent ? endpoint?.rule(contentConsent: true) : nil
        await gate?.update { policy in
            policy.modelEndpoints = rule.map { [ModelEndpointCenter.endpointId: $0] } ?? [:]
        }
    }

    func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct ModelEndpointSection: View {
    @ObservedObject var center: ModelEndpointCenter
    @State private var editing = false

    var body: some View {
        Section("Network model") {
            if let e = center.endpoint {
                LabeledContent("Server", value: e.name)
                LabeledContent("Address") {
                    HStack(spacing: 6) {
                        Text(e.baseURL.absoluteString).foregroundStyle(.secondary).textSelection(.enabled)
                        if !e.isEncrypted {
                            Label("Not encrypted", systemImage: "lock.open").font(.caption).foregroundStyle(.orange)
                                .help("Others on your network could read tasks sent to this server.")
                        }
                    }
                }
                LabeledContent("Model", value: e.model.isEmpty ? "First model the server lists" : e.model)
                if center.testing {
                    LabeledContent("Test") { ProgressView().controlSize(.small) }
                } else if let t = center.lastTest {
                    LabeledContent("Test") {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(t.message).foregroundStyle(t.passed ? Color.secondary : Color.red)
                                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                            if t.passed, let v = t.serverVersion { Text(v).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if !t.passed, t.failedStep == .listModels {
                        HStack {
                            Text("If macOS asked about Local Network access, allow Sevo there.").font(.caption).foregroundStyle(.secondary)
                            Button("Open Local Network Settings") { center.openLocalNetworkSettings() }.controlSize(.small)
                        }
                    }
                }
                Toggle("Use for tasks", isOn: Binding(get: { center.active }, set: { center.setActive($0) }))
                    .disabled(!center.usable)
                Text(center.usable
                     ? "Tasks send their text, including the contents of files Sevo reads for them, to \(e.baseURL.host ?? "this server"). Every request is in Network Activity, and Offline blocks it."
                     : "Run a test that passes before using this server for tasks.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Test") { center.test() }.disabled(center.testing)
                    Button("Edit…") { editing = true }
                    Spacer()
                    Button("Remove", role: .destructive) { center.remove() }
                }
            } else {
                Text("Use a bigger model running on a computer you own, such as a NAS, through llama.cpp server, Ollama or LM Studio. Only addresses on your own network can be used.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Add a Model Server…") { editing = true }
            }
        }
        .sheet(isPresented: $editing) { ModelEndpointSheet(center: center, isPresented: $editing) }
    }
}

struct ModelEndpointSheet: View {
    @ObservedObject var center: ModelEndpointCenter
    @Binding var isPresented: Bool
    @State private var name = ""
    @State private var address = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var timeout = ModelEndpoint.defaultTimeout
    @State private var tailscale = false
    @State private var agreed = false
    @State private var message: String?

    var host: String {
        URL(string: address.trimmingCharacters(in: .whitespaces))?.host ?? "this server"
    }

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("NAS"))
            TextField("Address", text: $address, prompt: Text("http://192.168.1.20:8080/v1"))
            if address.lowercased().hasPrefix("http://") {
                Text("Not encrypted: others on your network could read what is sent. An IP address is safer than a name.")
                    .font(.caption).foregroundStyle(.orange)
            }
            TextField("Model", text: $model, prompt: Text("Leave empty to use the first one the server lists"))
            SecureField("API key (optional)", text: $apiKey,
                        prompt: Text(center.hasKey ? "Saved in the Keychain; type to replace" : "Only if the server needs one"))
            Stepper("Wait up to \(Int(timeout / 60)) min for each step", value: $timeout, in: 60...1800, step: 60)
            Toggle("Allow Tailscale addresses (100.64.0.0/10)", isOn: $tailscale)
            Toggle(isOn: $agreed) {
                Text("Tasks I run with this model send their text, including the contents of files Sevo reads for them, to \(host) on my network.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message { Text(message).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    message = center.save(name: name, address: address, model: model, timeout: timeout, tailscale: tailscale,
                                          apiKey: apiKey.isEmpty ? nil : apiKey, consent: agreed)
                    if message == nil { isPresented = false; center.test() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!agreed || address.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding()
        .onAppear {
            guard let e = center.endpoint else { return }
            name = e.name
            address = e.baseURL.absoluteString
            model = e.model
            timeout = e.timeoutSeconds
            tailscale = e.allowTailscale
            agreed = center.consent
        }
    }
}
