import Foundation
import OpCore
import OpSafety
import OpJournal

enum WebToolSupport {
    static func definition(_ id: String, _ title: String, description: String, roles: [String: ArgumentRole],
                           properties: [String: JSONValue], required: [String]) -> ToolDefinition {
        var def = ToolDefinition(id: id, title: title, category: .knowledge, effect: .read, destructive: false,
                       recovery: ToolRecovery(class: .restorable, mechanism: .none),
                       input: .object(["type": .string("object"), "required": .array(required.map(JSONValue.string)),
                                       "properties": .object(properties), "additionalProperties": .bool(false)]),
                       argumentRoles: roles, supportsDryRun: false, editions: [.direct, .appStore, .windows],
                       permissions: [.network])
        def.description = description
        return def
    }

    static func string(_ args: [String: JSONValue], _ name: String) -> String? {
        if case .string(let s)? = args[name] { return s }
        return nil
    }

    static func source(_ title: String, _ url: String, _ host: String) -> ObjectRef {
        ObjectRef(kind: "webPage", id: url, path: nil, label: "\(title) (\(host))")
    }
}

/// Searches the web with an enabled provider. Level 0 read: no confirmation for the user's own
/// words. The output has origin `web`, so the plan is fixed before it runs and anything taken
/// from it into a control argument escalates.
public struct WebSearchTool: NetworkDisclosingTool {
    let service: WebLookupService
    public init(service: WebLookupService) { self.service = service }

    public var definition: ToolDefinition {
        WebToolSupport.definition(
            "web.search", "Search the web",
            description: "Look up facts the assistant doesn't know. Returns titles, links and short snippets to cite.",
            roles: ["query": .payload, "provider": .control],
            properties: ["query": .object(["type": .string("string"), "maxLength": .number(Double(WebLookupService.maxQueryLength))]),
                         "provider": .object(["type": .string("string"), "enum": .array(["wikipedia", "brave", "kagi"].map(JSONValue.string))])],
            required: ["query"])
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    public func disclosure(_ args: [String: JSONValue]) async throws -> NetworkDisclosure {
        let d = try await service.disclosure(query: WebToolSupport.string(args, "query") ?? "", provider: WebToolSupport.string(args, "provider"))
        return NetworkDisclosure(host: d.host, payloadSummary: d.payloadSummary)
    }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) async throws -> ToolResult {
        guard let query = WebToolSupport.string(args, "query") else { throw WebLookupError.emptyQuery }
        let (provider, results) = try await service.search(query, provider: WebToolSupport.string(args, "provider"),
                                                           disclosureId: permit.disclosureId)
        let list: [JSONValue] = results.map {
            .object(["title": .string($0.title), "url": .string($0.url), "source": .string($0.source), "snippet": .string($0.snippet)])
        }
        return ToolResult(output: .object(["provider": .string(provider), "query": .string(query), "results": .array(list)]),
                          origins: [.web], sources: results.map { WebToolSupport.source($0.title, $0.url, $0.source) })
    }
}

/// Reads the plain text of a page from this task's search results. `url` is a control argument
/// and normally comes from `web.search` output, so the safety engine asks before following it.
public struct WebReadTool: ExecutableTool {
    let service: WebLookupService
    public init(service: WebLookupService) { self.service = service }

    public var definition: ToolDefinition {
        WebToolSupport.definition(
            "web.read", "Read a web page",
            description: "Read the text of one page from the search results, when the snippet isn't enough.",
            roles: ["url": .control],
            properties: ["url": .object(["type": .string("string"), "description": .string("A url from web.search results")])],
            required: ["url"])
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] { [] }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) async throws -> ToolResult {
        guard let url = WebToolSupport.string(args, "url") else { throw WebLookupError.urlNotFromResults("") }
        let page = try await service.read(url)
        return ToolResult(output: .object(["title": .string(page.title), "url": .string(page.url), "source": .string(page.source),
                                           "text": .string(page.text), "truncated": .bool(page.truncated)]),
                          origins: [.web], sources: [WebToolSupport.source(page.title, page.url, page.source)])
    }
}

public enum WebTools {
    public static func all(service: WebLookupService) -> [any ExecutableTool] {
        [WebSearchTool(service: service), WebReadTool(service: service)]
    }
}
