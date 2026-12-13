import Foundation
import SQLite3

// These gateways expose different kinds of telemetry. A report of past requests
// cannot establish that an account still exists or is available for routing.
struct GatewaySourceClient {
    typealias Object = [String: Any]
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
            let (usage, rows) = try CCSwitchUsage.read(path: endpoint, period: period, now: now)
            let detail = report(usage, period: period, rows: rows, scope: "\(period.shortLabel) · retained proxy requests")
            return snapshot(usage: (usage, detail))
        }
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration, delegate: GatewayRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        @Sendable func get<T>(_ path: String, as: T.Type) async throws -> T {
            guard let url = URL(string: endpoint + path) else { throw SourceError.invalidURL }
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if config.kind.requiresGatewayKey {
                guard let key, !key.isEmpty, !key.contains(where: \.isWhitespace) else {
                    throw SourceError.authFailed("Enter a valid \(config.kind.displayName) API key.")
                }
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await sourceData(session, for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 || (300..<400).contains(code) {
                switch config.kind {
                case .nineRouter: throw SourceError.authFailed("9router requires direct read access to usage statistics.")
                case .omniRoute: throw SourceError.authFailed("Check the OmniRoute key, Allow Usage Command or self:usage access.")
                default: throw SourceError.authFailed("Check the \(config.kind.displayName) base URL and API key.")
                }
            }
            guard (200..<300).contains(code) else {
                throw SourceError.server(code, "\(config.kind.displayName) report unavailable.")
            }
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? T else { throw invalidReport }
            return json
        }

        switch config.kind {
        case .liteLLM:
            let dates = liteRange(period, now: now)
            async let spend = try? get("/key/spend/report?start_date=\(dates.start)&end_date=\(dates.end)", as: [Object].self)
            do {
                let info = try await get("/key/info", as: Object.self)
                let detail = await spend.flatMap { liteUsage($0, period: period, now: now) }
                return try liteLLM(info, now: now, detail: detail)
            } catch {
                guard let detail = await spend.flatMap({ liteUsage($0, period: period, now: now) }) else { throw error }
                return snapshot(note: "\(detail.scope) · \(detail.total.tokens) tokens · budget unavailable", separateReport: detail)
            }
        case .omniRoute:
            // The key's self-service scope and Allow Usage Command are independent.
            async let raw = try? get("/api/v1/me/usage?range=\(period.codexLBTimeframe)", as: Object.self)
            var rows: [AccountRow] = []
            var issue: Error?
            do { rows = try omniRoute(await get("/api/usage/om-usage?format=json", as: Object.self)) }
            catch { issue = error }
            let usage = await raw.flatMap { try? omniUsage($0, period: period) }
            if let issue, usage == nil { throw issue }
            var byAccount: [String: AccountUsage] = [:]
            if let (overview, _) = usage {
                if !rows.contains(where: { $0.0.rawAccountID == "key" }) {
                    rows.insert(row("key", provider: "omniroute", name: config.name, quota: AccountQuota(windows: [])), at: 0)
                }
                byAccount[rows[0].0.id] = AccountUsage(requests: overview.totalRequests, failures: overview.failureCount,
                                                      tokens: overview.totalTokens)
            }
            let quotaCount = rows.filter { !$0.1.windows.isEmpty }.count
            let quotas = issue != nil ? "Quotas unavailable" : (quotaCount > 0 ? "\(quotaCount) quota snapshots" : "No cached quotas")
            return snapshot(rows: rows, usage: usage, byAccount: byAccount,
                            note: usage == nil ? "\(quotas) · key usage unavailable" : quotas)
        case .nineRouter:
            async let chart = try? get("/api/usage/chart?period=\(period.shortLabel)", as: [Object].self)
            let stats = try await get("/api/usage/stats?period=\(period.shortLabel)", as: Object.self)
            let usage = try await nineUsage(stats, chart: chart, period: period, now: now)
            return snapshot(usage: usage)
        case .openCodex:
            let end = Int64(now.timeIntervalSince1970 * 1000)
            async let pool = try? get("/api/quota-pool", as: Object.self)
            async let chart = period == .month ? nil : try? get(
                "/api/usage/timeline?hours=\(Int(period.seconds / 3600))&bucketMinutes=60&metric=total&aggregation=sum",
                as: Object.self)
            let stats = "/api/usage?since=\(end - Int64(period.seconds * 1000))&until=\(end)"
            let usage: (UsageOverview, GatewayUsageReport)
            do {
                let json = try await get(stats, as: Object.self)
                usage = try await openCodexUsage(json, chart: chart, period: period, now: now)
            } catch {
                guard let rows = await pool.flatMap({ openCodexRows($0, now: now) }), !rows.isEmpty else { throw error }
                return snapshot(rows: rows, note: "\(rows.count) cached accounts · usage unavailable")
            }
            let rows = await pool.flatMap { openCodexRows($0, now: now) }
            return snapshot(rows: rows ?? [], usage: usage, note: rows.map { "\($0.count) cached accounts" } ?? "Quotas unavailable")
        default: throw SourceError.invalidURL
        }
    }

    var invalidReport: SourceError {
        .invalidResponse("Unexpected \(config.kind.displayName) report. Check the source type, version and access settings.")
    }

    private typealias AccountRow = (PoolAccount, AccountQuota)

    private func snapshot(rows: [AccountRow] = [], usage: (UsageOverview, GatewayUsageReport)? = nil,
                          byAccount: [String: AccountUsage] = [:], note: String? = nil,
                          separateReport: GatewayUsageReport? = nil) -> ServerSourceSnapshot {
        var parts = [config.name]
        if let (overview, report) = usage {
            parts += [report.period, "\(overview.totalRequests) requests", "\(overview.totalTokens) tokens"]
        }
        if let note { parts.append(note) }
        return ServerSourceSnapshot(sourceID: config.id, accounts: rows.map(\.0),
                                    quotas: Dictionary(uniqueKeysWithValues: rows.map { ($0.0.id, $0.1) }),
                                    failedQuotaIDs: [], liveQuotasFetched: !rows.isEmpty, usageByAccount: byAccount,
                                    overview: usage?.0, serverVersion: nil, statusSummary: parts.joined(separator: " · "),
                                    gatewayUsage: usage?.1 ?? separateReport)
    }

    private func row(_ id: String, provider: String, name: String, quota: AccountQuota,
                     state: PoolAccountState? = nil) -> AccountRow {
        let depleted = quota.windows.contains { $0.remaining == 0 }
        let account = PoolAccount(
            id: "\(config.kind.rawValue):\(config.id):\(id)", sourceID: config.id, sourceKind: config.kind,
            sourceName: config.name, rawAccountID: id, authIndex: nil, accountID: nil,
            providerKind: ProviderKind(rawProvider: provider), displayName: name,
            detailSubtitle: "\(config.kind.displayName) · Read only", note: nil,
            disabled: state == .paused, requiresLogin: state == .reauthRequired, inCooldown: false, cooldownCount: 0,
            state: state ?? (depleted ? .quotaExceeded : .available),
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

    private func liteLLM(_ json: Object, now: Date, detail: GatewayUsageReport?) throws -> ServerSourceSnapshot {
        guard let info = json["info"] as? Object, let spend = quotaNumber(info["spend"]), spend >= 0 else { throw invalidReport }
        let status = (info["status"] as? String)?.lowercased()
        let expired = quotaDate(info["expires"]).map { $0 <= now } ?? false
        let blocked = expired || quotaBool(info["blocked"]) == true || (status != nil && status != "active")
        let title = label(info["budget_duration"]).map { "Budget \($0)" } ?? "Budget"
        let window = budget(title, spend: spend, limit: info["max_budget"], reset: info["budget_reset_at"])
        var balance = String(format: "$%.2f spent", spend)
        if let cap = quotaNumber(info["max_budget"]), cap > 0 {
            balance += String(format: " / $%.2f", cap)
        }
        var windows = window.map { [$0] } ?? []
        let usage = info["budget_limits_usage"] as? [String: Object] ?? [:]
        var seen = Set<String>()
        for limit in info["budget_limits"] as? [Object] ?? [] {
            guard let duration = label(limit["budget_duration"]), seen.insert(duration).inserted,
                  let current = usage[duration]?["current_spend"],
                  let extra = budget("Limit \(duration)", spend: current, limit: limit["max_budget"],
                                     reset: limit["budget_reset_at"]) else { continue }
            windows.append(extra)
        }
        let quota = AccountQuota(windows: windows, balance: balance)
        let account = row("key", provider: "litellm", name: config.name, quota: quota, state: blocked ? .unavailable : nil)
        let note = detail.map { "\($0.scope) · \($0.total.tokens) tokens" } ?? "Model spend unavailable"
        return snapshot(rows: [account], note: "\(balance) · \(note)", separateReport: detail)
    }

    private func omniRoute(_ json: Object) throws -> [AccountRow] {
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
            guard let connection = label(item["connectionId"]),
                  let provider = label(item["provider"]),
                  let quotas = item["quotas"] as? Object else { continue }
            let windows = quotas.keys.sorted().compactMap { label -> QuotaWindow? in
                guard self.label(label) != nil, let value = quotas[label] as? Object, let remaining = Self.remaining(value) else { return nil }
                return QuotaWindow(label: label, remaining: min(100, max(0, remaining)),
                                   reset: quotaDate(value["resetAt"]), duration: nil)
            }
            guard !windows.isEmpty, seen.insert(connection).inserted else { continue }
            let quota = AccountQuota(windows: windows, plan: label(item["plan"]))
            rows.append(row("connection:\(connection)", provider: provider,
                            name: "\(config.name) · \(ProviderKind(rawProvider: provider).displayName) \(connection.prefix(6))", quota: quota))
        }
        return rows
    }

    private func openCodexRows(_ json: Object, now: Date) -> [AccountRow]? {
        guard json["schema"] as? String == "ocx.quota-pool/1", let groups = json["providers"] as? [Object] else { return nil }
        var rows: [AccountRow] = []
        var seen = Set<String>()
        for group in groups {
            guard let provider = label(group["provider"]), let accounts = group["accounts"] as? [Object] else { continue }
            for item in accounts {
                guard item["provider"] as? String == provider, let ref = label(item["accountRef"]),
                      seen.insert(ref).inserted else { continue }
                let windows = (item["windows"] as? [Object] ?? []).compactMap { window -> QuotaWindow? in
                    let kind = window["kind"] as? String
                    // Model-specific limits cannot drive an account-wide low quota alert.
                    guard window["scopeModel"] == nil, let rawLabel = label(window["label"]) else { return nil }
                    let title = kind == "burst_5h" ? "5h" : (kind == "weekly" ? "Weekly" : rawLabel)
                    let reset = quotaDate(window["resetsAt"])
                    if let reset, reset <= now { return nil }
                    let pct: Double?
                    if quotaBool(window["exhausted"]) == true {
                        pct = 0
                    } else if let used = quotaNumber(window["usedPercent"]), used >= 0 {
                        pct = max(0, 100 - used)
                    } else if let used = quotaNumber(window["used"]), used >= 0,
                              let limit = quotaNumber(window["limit"]), limit > 0 {
                        pct = 100 * (1 - min(1, used / limit))
                    } else { return nil }
                    let duration = quotaNumber(window["windowSeconds"]).flatMap { (1...31_622_400).contains($0) ? $0 : nil }
                    return QuotaWindow(label: title, remaining: pct, reset: reset, duration: duration)
                }
                let state: PoolAccountState
                switch item["state"] as? String {
                case "available": state = .available
                case "exhausted": state = .quotaExceeded
                case "paused": state = .paused
                case "reauth": state = .reauthRequired
                default: state = .unknown
                }
                let quota = AccountQuota(windows: windows, plan: label(item["plan"]))
                let name = label(item["label"]) ?? String(ref.suffix(8))
                rows.append(row("ref:\(ref)", provider: provider, name: "\(config.name) · \(name)", quota: quota, state: state))
            }
        }
        return rows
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

enum CCSwitchUsage {
    static func detect(path: String = "~/.cc-switch/cc-switch.db") -> DetectedServerInfo? {
        guard let path = PoolSourceKind.ccSwitch.normalizedEndpoint(path),
              FileManager.default.isReadableFile(atPath: path) else { return nil }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_exec(db, """
                  SELECT created_at, app_type, provider_id, model, input_tokens, output_tokens, cache_read_tokens,
                         cache_creation_tokens, status_code, total_cost_usd, data_source FROM proxy_request_logs LIMIT 0
                  """, nil, nil, nil) == SQLITE_OK else { return nil }
        return DetectedServerInfo(kind: .ccSwitch, baseURL: path, suggestedName: "CC Switch",
                                  authRequired: false, guestAvailable: false, version: nil)
    }

    private struct Totals {
        var requests = 0, successes = 0, tokens = 0
        var cost = 0.0
        var metrics: GatewayUsageReport.Metrics {
            .init(requests: requests, tokens: tokens, costUSD: cost.isFinite && cost >= 0 ? cost : nil,
                  failures: requests - successes)
        }

        mutating func add(_ other: Totals) throws {
            guard let req = countSum([requests, other.requests]), let ok = countSum([successes, other.successes]),
                  let tok = countSum([tokens, other.tokens]) else {
                throw SourceError.invalidResponse("CC Switch usage exceeds the supported range.")
            }
            requests = req
            successes = ok
            tokens = tok
            cost += other.cost
        }
    }

    static func read(path: String, period: UsagePeriod, now: Date) throws -> (UsageOverview, [GatewayUsageReport.Row]) {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard result == SQLITE_OK, let db = handle else {
            throw SourceError.invalidResponse("Cannot open the CC Switch database for reading. Check the .db path.")
        }
        sqlite3_busy_timeout(db, 1000)
        // Only retained proxy traffic. Session imports can duplicate PoolBar's local scanner.
        // CC Switch's input_token_semantics distinguishes fresh, total and legacy inputs.
        func has(_ column: String, in table: String = "proxy_request_logs") -> Bool {
            sqlite3_table_column_metadata(db, nil, table, column, nil, nil, nil, nil, nil) == SQLITE_OK
        }
        let semantics = has("input_token_semantics") ? "input_token_semantics" : "0"
        let model = has("model") ? "logs.model" : "NULL"
        let provider = has("provider_id") ? "logs.provider_id" : "NULL"
        // A scalar lookup cannot multiply traffic even in a database with duplicate provider rows.
        let lookup = has("provider_id") && ["name", "id", "app_type"].allSatisfy { has($0, in: "providers") }
            ? "(SELECT name FROM providers p WHERE p.id = logs.provider_id AND p.app_type = logs.app_type LIMIT 1)"
            : "NULL"
        let query = """
        SELECT CAST(created_at / ?1 AS INTEGER), COUNT(*),
               SUM(CASE WHEN status_code BETWEEN 200 AND 299 THEN 1 ELSE 0 END),
               SUM(input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens -
                   CASE WHEN app_type NOT IN ('codex','gemini','grokbuild','agy') THEN 0
                        WHEN \(semantics) = 1 AND input_tokens >= cache_read_tokens + cache_creation_tokens
                             THEN cache_read_tokens + cache_creation_tokens
                        WHEN \(semantics) = 0 AND input_tokens >= cache_read_tokens THEN cache_read_tokens
                        ELSE 0 END),
               SUM(CAST(total_cost_usd AS REAL)), app_type, \(provider), \(model), \(lookup)
        FROM proxy_request_logs logs
        WHERE data_source = 'proxy' AND created_at BETWEEN ?2 AND ?3
          AND min(input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens) >= 0
        GROUP BY 1, 6, 7, 8 ORDER BY 1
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
        var total = Totals()
        var providers: [String: Totals] = [:]
        var models: [String: Totals] = [:]
        var timeline: [(date: Date, tokens: Double)] = []
        func text(_ index: Int32) -> String? {
            guard let raw = sqlite3_column_text(stmt, index) else { return nil }
            let name = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.utf8.count <= 256, !name.lowercased().hasPrefix("sk-"),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return name
        }
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW, sqlite3_column_type(stmt, 3) == SQLITE_INTEGER else {
                throw SourceError.invalidResponse("CC Switch statistics could not be read completely.")
            }
            let group = Totals(requests: Int(sqlite3_column_int64(stmt, 1)), successes: Int(sqlite3_column_int64(stmt, 2)),
                               tokens: Int(sqlite3_column_int64(stmt, 3)), cost: sqlite3_column_double(stmt, 4))
            try total.add(group)
            let app = text(5) ?? "Unknown"
            let name = text(8) ?? text(6).map { String($0.prefix(8)) }
            let title = name.map { "\(app) · \($0)" } ?? app
            try providers[title, default: Totals()].add(group)
            if let model = text(7) { try models[model, default: Totals()].add(group) }
            let timestamp = min(end, sqlite3_column_int64(stmt, 0) * bucket + bucket - 1)
            let time = Date(timeIntervalSince1970: Double(timestamp))
            if timeline.last?.date == time {
                timeline[timeline.count - 1].tokens += Double(group.tokens)
            } else {
                timeline.append((time, Double(group.tokens)))
            }
        }
        let usage = UsageOverview(totalRequests: total.requests, successCount: total.successes,
                                  failureCount: total.requests - total.successes, canceledCount: 0,
                                  totalTokens: total.tokens, estimatedCost: total.metrics.costUSD,
                                  pricedRequests: nil, timeline: timeline)
        let rows = providers.map { GatewayUsageReport.Row(dimension: .provider, label: $0.key, metrics: $0.value.metrics) }
            + models.map { GatewayUsageReport.Row(dimension: .model, label: $0.key, metrics: $0.value.metrics) }
        return (usage, rows)
    }
}
