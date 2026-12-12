import Foundation
import OpCore
import OpInference
import OpInferenceRemote
import OpNetwork
import OpStorage
#if os(Windows)
import WinSDK
#endif

// The network model provider on Windows (docs/design/network-model-provider.md), as the Mac's
// ModelEndpointCenter: one model server on the user's own network, its settings as rows in the
// settings table (same keys as the Mac, no schema change), its API key in Windows Credential
// Manager. It plans tasks only after a Test passed for the model it names and the user turned on
// "Use for tasks". Bridge 0.8: op_endpoint_get/save/test/set_active/remove.

/// Where the endpoint's API key lives: Credential Manager on Windows, memory elsewhere (tests).
protocol SecretStore: Sendable {
    func secret(_ name: String) -> String?
    func setSecret(_ value: String?, _ name: String) throws
}

final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func secret(_ name: String) -> String? { lock.withLock { values[name] } }
    func setSecret(_ value: String?, _ name: String) throws { lock.withLock { values[name] = value } }
}

#if os(Windows)
struct CredentialError: Error, CustomStringConvertible {
    var code: DWORD
    var description: String { "Credential Manager error \(code)" }
}

/// Generic credentials, target "Sevo/<name>", kept on this computer for this user only.
struct CredentialManagerStore: SecretStore {
    static func target(_ name: String) -> String { "Sevo/\(name)" }

    func secret(_ name: String) -> String? {
        var pointer: PCREDENTIALW?
        let ok = Self.target(name).withCString(encodedAs: UTF16.self) { CredReadW($0, DWORD(CRED_TYPE_GENERIC), 0, &pointer) }
        guard ok, let credential = pointer?.pointee else { return nil }
        defer { CredFree(pointer) }
        guard let blob = credential.CredentialBlob, credential.CredentialBlobSize > 0 else { return nil }
        return String(decoding: UnsafeBufferPointer(start: blob, count: Int(credential.CredentialBlobSize)), as: UTF8.self)
    }

    func setSecret(_ value: String?, _ name: String) throws {
        let target = Self.target(name)
        guard let value, !value.isEmpty else {
            _ = target.withCString(encodedAs: UTF16.self) { CredDeleteW($0, DWORD(CRED_TYPE_GENERIC), 0) }
            return
        }
        var bytes = Array(value.utf8)
        let ok: Bool = target.withCString(encodedAs: UTF16.self) { targetName in
            bytes.withUnsafeMutableBufferPointer { blob in
                var credential = CREDENTIALW()
                credential.Type = DWORD(CRED_TYPE_GENERIC)
                credential.TargetName = UnsafeMutablePointer(mutating: targetName)
                credential.CredentialBlobSize = DWORD(blob.count)
                credential.CredentialBlob = blob.baseAddress
                credential.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                return CredWriteW(&credential, 0)
            }
        }
        if !ok { throw CredentialError(code: GetLastError()) }
    }
}
#endif

final class ModelEndpointHost: @unchecked Sendable {
    static let shared = ModelEndpointHost()
    static let endpointKey = "modelEndpoint"
    static let consentKey = "modelEndpoint.consent"
    static let activeKey = "modelEndpoint.active"
    static let testKey = "modelEndpoint.lastTest"
    static let endpointId = "lan"

    /// What the shell renders. Field names are the JSON the shell reads.
    struct View: Encodable, Sendable {
        var endpoint: ModelEndpoint?
        var consent: Bool
        var active: Bool
        /// A test passed for the model the endpoint names: "Use for tasks" can be turned on.
        var usable: Bool
        var encrypted: Bool
        var hasKey: Bool
        var lastTest: EndpointProbe.Result?
        /// "qwen3-32b on NAS" while it plans tasks.
        var inUse: String?
    }

    struct SaveRequest: Decodable {
        var name: String
        var address: String
        var model: String?
        var timeoutSeconds: Double?
        var allowTailscale: Bool?
        /// nil keeps the stored key; "" removes it.
        var apiKey: String?
        /// The user ticked "Tasks I run with this model send their text… to <host>".
        var consent: Bool
    }

    private let lock = NSLock()
    private var endpoint: ModelEndpoint?
    private var consent = false
    private var active = false
    private var lastTest: EndpointProbe.Result?
    private var store: SQLiteStore?
    private var gate: NetworkGate?
    var secrets: any SecretStore = {
        #if os(Windows)
        CredentialManagerStore()
        #else
        MemorySecretStore()
        #endif
    }()

    private var usableLocked: Bool {
        guard let endpoint, consent, let t = lastTest, t.passed else { return false }
        return t.testedModel == endpoint.model
    }

    var view: View {
        lock.withLock {
            View(endpoint: endpoint, consent: consent, active: active && usableLocked, usable: usableLocked,
                 encrypted: endpoint?.isEncrypted ?? false, hasKey: !(secrets.secret(Self.endpointId) ?? "").isEmpty,
                 lastTest: lastTest, inUse: (active && usableLocked) ? endpoint.map { "\($0.model) on \($0.name)" } : nil)
        }
    }

    /// Called when the data folder opens, after NetworkHost started its gate.
    func start(store: SQLiteStore, gate: NetworkGate) throws {
        let decoder = JSONDecoder()
        let endpointText = try blocking { try await store.setting(Self.endpointKey) } ?? ""
        let testText = try blocking { try await store.setting(Self.testKey) } ?? ""
        let consent = try blocking { try await store.setting(Self.consentKey) } == "true"
        let active = try blocking { try await store.setting(Self.activeKey) } == "true"
        lock.withLock {
            self.store = store
            self.gate = gate
            self.endpoint = endpointText.isEmpty ? nil : try? decoder.decode(ModelEndpoint.self, from: Data(endpointText.utf8))
            self.lastTest = testText.isEmpty ? nil : try? decoder.decode(EndpointProbe.Result.self, from: Data(testText.utf8))
            self.consent = consent
            self.active = active
        }
        try applyRule()
    }

    func save(_ request: SaveRequest) throws -> View {
        guard request.consent else { throw BridgeError.badInput("Agree to send task text to this server first.") }
        let tailscale = request.allowTailscale ?? false
        let url: URL
        switch ModelEndpoint.validate(baseURL: request.address, allowTailscale: tailscale) {
        case .success(let u): url = u
        case .failure(let problem): throw BridgeError.badInput(problem.description)
        }
        if let key = request.apiKey { try secrets.setSecret(key.isEmpty ? nil : key, Self.endpointId) }
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock {
            let new = ModelEndpoint(id: Self.endpointId, name: name.isEmpty ? (url.host ?? "Model server") : name, baseURL: url,
                                    model: (request.model ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                    timeoutSeconds: max(30, request.timeoutSeconds ?? ModelEndpoint.defaultTimeout),
                                    contextTokens: endpoint?.contextTokens, allowTailscale: tailscale)
            // A new address or model must be tested again before it plans tasks.
            if endpoint?.baseURL != new.baseURL || endpoint?.model != new.model || endpoint?.allowTailscale != new.allowTailscale {
                lastTest = nil
                active = false
            }
            endpoint = new
            consent = true
        }
        try persist()
        return view
    }

    /// Runs the endpoint test (blocking: the shell calls it off the UI thread).
    func test() throws -> View {
        guard let (endpoint, gate) = lock.withLock({ self.endpoint.flatMap { e in self.gate.map { (e, $0) } } }) else {
            throw BridgeError.badInput("Add a model server first.")
        }
        let key = secrets.secret(Self.endpointId)
        let result = try blocking { await EndpointProbe(gate: gate, apiKey: key).run(endpoint) }
        lock.withLock {
            if result.passed, var e = self.endpoint {
                if e.model.isEmpty, let m = result.testedModel { e.model = m }
                e.contextTokens = result.contextTokens ?? e.contextTokens
                self.endpoint = e
            }
            lastTest = result
            if !result.passed { active = false }
        }
        try persist()
        return view
    }

    func setActive(_ on: Bool) throws -> View {
        lock.withLock { active = on && usableLocked }
        try persist()
        return view
    }

    func remove() throws -> View {
        try? secrets.setSecret(nil, Self.endpointId)
        lock.withLock { endpoint = nil; consent = false; active = false; lastTest = nil }
        try persist()
        return view
    }

    /// The planner when the network model is in use; nil otherwise.
    func providerInUse() -> OpenAICompatibleProvider? {
        let pair: (ModelEndpoint, NetworkGate)? = lock.withLock {
            guard active, usableLocked, let endpoint, let gate else { return nil }
            return (endpoint, gate)
        }
        guard let (endpoint, gate) = pair else { return nil }
        return OpenAICompatibleProvider(endpoint: endpoint, gate: gate, apiKey: secrets.secret(Self.endpointId))
    }

    private func persist() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let (endpoint, consent, active, test, store) = lock.withLock { (self.endpoint, self.consent, self.active, self.lastTest, self.store) }
        guard let store else { throw BridgeError.notOpen }
        let endpointText = try endpoint.map { String(decoding: try encoder.encode($0), as: UTF8.self) } ?? ""
        let testText = try test.map { String(decoding: try encoder.encode($0), as: UTF8.self) } ?? ""
        try blocking {
            try await store.setSetting(Self.endpointKey, endpointText)
            try await store.setSetting(Self.consentKey, consent ? "true" : "")
            try await store.setSetting(Self.activeKey, active ? "true" : "")
            try await store.setSetting(Self.testKey, testText)
        }
        try applyRule()
    }

    /// Keeps the gate's rule in step: exactly this endpoint, with the consent the user gave.
    private func applyRule() throws {
        let (rule, gate): (ModelEndpointRule?, NetworkGate?) = lock.withLock {
            (consent ? endpoint?.rule(contentConsent: true) : nil, self.gate)
        }
        guard let gate else { return }
        try blocking {
            await gate.update { policy in policy.modelEndpoints = rule.map { [ModelEndpointHost.endpointId: $0] } ?? [:] }
        }
    }
}

extension Bridge {
    static func endpointCall(_ body: () throws -> ModelEndpointHost.View) -> String {
        // Not under the bridge lock: a test can take seconds and must not block the task poller.
        do { return try Reply.ok("endpoint", body()) } catch { return Reply.error("\(error)") }
    }

    public static func endpointGet() -> String { endpointCall { ModelEndpointHost.shared.view } }

    public static func endpointSave(json: String) -> String {
        endpointCall {
            let request: ModelEndpointHost.SaveRequest
            do { request = try JSONDecoder().decode(ModelEndpointHost.SaveRequest.self, from: Data(json.utf8)) } catch {
                throw BridgeError.badInput("\(error)")
            }
            return try ModelEndpointHost.shared.save(request)
        }
    }

    public static func endpointTest() -> String { endpointCall { try ModelEndpointHost.shared.test() } }
    public static func endpointSetActive(_ on: Bool) -> String { endpointCall { try ModelEndpointHost.shared.setActive(on) } }
    public static func endpointRemove() -> String { endpointCall { try ModelEndpointHost.shared.remove() } }
}

@_cdecl("op_endpoint_get")
public func op_endpoint_get() -> UnsafeMutablePointer<CChar> { makeCString(Bridge.endpointGet()) }

@_cdecl("op_endpoint_save")
public func op_endpoint_save(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.endpointSave(json: string(json) ?? "{}"))
}

@_cdecl("op_endpoint_test")
public func op_endpoint_test() -> UnsafeMutablePointer<CChar> { makeCString(Bridge.endpointTest()) }

@_cdecl("op_endpoint_set_active")
public func op_endpoint_set_active(_ on: Int32) -> UnsafeMutablePointer<CChar> { makeCString(Bridge.endpointSetActive(on != 0)) }

@_cdecl("op_endpoint_remove")
public func op_endpoint_remove() -> UnsafeMutablePointer<CChar> { makeCString(Bridge.endpointRemove()) }
