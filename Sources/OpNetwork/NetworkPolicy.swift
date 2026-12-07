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
}
