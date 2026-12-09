import AppKit
import Foundation
import OpCore
import OpNetwork
import OpSafety
import OpStorage
import OpWeb
import SwiftUI

/// Web lookup in the app (approved design, docs/design/web-lookup.md): off until the user turns
/// on a provider, every search runs through the safety engine's executor and the NetworkGate.
///
/// Until the planner runs in the app, the Quick Panel sends only questions here ("who…", "what…",
/// "…?") and shows the top results with their sources; a model-written summary of those results
/// arrives with the planner.
@MainActor
final class WebLookupCenter: ObservableObject {
    static let shared = WebLookupCenter()

    struct ProviderInfo: Identifiable, Hashable {
        let id: String
        let name: String
        let host: String
        let needsKey: Bool
        let note: String
    }

    static let providers: [ProviderInfo] = [
        ProviderInfo(id: "wikipedia", name: "Wikipedia", host: "en.wikipedia.org", needsKey: false,
                     note: "Free, no account. Encyclopedic facts, not news or local information."),
        ProviderInfo(id: "brave", name: "Brave Search", host: "api.search.brave.com", needsKey: true,
                     note: "General web search with your own Brave Search API key, billed by Brave."),
        ProviderInfo(id: "kagi", name: "Kagi", host: "kagi.com", needsKey: true,
                     note: "General web search with your own Kagi API key, billed by Kagi."),
    ]

    struct Lookup: Equatable {
        var query: String
        var provider: String
        var results: [WebResult]
        var error: String?
    }

    @Published private(set) var enabled: Set<String> = []
    @Published private(set) var keyPresent: [String: Bool] = [:]
    @Published private(set) var lastError: String?

    private var service: WebLookupService?
    private var confirmations = ConfirmationManager()
    private var store: SQLiteStore?
    let keys: any ProviderKeyStore = KeychainKeyStore()

    var isEnabled: Bool { !enabled.isEmpty }

    /// web.search and web.read for in-app tasks, with the ConfirmationManager the gate's disclosure
    /// check reads (a task must use it for its confirmations). Nil while web lookup is off.
    func taskTools() -> (tools: [any ExecutableTool], confirmations: ConfirmationManager)? {
        guard isEnabled, let service else { return nil }
        return (WebTools.all(service: service), confirmations)
    }

    func start(store: SQLiteStore, gate: NetworkGate) async {
        self.store = store
        let service = WebLookupService(gate: gate, providers: [WikipediaProvider(), BraveProvider(keys: keys), KagiProvider(keys: keys)])
        self.service = service
        await WebLookupService.connect(gate, to: confirmations)
        for p in Self.providers where p.needsKey { keyPresent[p.id] = !(keys.key(for: p.id) ?? "").isEmpty }
        let saved = ((try? await store.setting("webLookup.enabled")) ?? "").split(separator: ",").map(String.init)
        for id in saved { try? await service.setEnabled(id, true) }
        enabled = await service.enabled
    }

    /// Turns a provider on or off. The caller has shown the first-use screen before turning one on.
    func setEnabled(_ id: String, _ on: Bool) {
        guard let service else { return }
        Task {
            do {
                try await service.setEnabled(id, on)
                lastError = nil
            } catch {
                lastError = String(describing: error)
            }
            enabled = await service.enabled
            try? await store?.setSetting("webLookup.enabled", enabled.sorted().joined(separator: ","))
        }
    }

    func saveKey(_ key: String, for id: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try keys.setKey(trimmed.isEmpty ? nil : trimmed, for: id)
            keyPresent[id] = !trimmed.isEmpty
            if trimmed.isEmpty, enabled.contains(id) { setEnabled(id, false) }
            lastError = nil
        } catch {
            lastError = "Could not save the key in the Keychain: \(error)"
        }
    }

    /// Questions go to web lookup; commands ("rename…", "move…") don't.
    static func looksLikeQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.count >= 3, t.count <= WebLookupService.maxQueryLength else { return false }
        if t.hasSuffix("?") { return true }
        let starters = ["who ", "what ", "when ", "where ", "why ", "how ", "which ", "whose ", "is ", "are ", "was ", "were ",
                        "does ", "do ", "did ", "can ", "define ", "tell me about ", "look up ", "search for ", "wiki "]
        return starters.contains { t.hasPrefix($0) }
    }

    /// Strips "look up", "search for", "wiki" and a trailing "?" so the provider gets the topic.
    static func searchQuery(from text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["look up ", "search for ", "wiki ", "tell me about "] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        while t.hasSuffix("?") { t.removeLast() }
        return t
    }

    /// Runs one search as its own task through the executor (Level 0, the user's own words).
    func lookup(_ text: String, provider: String? = nil) async -> Lookup {
        let query = Self.searchQuery(from: text)
        guard let service, isEnabled else {
            return Lookup(query: query, provider: "", results: [], error: WebLookupError.disabled.description)
        }
        let taskId = UUID().uuidString.lowercased()
        // Receipts reference tasks(id), so the task row must exist before the executor writes one.
        try? await store?.insert(TaskRecord(id: taskId, createdAt: Date().timeIntervalSince1970, input: text, inputMode: "text", status: .running))
        let result = await run(query: query, provider: provider, taskId: taskId, service: service)
        try? await store?.updateStatus(taskId: taskId, to: result.error == nil ? .succeeded : .failed, at: Date().timeIntervalSince1970)
        return result
    }

    private func run(query: String, provider: String?, taskId: String, service: WebLookupService) async -> Lookup {
        let sink: any ReceiptSink = store.map { $0 as any ReceiptSink } ?? MemoryReceiptSink()
        let executor = StepExecutor(taskId: taskId, tools: WebTools.all(service: service), confirmations: confirmations,
                                    journal: nil, receipts: ReceiptChain(sink: sink))
        var arguments: [String: PlannedArgument] = ["query": .literal(.string(query))]
        if let provider { arguments["provider"] = .literal(.string(provider)) }
        do {
            try await executor.propose(stepId: "s1", tool: "web.search", arguments: arguments)
            switch try await executor.execute("s1") {
            case .completed(_, let result):
                let providerId: String
                if case .string(let p)? = result.output.value(at: "provider") { providerId = p } else { providerId = provider ?? "" }
                return Lookup(query: query, provider: providerId, results: Self.results(result.output), error: nil)
            case .failed(_, let message):
                return Lookup(query: query, provider: provider ?? "", results: [], error: Self.friendly(message))
            case .denied(let reason, _):
                return Lookup(query: query, provider: provider ?? "", results: [], error: reason)
            default:
                return Lookup(query: query, provider: provider ?? "", results: [], error: "This search needs your approval first.")
            }
        } catch {
            return Lookup(query: query, provider: provider ?? "", results: [], error: Self.friendly(String(describing: error)))
        }
    }

    static func results(_ output: JSONValue) -> [WebResult] {
        guard case .array(let list)? = output.value(at: "results") else { return [] }
        return list.compactMap { item in
            guard case .string(let title)? = item.value(at: "title"), case .string(let url)? = item.value(at: "url") else { return nil }
            var source = "", snippet = ""
            if case .string(let s)? = item.value(at: "source") { source = s }
            if case .string(let s)? = item.value(at: "snippet") { snippet = s }
            return WebResult(title: title, url: url, source: source, snippet: snippet)
        }
    }

    static func friendly(_ message: String) -> String {
        if message.contains("offline") { return "Offline is on, so nothing was looked up." }
        if message.contains("domainNotAllowed") || message.contains("initiatorHasNoNetwork") { return "Web lookup is off for this provider." }
        return message
    }
}

extension WebLookupCenter {
    /// `OpMac --web-search "<question>"`: turns Wikipedia on for this run only (not saved), runs
    /// one search through the executor and the gate, prints the results and the activity log
    /// entries as JSON lines, then quits. For checking the live API from the owner's Mac.
    func searchForTesting(_ text: String) {
        Task {
            while NetworkCenter.shared.gate == nil || service == nil { try? await Task.sleep(for: .milliseconds(50)) }
            let wasEnabled = enabled.contains("wikipedia")
            if !wasEnabled { try? await service?.setEnabled("wikipedia", true); enabled = await service?.enabled ?? [] }
            let started = Date()
            let lookup = await lookup(text, provider: "wikipedia")
            let ms = Date().timeIntervalSince(started) * 1000
            if !wasEnabled { try? await service?.setEnabled("wikipedia", false) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            print(#"{"query":"\#(lookup.query)","ms":\#(Int(ms)),"error":\#(lookup.error.map { "\"\($0.replacingOccurrences(of: "\"", with: "'"))\"" } ?? "null")}"#)
            for r in lookup.results { if let d = try? encoder.encode(r) { print(String(decoding: d, as: UTF8.self)) } }
            for entry in ((try? await store?.networkLog(limit: 5)) ?? []).reversed() {
                if let d = try? encoder.encode(entry) { print(String(decoding: d, as: UTF8.self)) }
            }
            exit(lookup.error == nil ? 0 : 1)
        }
    }
}

/// Settings > Web lookup: one switch per provider, keys in the Keychain, and the first-use
/// screen that says exactly what is sent and to whom before a provider is turned on.
struct WebLookupSection: View {
    @ObservedObject var center: WebLookupCenter
    @ObservedObject var network = NetworkCenter.shared
    @State private var firstUse: WebLookupCenter.ProviderInfo?
    @State private var keyDrafts: [String: String] = [:]

    var body: some View {
        Section {
            ForEach(WebLookupCenter.providers) { p in
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: Binding(
                        get: { center.enabled.contains(p.id) },
                        set: { on in if on { firstUse = p } else { center.setEnabled(p.id, false) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text(p.note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(p.needsKey && center.keyPresent[p.id] != true)
                    if p.needsKey {
                        HStack {
                            SecureField(center.keyPresent[p.id] == true ? "Key saved in Keychain" : "API key",
                                        text: Binding(get: { keyDrafts[p.id] ?? "" }, set: { keyDrafts[p.id] = $0 }))
                            Button(center.keyPresent[p.id] == true ? "Replace" : "Save") {
                                center.saveKey(keyDrafts[p.id] ?? "", for: p.id)
                                keyDrafts[p.id] = ""
                            }
                            .disabled((keyDrafts[p.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                            if center.keyPresent[p.id] == true {
                                Button("Remove") { center.saveKey("", for: p.id) }
                            }
                        }
                    }
                }
            }
            if let error = center.lastError { Text(error).font(.caption).foregroundStyle(.red) }
            if network.offline { Text("Offline is on: searches are blocked until you turn it off.").font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Web lookup")
        } footer: {
            Text("Off until you turn a provider on. Ask a question in the Quick Panel (\"who…\", \"what…\", or end it with ?) to look it up. Each search appears in Network Activity with its query.")
        }
        .alert(item: $firstUse) { p in
            Alert(
                title: Text("Turn on \(p.name)?"),
                message: Text("""
                What is sent: the words of your question, to \(p.host)\(p.needsKey ? ", with your API key" : ""). Nothing else: no files, no cookies, no account\(p.needsKey ? " other than your key" : "").

                If a search would include text from a file, your selection or the clipboard, Sevo shows you the exact query and asks first.

                Results are treated as untrusted: a web page can't make Sevo do anything without asking. Every request appears in Network Activity.
                """),
                primaryButton: .default(Text("Turn on")) { center.setEnabled(p.id, true) },
                secondaryButton: .cancel())
        }
    }
}
