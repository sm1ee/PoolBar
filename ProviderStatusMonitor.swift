import Foundation

// MARK: - Live Upstream Provider Status Monitor (Public Statuspage v2 JSON)

enum IncidentSeverity: String, Equatable {
    case none
    case maintenance
    case minor
    case major
    case critical

    var isActive: Bool { self != .none }
}

struct ProviderIncident: Equatable {
    let provider: ProviderKind
    let severity: IncidentSeverity
    let description: String
    let pageURL: URL
}

final class ProviderStatusMonitor: @unchecked Sendable {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
        self.session = URLSession(configuration: cfg)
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
              let indicator = (status["indicator"] as? String)?.lowercased() else { return nil }
        let severity = IncidentSeverity(rawValue: indicator) ?? (indicator == "none" ? .none : .minor)
        guard severity.isActive else { return nil }
        let desc = (status["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Service disruption"
        let pageURL = ((json["page"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:)) ?? fallbackPageURL
        return ProviderIncident(provider: provider, severity: severity, description: desc, pageURL: pageURL)
    }

    func fetchIncidents(for providers: Set<ProviderKind>) async -> [ProviderKind: ProviderIncident] {
        let targets = providers.compactMap { p -> (ProviderKind, URL, URL)? in
            guard let ep = Self.endpoint(for: p) else { return nil }
            return (p, ep.apiURL, ep.pageURL)
        }
        guard !targets.isEmpty else { return [:] }

        var results: [ProviderKind: ProviderIncident] = [:]
        await withTaskGroup(of: (ProviderKind, ProviderIncident?).self) { group in
            for (provider, apiURL, pageURL) in targets {
                group.addTask {
                    var req = URLRequest(url: apiURL)
                    req.setValue("application/json", forHTTPHeaderField: "Accept")
                    guard let (data, resp) = try? await self.session.data(for: req),
                          let http = resp as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode) else {
                        return (provider, nil)
                    }
                    let incident = Self.parseStatusPage(provider: provider, data: data, fallbackPageURL: pageURL)
                    return (provider, incident)
                }
            }
            for await (provider, incident) in group {
                if let incident { results[provider] = incident }
            }
        }
        return results
    }
}
