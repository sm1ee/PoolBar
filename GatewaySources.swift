import Foundation
import SQLite3

// These gateways expose different kinds of telemetry. A report of past requests
// cannot establish that an account still exists or is available for routing.
struct GatewaySourceClient {
    private typealias Object = [String: Any]
    let config: PoolServerSourceConfig
    let key: String?

    init(config: PoolServerSourceConfig, key: String?) {
        self.config = config
        self.key = key?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func fetchSnapshot(period: UsagePeriod, now: Date = Date(),
                       configuration: URLSessionConfiguration = .ephemeral) async throws -> ServerSourceSnapshot {
        guard let endpoint = config.kind.normalizedEndpoint(config.baseURL) else { throw SourceError.invalidURL }
        if config.kind == .ccSwitch {
            let usage = try CCSwitchUsage.read(path: endpoint, period: period, now: now)
            return report(usage, period: period)
        }
        let request = try makeRequest(endpoint: endpoint, period: period, now: now)
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration, delegate: GatewayRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await sourceData(session, for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 || (300..<400).contains(code) {
            let hint: String
            switch config.kind {
            case .nineRouter: hint = "9router requires dashboard login. Only directly readable usage statistics are supported."
            case .omniRoute: hint = "Check the OmniRoute key and enable Allow Usage Command for that key."
            default: hint = "Check the \(config.kind.displayName) base URL and API key."
            }
            throw SourceError.authFailed(hint)
        }
        guard (200..<300).contains(code) else {
            throw SourceError.server(code, "\(config.kind.displayName) report unavailable.")
        }
        // Only project known fields into snapshots. Some services echo a key in the response.
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw invalidReport }
        switch config.kind {
        case .liteLLM: return try liteLLM(json, now: now)
        case .omniRoute: return try omniRoute(json)
        case .nineRouter:
            guard let input = quotaInt(json["totalPromptTokens"]), let output = quotaInt(json["totalCompletionTokens"]),
                  let total = countSum([input, output]) else { throw invalidReport }
            return try totals(json["totalRequests"], total, cost: json["totalCost"], period: period)
        case .openCodex:
            guard let summary = json["summary"] as? Object, quotaBool(json["historyTruncated"]) != true,
                  quotaBool(json["customWindow"]) == true else { throw invalidReport }
            return try totals(summary["requests"], summary["totalTokens"], cost: summary["estimatedCostUsd"],
                              priced: quotaInt(summary["pricedRequests"]), period: period)
        default: throw SourceError.invalidURL
        }
    }

    private var invalidReport: SourceError {
        .invalidResponse("Unexpected \(config.kind.displayName) report. Check the source type, version and access settings.")
    }

    private func makeRequest(endpoint: String, period: UsagePeriod, now: Date) throws -> URLRequest {
        let path: String
        switch config.kind {
        case .omniRoute: path = "/api/usage/om-usage?format=json"
        case .nineRouter: path = "/api/usage/stats?period=\(period.shortLabel)"
        case .liteLLM: path = "/key/info"
        case .openCodex:
            let end = Int64(now.timeIntervalSince1970 * 1000)
            path = "/api/usage?since=\(end - Int64(period.seconds * 1000))&until=\(end)"
        default: throw SourceError.invalidURL
        }
        guard let url = URL(string: endpoint + path) else { throw SourceError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if config.kind.requiresGatewayKey {
            guard let key, !key.isEmpty, !key.contains(where: \.isWhitespace) else {
                throw SourceError.authFailed("Enter a valid \(config.kind.displayName) API key.")
            }
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func totals(_ requests: Any?, _ tokens: Any?, cost: Any?, priced: Int? = nil,
                        period: UsagePeriod) throws -> ServerSourceSnapshot {
        guard let requests = quotaInt(requests), requests >= 0, let tokens = quotaInt(tokens), tokens >= 0,
              priced.map({ (0...requests).contains($0) }) ?? true else { throw invalidReport }
        // No success/failure split is provided by these two reports.
        return report(UsageOverview(totalRequests: requests, successCount: 0, failureCount: 0, canceledCount: 0,
                                    totalTokens: tokens, estimatedCost: quotaNumber(cost).flatMap { $0 >= 0 ? $0 : nil },
                                    pricedRequests: priced, timeline: []), period: period)
    }

    private func report(_ usage: UsageOverview, period: UsagePeriod) -> ServerSourceSnapshot {
        snapshot(overview: usage, summary: "\(config.name) · \(period.shortLabel) · \(usage.totalRequests) requests · \(usage.totalTokens) tokens")
    }

    private func snapshot(rows: [(PoolAccount, AccountQuota)] = [], overview: UsageOverview? = nil,
                          summary: String) -> ServerSourceSnapshot {
        ServerSourceSnapshot(sourceID: config.id, accounts: rows.map(\.0),
                             quotas: Dictionary(uniqueKeysWithValues: rows.map { ($0.0.id, $0.1) }),
                             failedQuotaIDs: [], liveQuotasFetched: !rows.isEmpty, usageByAccount: [:],
                             overview: overview, serverVersion: nil, statusSummary: summary)
    }

    private func row(_ id: String, provider: String, name: String, quota: AccountQuota,
                     unavailable: Bool = false) -> (PoolAccount, AccountQuota) {
        let depleted = quota.windows.contains { $0.remaining == 0 }
        let account = PoolAccount(
            id: "\(config.kind.rawValue):\(config.id):\(id)", sourceID: config.id, sourceKind: config.kind,
            sourceName: config.name, rawAccountID: id, authIndex: nil, accountID: nil,
            providerKind: ProviderKind(rawProvider: provider), displayName: name,
            detailSubtitle: "\(config.kind.displayName) · Read only", note: nil,
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: unavailable ? .unavailable : (depleted ? .quotaExceeded : .available),
            plan: quota.plan, priority: nil, routingPolicy: nil, securityWorkAuthorized: false,
            limitWarmupEnabled: nil, quotaPlugin: nil, runtimeRequests: nil,
            capabilities: PoolAccountCapabilities(dashboardURL: URL(string: config.baseURL))
        )
        return (account, quota)
    }

    private func budget(_ label: String, spend: Any?, limit: Any?, reset: Any?, duration: Double? = nil) -> QuotaWindow? {
        guard let used = quotaNumber(spend), used >= 0, let cap = quotaNumber(limit), cap > 0 else { return nil }
        return QuotaWindow(label: label, remaining: 100 * (1 - min(1, used / cap)), reset: quotaDate(reset), duration: duration)
    }

    private func liteLLM(_ json: Object, now: Date) throws -> ServerSourceSnapshot {
        guard let info = json["info"] as? Object, let spend = quotaNumber(info["spend"]), spend >= 0 else { throw invalidReport }
        let status = (info["status"] as? String)?.lowercased()
        let expired = quotaDate(info["expires"]).map { $0 <= now } ?? false
        let blocked = expired || quotaBool(info["blocked"]) == true || (status != nil && status != "active")
        let label = (info["budget_duration"] as? String).map { "Budget \($0)" } ?? "Budget"
        let window = budget(label, spend: spend, limit: info["max_budget"], reset: info["budget_reset_at"])
        var balance = String(format: "$%.2f spent", spend)
        if let cap = quotaNumber(info["max_budget"]), cap > 0 {
            balance += String(format: " / $%.2f", cap)
        }
        let quota = AccountQuota(windows: window.map { [$0] } ?? [], balance: balance)
        return snapshot(rows: [row("key", provider: "litellm", name: config.name, quota: quota, unavailable: blocked)],
                        summary: "\(config.name) · \(balance)")
    }

    private func omniRoute(_ json: Object) throws -> ServerSourceSnapshot {
        guard let allowed = json["allowed"] as? NSNumber, CFGetTypeID(allowed) == CFBooleanGetTypeID(),
              allowed.boolValue else { throw invalidReport }
        var rows: [(PoolAccount, AccountQuota)] = []
        if let personal = json["personal"] as? Object {
            let periods: [(String, String, Double)] = [("fiveHour", "5h", 18000), ("daily", "Daily", 86400), ("weekly", "Weekly", 604800)]
            let windows = periods.compactMap { key, label, seconds in
                budget(label, spend: personal[key + "SpentUsd"], limit: personal[key + "LimitUsd"],
                       reset: personal[key + "ResetAtIso"], duration: seconds)
            }
            if !windows.isEmpty {
                rows.append(row("key", provider: "omniroute", name: config.name, quota: AccountQuota(windows: windows)))
            }
        }
        var providers = json["providers"] as? [Object] ?? []
        if let primary = json["provider"] as? Object { providers.append(primary) }
        var seen: Set<String> = []
        for item in providers {
            guard let connection = item["connectionId"] as? String, !connection.isEmpty,
                  let provider = item["provider"] as? String, !provider.isEmpty,
                  let quotas = item["quotas"] as? Object else { continue }
            let windows = quotas.keys.sorted().compactMap { label -> QuotaWindow? in
                guard let value = quotas[label] as? Object, let remaining = Self.remaining(value) else { return nil }
                return QuotaWindow(label: label, remaining: min(100, max(0, remaining)),
                                   reset: quotaDate(value["resetAt"]), duration: nil)
            }
            guard !windows.isEmpty, seen.insert(connection).inserted else { continue }
            let quota = AccountQuota(windows: windows, plan: item["plan"] as? String)
            rows.append(row("connection:\(connection)", provider: provider,
                            name: "\(config.name) · \(ProviderKind(rawProvider: provider).displayName) \(connection.prefix(6))", quota: quota))
        }
        let detail = rows.isEmpty ? "No cached quotas" : "\(rows.count) quota snapshots"
        return snapshot(rows: rows, summary: "\(config.name) · \(detail)")
    }

    private static func remaining(_ value: Object) -> Double? {
        if let percent = quotaNumber(value["remainingPercentage"]) { return percent }
        if let percent = quotaNumber(value["usedPercentage"]) { return 100 - percent }
        let used = quotaNumber(value["used"])
        let left = quotaNumber(value["remaining"])
        if let total = quotaNumber(value["total"]), total > 0 {
            if let used, used >= 0 { return 100 * (1 - min(1, used / total)) }
            if let left, left >= 0 { return 100 * min(1, left / total) }
        }
        if let used, (0...100).contains(used) { return 100 - used }
        if let left, (0...100).contains(left) { return left }
        return nil
    }
}

private final class GatewayRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum CCSwitchUsage {
    static func read(path: String, period: UsagePeriod, now: Date) throws -> UsageOverview {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard result == SQLITE_OK, let db = handle else {
            throw SourceError.invalidResponse("Cannot open the CC Switch database for reading. Check the .db path.")
        }
        sqlite3_busy_timeout(db, 1000)
        // Only retained proxy traffic. Session imports can duplicate PoolBar's local scanner.
        // CC Switch's input_token_semantics distinguishes fresh, total and legacy inputs.
        let hasSemantics = sqlite3_table_column_metadata(db, nil, "proxy_request_logs", "input_token_semantics",
                                                        nil, nil, nil, nil, nil) == SQLITE_OK
        let semantics = hasSemantics ? "input_token_semantics" : "0"
        let query = """
        SELECT CAST(created_at / ?1 AS INTEGER), COUNT(*),
               SUM(CASE WHEN status_code BETWEEN 200 AND 299 THEN 1 ELSE 0 END),
               SUM(input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens -
                   CASE WHEN app_type NOT IN ('codex','gemini','grokbuild','agy') THEN 0
                        WHEN \(semantics) = 1 AND input_tokens >= cache_read_tokens + cache_creation_tokens
                             THEN cache_read_tokens + cache_creation_tokens
                        WHEN \(semantics) = 0 AND input_tokens >= cache_read_tokens THEN cache_read_tokens
                        ELSE 0 END),
               SUM(CAST(total_cost_usd AS REAL))
        FROM proxy_request_logs
        WHERE data_source = 'proxy' AND created_at BETWEEN ?2 AND ?3
          AND min(input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens) >= 0
        GROUP BY 1 ORDER BY 1
        """
        var statement: OpaquePointer?
        defer { if let statement { sqlite3_finalize(statement) } }
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw SourceError.invalidResponse("Unsupported CC Switch database. Expected proxy request logs with a data source.")
        }
        let end = Int64(now.timeIntervalSince1970)
        let bucket = Int64(period.bucketSeconds)
        sqlite3_bind_int64(stmt, 1, bucket)
        sqlite3_bind_int64(stmt, 2, end - Int64(period.seconds))
        sqlite3_bind_int64(stmt, 3, end)
        var requests = 0, successes = 0, tokens = 0
        var cost = 0.0
        var timeline: [(Date, Double)] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW, sqlite3_column_type(stmt, 3) == SQLITE_INTEGER,
                  let req = countSum([requests, Int(sqlite3_column_int64(stmt, 1))]),
                  let ok = countSum([successes, Int(sqlite3_column_int64(stmt, 2))]),
                  let total = countSum([tokens, Int(sqlite3_column_int64(stmt, 3))]) else {
                throw SourceError.invalidResponse("CC Switch statistics could not be read completely.")
            }
            let timestamp = min(end, sqlite3_column_int64(stmt, 0) * bucket + bucket - 1)
            timeline.append((Date(timeIntervalSince1970: Double(timestamp)), Double(total - tokens)))
            requests = req
            successes = ok
            tokens = total
            cost += sqlite3_column_double(stmt, 4)
        }
        return UsageOverview(totalRequests: requests, successCount: successes, failureCount: requests - successes,
                             canceledCount: 0, totalTokens: tokens, estimatedCost: cost.isFinite && cost >= 0 ? cost : nil,
                             pricedRequests: nil, timeline: timeline)
    }
}
