import Foundation

// MARK: - Live Upstream Provider Status Monitor (Public Statuspage v2 JSON)

enum IncidentSeverity: String, Equatable, Codable {
    case none
    case maintenance
    case minor
    case major
    case critical

    var isActive: Bool { self != .none }
}

struct ProviderIncident: Equatable, Codable {
    let provider: ProviderKind
    let severity: IncidentSeverity
    let description: String
    let pageURL: URL
}

enum ProviderStatusFetchResult: Equatable {
    case operational
    case incident(ProviderIncident)
    case failed
}

final class ProviderStatusMonitor: @unchecked Sendable {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieStorage = nil
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    static func endpoint(for provider: ProviderKind) -> (apiURL: URL, pageURL: URL)? {
        switch provider {
        case .claude:
            return (
                URL(string: "https://status.claude.com/api/v2/status.json")!,
                URL(string: "https://status.claude.com")!
            )
        case .codex:
            return (
                URL(string: "https://status.openai.com/api/v2/status.json")!,
                URL(string: "https://status.openai.com")!
            )
        case .copilot:
            return (
                URL(string: "https://www.githubstatus.com/api/v2/status.json")!,
                URL(string: "https://www.githubstatus.com")!
            )
        default:
            return nil
        }
    }

    static func parseStatusPage(provider: ProviderKind, data: Data, fallbackPageURL: URL) -> ProviderIncident? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let status = json["status"] as? [String: Any],
              let rawIndicator = status["indicator"] as? String else { return nil }
        let indicator = rawIndicator.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if indicator.isEmpty || indicator == "none" || indicator == "operational" { return nil }
        let severity = IncidentSeverity(rawValue: indicator) ?? .minor
        guard severity.isActive else { return nil }
        let rawDesc = (status["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let desc = rawDesc.isEmpty ? "Service disruption" : rawDesc
        let parsedURL = ((json["page"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:))
        let pageURL: URL = {
            if let u = parsedURL, u.scheme?.lowercased() == "https", let h = u.host, !h.isEmpty {
                return u
            }
            return fallbackPageURL
        }()
        return ProviderIncident(provider: provider, severity: severity, description: desc, pageURL: pageURL)
    }

    func fetchStatusResults(for providers: Set<ProviderKind>) async -> [ProviderKind: ProviderStatusFetchResult] {
        let targets = providers.compactMap { p -> (ProviderKind, URL, URL)? in
            guard let ep = Self.endpoint(for: p) else { return nil }
            return (p, ep.apiURL, ep.pageURL)
        }
        guard !targets.isEmpty else { return [:] }

        var results: [ProviderKind: ProviderStatusFetchResult] = [:]
        await withTaskGroup(of: (ProviderKind, ProviderStatusFetchResult).self) { group in
            for (provider, apiURL, pageURL) in targets {
                group.addTask {
                    var req = URLRequest(url: apiURL)
                    req.setValue("application/json", forHTTPHeaderField: "Accept")
                    guard let (data, resp) = try? await self.session.data(for: req),
                          let http = resp as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode) else {
                        return (provider, .failed)
                    }
                    if let incident = Self.parseStatusPage(provider: provider, data: data, fallbackPageURL: pageURL) {
                        return (provider, .incident(incident))
                    }
                    return (provider, .operational)
                }
            }
            for await (provider, result) in group {
                results[provider] = result
            }
        }
        return results
    }

    /// A status page that cannot be read says nothing, so a known incident stays.
    static func incidents(after results: [ProviderKind: ProviderStatusFetchResult], known: [ProviderKind: ProviderIncident]) -> [ProviderKind: ProviderIncident] {
        var incidents = known
        for (provider, result) in results {
            switch result {
            case .incident(let incident): incidents[provider] = incident
            case .operational: incidents.removeValue(forKey: provider)
            case .failed: break
            }
        }
        return incidents
    }
}
