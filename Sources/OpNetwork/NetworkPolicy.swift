import Foundation
import OpCore

public enum BlockReason: String, Sendable, Codable, Hashable {
    case offline
    case notHTTPS
    case credentialsInURL
    case domainNotAllowed
    case initiatorHasNoNetwork
    case userContentWithoutDisclosure
    case tooManyRedirects
    case disclosureNotApproved
    /// A model endpoint whose address is not private (or whose name resolves to a public address).
    case notPrivateAddress
    /// A model endpoint answered with a redirect; this initiator never follows one.
    case redirectRefused
}

/// The one endpoint a `.modelEndpoint` initiator may reach. Written into the policy when the user
/// adds an endpoint and agrees to send task text to it; removed with the endpoint.
public struct ModelEndpointRule: Sendable, Hashable, Codable {
    public var host: String
    /// The port in the endpoint's URL, or nil for the scheme default.
    public var port: Int?
    /// Adds Tailscale's 100.64.0.0/10 to the private ranges (off by default).
    public var allowTailscale: Bool
    /// The user agreed, when adding the endpoint, that tasks run with it send their text there.
    /// This stands in for the per-action disclosure other initiators need.
    public var contentConsent: Bool

    public init(host: String, port: Int? = nil, allowTailscale: Bool = false, contentConsent: Bool = false) {
        self.host = host; self.port = port; self.allowTailscale = allowTailscale; self.contentConsent = contentConsent
    }

    /// The rule for an endpoint base URL such as `http://192.168.1.20:8080/v1`.
    public init?(baseURL: URL, allowTailscale: Bool = false, contentConsent: Bool = false) {
        guard let host = baseURL.host, !host.isEmpty else { return nil }
        self.init(host: PrivateAddress.bare(host), port: baseURL.port, allowTailscale: allowTailscale, contentConsent: contentConsent)
    }
}

public enum PolicyDecision: Sendable, Hashable {
    case allow
    case block(BlockReason)
}

/// Decides each request before any byte leaves. Pure and synchronous, so every rule is unit-tested.
public struct NetworkPolicy: Sendable, Hashable {
    /// The offline switch. When on, every request is refused (and logged as blocked).
    public var offline: Bool
    /// Built-in features and the hosts each may reach.
    public var appDomains: [String: [String]]
    /// Skills and the hosts in their manifests' `networkDomains`.
    public var skillDomains: [String: [String]]
    /// Hosts the model downloader may reach (the catalogue's hosts).
    public var modelDownloadDomains: [String]
    /// Hosts the updater may reach (empty until M6).
    public var updaterDomains: [String]
    /// Model endpoints the user added, by endpoint id.
    public var modelEndpoints: [String: ModelEndpointRule] = [:]

    public init(offline: Bool = false, appDomains: [String: [String]] = [:], skillDomains: [String: [String]] = [:],
                modelDownloadDomains: [String] = [], updaterDomains: [String] = []) {
        self.offline = offline; self.appDomains = appDomains; self.skillDomains = skillDomains
        self.modelDownloadDomains = modelDownloadDomains; self.updaterDomains = updaterDomains
    }

    public func domains(for initiator: Initiator) -> [String] {
        switch initiator {
        case .app(let feature): appDomains[feature] ?? []
        case .skill(let id): skillDomains[id] ?? []
        case .modelDownload: modelDownloadDomains
        case .updater: updaterDomains
        case .modelEndpoint(let id): modelEndpoints[id].map { [$0.host] } ?? []
        }
    }

    /// `example.com` allows example.com and its subdomains; `*.example.com` only subdomains.
    public static func hostMatches(_ host: String, _ pattern: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var p = pattern.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !h.isEmpty, !p.isEmpty else { return false }
        if p.hasPrefix("*.") {
            p.removeFirst(2)
            return h.hasSuffix("." + p)
        }
        return h == p || h.hasSuffix("." + p)
    }

    public func evaluate(_ request: NetworkRequest) -> PolicyDecision {
        if offline { return .block(.offline) }
        if case .modelEndpoint(let id) = request.initiator { return evaluateModelEndpoint(request, rule: modelEndpoints[id]) }
        guard request.url.scheme?.lowercased() == "https" else { return .block(.notHTTPS) }
        if request.url.user != nil || request.url.password != nil { return .block(.credentialsInURL) }
        let allowed = domains(for: request.initiator)
        if allowed.isEmpty { return .block(.initiatorHasNoNetwork) }
        guard let host = request.url.host, allowed.contains(where: { Self.hostMatches(host, $0) }) else {
            return .block(.domainNotAllowed)
        }
        if request.carriesUserContent && (request.disclosureId ?? "").isEmpty {
            return .block(.userContentWithoutDisclosure)
        }
        return .allow
    }

    /// Model endpoints (docs/design/network-model-provider.md): exactly the configured host and
    /// port; HTTP or HTTPS; an IP literal must be private. A host name is checked by the gate,
    /// which resolves it before each request. Task text needs the consent given at setup.
    func evaluateModelEndpoint(_ request: NetworkRequest, rule: ModelEndpointRule?) -> PolicyDecision {
        let scheme = request.url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else { return .block(.notHTTPS) }
        if request.url.user != nil || request.url.password != nil { return .block(.credentialsInURL) }
        guard let rule else { return .block(.initiatorHasNoNetwork) }
        guard let rawHost = request.url.host else { return .block(.domainNotAllowed) }
        let host = PrivateAddress.bare(rawHost)
        guard host.lowercased() == rule.host.lowercased(), request.url.port == rule.port else {
            return .block(.domainNotAllowed)
        }
        if PrivateAddress.isLiteral(host) && !PrivateAddress.isPrivate(host, allowTailscale: rule.allowTailscale) {
            return .block(.notPrivateAddress)
        }
        if request.carriesUserContent && !rule.contentConsent { return .block(.userContentWithoutDisclosure) }
        return .allow
    }
}
