import Foundation

// MARK: - Server Source Errors & Snapshots

enum SourceError: LocalizedError {
    case invalidURL
    case loginRequired(String)
    case authFailed(String)
    case totpRequired
    case server(Int, String)
    case invalidResponse(String)
    case localNetworkBlocked(String)
    case signingIn(String)

    var errorDescription: String? {
        switch self {
        case .signingIn(let name):
            return "\(name): signing in… the server is slow to accept the login."
        case .invalidURL: return "Invalid server URL."
        case .loginRequired(let name): return "\(name): password required (click Edit)."
        case .authFailed(let detail): return detail
        case .totpRequired: return "TOTP code required."
        case .server(let code, let message): return "HTTP \(code): \(message)"
        case .invalidResponse(let message): return message
        case .localNetworkBlocked(let host):
            return "Can't reach \(host): macOS Local Network access is blocked for PoolBar. Allow it in Privacy & Security › Local Network."
        }
    }
}

func isLocalNetworkBlockedError(_ error: Error) -> Bool {
    guard let sourceError = error as? SourceError, case .localNetworkBlocked = sourceError else { return false }
    return true
}

func sourceData(_ session: URLSession, for request: URLRequest) async throws -> (Data, URLResponse) {
    do {
        return try await session.data(for: request)
    } catch let error where isLocalNetworkAccessDenied(error, host: request.url?.host) {
        throw SourceError.localNetworkBlocked(request.url?.host ?? "the server")
    }
}

struct ServerSourceSnapshot {
    let sourceID: String
    let accounts: [PoolAccount]
    let quotas: [String: AccountQuota]
    /// Accounts whose quota comes only from traffic headers (a few windows, no balance).
    var partialQuotaIDs: Set<String> = []
    let failedQuotaIDs: Set<String>
    let liveQuotasFetched: Bool
    let usageByAccount: [String: AccountUsage]
    let overview: UsageOverview?
    /// The server is still counting, so there are no usage numbers yet.
    var usagePending = false
    let serverVersion: String?
    let statusSummary: String
    var gatewayUsage: GatewayUsageReport?
}

struct ServerConnectionTestResult {
    let version: String?
    let accountCount: Int
    let summary: String
}

struct ServerOAuthSession {
    let sourceID: String
    let sourceKind: PoolSourceKind
    let provider: String
    let authURL: URL
    let state: String? // EasyCLIProxyAPI state
    let flowID: String? // codex-lb flowId
    let deviceAuthID: String? // codex-lb deviceAuthId
    let userCode: String?
    let revision: Int?
}

// MARK: - EasyCLIProxyAPI Source Client

final class EasyCLIProxyAPIClient: @unchecked Sendable {
    let config: PoolServerSourceConfig
    private let baseURL: URL
    private let session: URLSession
    private let lock = NSLock()
    private var authenticated = false
    private var authEpoch: UInt64 = 0
    private var cachedVersion: String?
    private var cachedConnection: (revision: Int, remote: Bool)?
    private var claudeRateLimit: (until: Date, accountID: String)?
    var claudeBackoff: TimeInterval = 180
    private var claudeProfileFetchedAt: [String: Date] = [:]
    private var claudeProfileCache: [String: [String: Any]] = [:]
    private var claudeLivePlan: [String: String] = [:]
    private static let claudeProfileTTL: TimeInterval = 600
    // The usage-statistics RPCs (get_usage_analysis / get_usage_overview) can take 5-15 s on the
    // server. They run in the background and are served from this cache so they never hold up the
    // account list and quotas.
    private var usageStats: (key: String, at: Date, upstream: [String: Any]?, overview: [String: Any]?)?
    private var usageStatsTask: (key: String, id: UUID, task: Task<Void, Never>)?
    private var usageStatsHandler: (@Sendable () -> Void)?
    private let cookieStorage: HTTPCookieStorage?
    private var loginTask: Task<String?, Error>?
    /// EasyCLIProxyAPI's /api/auth/login can take 40 s or more. Logins run in the background with a
    /// generous timeout, a refresh waits only briefly for one, and the session cookie is kept across
    /// app launches so a restart does not have to log in again.
    private static let loginTimeout: TimeInterval = 120
    private static let loginWaitBudget: TimeInterval = 4
    private var usageStatsFailure: (key: String, at: Date)?
    private static let usageStatsTTL: TimeInterval = 300
    private static let usageStatsRetryAfterFailure: TimeInterval = 120
    private static let usageStatsTimeout: TimeInterval = 90
    private static let usageStatsWaitBudget: TimeInterval = 1.5
    // get_core_models only feeds the "N models" status text but can take 5-15 s, so it is cached too.
    private var modelCount: (at: Date, count: Int?)?
    private var modelCountInFlight = false
    private static let modelCountTTL: TimeInterval = 600

    init(config: PoolServerSourceConfig, sessionConfiguration: URLSessionConfiguration = .ephemeral) throws {
        guard let normalized = normalizeServerURL(config.baseURL), let url = URL(string: normalized) else {
            throw SourceError.invalidURL
        }
        self.config = config
        self.baseURL = url
        let cfg = sessionConfiguration
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 130
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        cfg.httpMaximumConnectionsPerHost = 6
        self.cookieStorage = cfg.httpCookieStorage
        for cookie in Self.loadSessionCookies(for: config.id) { cfg.httpCookieStorage?.setCookie(cookie) }
        self.session = URLSession(configuration: cfg)
    }

    static func sessionCookieKey(for sourceID: String) -> String { "server.cpa.session.\(sourceID)" }

    private static func loadSessionCookies(for sourceID: String) -> [HTTPCookie] {
        guard let raw = PoolBarKeychain.read(account: sessionCookieKey(for: sourceID)),
              let items = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]] else { return [] }
        let now = Date()
        return items.compactMap { item in
            guard let name = item["name"] as? String, let value = item["value"] as? String,
                  let domain = item["domain"] as? String else { return nil }
            var props: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain,
                                                       .path: item["path"] as? String ?? "/"]
            if let exp = item["expires"] as? Double {
                let date = Date(timeIntervalSince1970: exp)
                if date <= now { return nil }
                props[.expires] = date
            }
            if item["secure"] as? Bool == true { props[.secure] = "TRUE" }
            return HTTPCookie(properties: props)
        }
    }

    private func persistSessionCookies() {
        let cookies = cookieStorage?.cookies(for: baseURL) ?? []
        guard !cookies.isEmpty else { return }
        let items: [[String: Any]] = cookies.map { c in
            var item: [String: Any] = ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path, "secure": c.isSecure]
            if let exp = c.expiresDate { item["expires"] = exp.timeIntervalSince1970 }
            return item
        }
        if let data = try? JSONSerialization.data(withJSONObject: items), let text = String(data: data, encoding: .utf8) {
            PoolBarKeychain.save(text, account: Self.sessionCookieKey(for: config.id))
        }
    }

    static func passwordKey(for sourceID: String) -> String { "server.cpa.password.\(sourceID)" }

    func invalidate() { session.invalidateAndCancel() }

    func resetAuth(ifEpochMatches expectedEpoch: UInt64? = nil) {
        lock.withLock {
            if let expectedEpoch, expectedEpoch != authEpoch { return }
            authenticated = false
            cachedConnection = nil
            authEpoch &+= 1
        }
        PoolBarKeychain.delete(account: Self.sessionCookieKey(for: config.id))
    }

    func testConnection(password: String? = nil) async throws -> ServerConnectionTestResult {
        resetAuth()
        let version = try await ensureAuthenticated(password: password, forceLogin: true)
        let target = try await connection(forceRefresh: true)
        let rev = target.remote ? target.revision : nil
        let credResp = try await management("/credentials", revision: rev)
        let count = (credResp["files"] as? [[String: Any]] ?? []).count
        let verText = version.map { "v\($0)" } ?? "connected"
        return ServerConnectionTestResult(
            version: version,
            accountCount: count,
            summary: "EasyCLIProxyAPI \(verText) · \(count) account(s)"
        )
    }

    func ensureAuthenticated(password: String? = nil, forceLogin: Bool = false, waitForLogin: Bool = false) async throws -> String? {
        if !forceLogin {
            let cached = lock.withLock { (authenticated, cachedVersion) }
            if cached.0 { return cached.1 }
        }
        // Explicit logins (Settings › Test, password changes) wait for the result.
        if password != nil || forceLogin {
            return try await performLogin(password: password, forceLogin: forceLogin)
        }
        // Refreshes start (or join) one background login and give it a short head start.
        let task: Task<String?, Error> = lock.withLock {
            if let running = loginTask { return running }
            let created = Task { [weak self] () -> String? in
                guard let self else { return nil }
                defer { self.lock.withLock { self.loginTask = nil } }
                let version = try await self.performLogin(password: nil, forceLogin: false)
                self.lock.withLock { self.usageStatsHandler }?()
                return version
            }
            loginTask = created
            return created
        }
        if waitForLogin { return try await task.value }
        let deadline = Date().addingTimeInterval(Self.loginWaitBudget)
        while Date() < deadline, lock.withLock({ loginTask != nil && !authenticated }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let state = lock.withLock { (authenticated, cachedVersion, loginTask != nil) }
        if state.0 { return state.1 }
        if state.2 { throw SourceError.signingIn(config.name) }
        return try await task.value
    }

    private func performLogin(password: String?, forceLogin: Bool) async throws -> String? {
        let status = try await send(path: "/api/auth/status", method: "GET")
        guard let auth = status as? [String: Any] else { throw SourceError.invalidResponse("Invalid auth status") }
        let version = auth["version"] as? String
        if auth["authRequired"] as? Bool == false || (!forceLogin && auth["authenticated"] as? Bool == true) {
            lock.withLock { authenticated = true; authEpoch &+= 1; cachedVersion = version }
            return version
        }
        let pw = password ?? PoolBarKeychain.read(account: Self.passwordKey(for: config.id))
        guard let pw, !pw.isEmpty else { throw SourceError.loginRequired(config.name) }
        let resp = try await send(path: "/api/auth/login", method: "POST", body: ["password": pw, "remember": true], timeout: Self.loginTimeout)
        guard (resp as? [String: Any])?["ok"] as? Bool == true else {
            let errMsg = ((resp as? [String: Any])?["error"] as? String) ?? "Invalid password"
            throw SourceError.authFailed(errMsg)
        }
        lock.withLock { authenticated = true; authEpoch &+= 1; cachedVersion = version }
        persistSessionCookies()
        return version
    }

    private func connection(forceRefresh: Bool = false) async throws -> (revision: Int, remote: Bool) {
        if !forceRefresh, let cached = lock.withLock({ cachedConnection }) { return cached }
        let state = try await rpcObject("get_cpa_connection")
        guard let revision = state["revision"] as? Int else { throw SourceError.invalidResponse("CPA connection") }
        let value = (revision, state["remoteActive"] as? Bool == true)
        lock.withLock { cachedConnection = value }
        return value
    }

    /// `since` holds the time of the last direct answer per account ID. Traffic headers older than this would roll the numbers back.
    func fetchSnapshot(period: UsagePeriod, includeQuotas: Bool, waitForUsage: Bool = false, since: [String: Date] = [:]) async throws -> ServerSourceSnapshot {
        let version = try await ensureAuthenticated(waitForLogin: waitForUsage)
        let target = try await connection(forceRefresh: true)
        let managementRevision = target.remote ? target.revision : nil
        let end = Date()
        let args: [String: Any] = ["targetRevision": target.revision, "query": period.easyCPAQuery(ending: end)]

        let statsKey = "\(target.revision)|\(period.rawValue)"
        let statsTask = startUsageStatsRefreshIfNeeded(key: statsKey, args: args)
        async let credTask = management("/credentials", revision: managementRevision)
        startModelCountRefreshIfNeeded(revision: managementRevision)
        async let coreTask = try? rpcObject("get_core_status")

        let files = Self.accountFiles(in: try await credTask)
        let accounts: [PoolAccount] = files.enumerated().map { idx, file in
            parseAccount(from: file, position: idx)
        }

        // Extract live rate-limit headers already captured by EasyCLIProxyAPI from proxied traffic.
        var quotas: [String: AccountQuota] = [:]
        for (acct, file) in zip(accounts, files) {
            // The plan stored on the server can be stale (e.g. Pro after an upgrade); prefer the last live-verified one.
            let knownPlan = acct.authIndex.flatMap { idx in lock.withLock { claudeLivePlan[idx] } } ?? acct.plan
            quotas[acct.id] = parseEasyCPAEmbeddedQuota(from: file, plan: knownPlan, since: since[acct.id] ?? .distantPast)
            quotas[acct.id]?.readAt = since[acct.id]
        }

        var failedQuotaIDs: Set<String> = []
        var liveAttempted = 0
        var liveIDs: Set<String> = []
        func take(_ quota: AccountQuota, for id: String) {
            // An answer without limits must not hide the newer ones from the traffic headers.
            guard !quota.windows.isEmpty || quotas[id] == nil else { return }
            quotas[id] = quota
            quotas[id]?.readAt = end
            liveIDs.insert(id)
        }
        if includeQuotas {
            let activeAccounts = accounts.filter { !$0.disabled && $0.authIndex != nil }
            let claudeAccounts = activeAccounts.filter { $0.providerKind == .claude }
            let otherAccounts = activeAccounts.filter { $0.providerKind != .claude }

            for offset in stride(from: 0, to: otherAccounts.count, by: 4) {
                let batch = Array(otherAccounts.dropFirst(offset).prefix(4))
                liveAttempted += batch.count
                await withTaskGroup(of: (String, AccountQuota?, Bool).self) { group in
                    for acct in batch {
                        group.addTask {
                            do {
                                let q = try await self.fetchQuota(for: acct, revision: managementRevision)
                                return (acct.id, q, false)
                            } catch {
                                return (acct.id, nil, true)
                            }
                        }
                    }
                    for await (id, q, failed) in group {
                        if let q {
                            take(q, for: id)
                        } else if failed && quotas[id] == nil {
                            failedQuotaIDs.insert(id)
                        }
                    }
                }
            }

            // Pace Claude /api/oauth/usage probes sequentially and back off immediately on HTTP 429
            // so we never trigger Anthropic rate-limit bursts across accounts on the same server IP.
            let rateLimit = lock.withLock { claudeRateLimit }
            if rateLimit.map({ Date() >= $0.until }) ?? true {
                // Start behind the account that hit the limit, or it would block the ones after it every time.
                let start = claudeAccounts.firstIndex { $0.id == rateLimit?.accountID }.map { $0 + 1 } ?? 0
                for (index, acct) in (claudeAccounts[start...] + claudeAccounts[..<start]).enumerated() {
                    if index > 0 {
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    liveAttempted += 1
                    do {
                        if let q = try await self.fetchQuota(for: acct, revision: managementRevision) {
                            take(q, for: acct.id)
                        }
                    } catch SourceError.server(429, _) {
                        lock.withLock { claudeRateLimit = (Date().addingTimeInterval(claudeBackoff), acct.id) }
                        if quotas[acct.id] == nil {
                            failedQuotaIDs.insert(acct.id)
                        }
                        break
                    } catch {
                        if quotas[acct.id] == nil {
                            failedQuotaIDs.insert(acct.id)
                        }
                    }
                }
            }
        }
        let liveQuotasFetched = !includeQuotas || liveAttempted == 0 || !liveIDs.isEmpty

        // A one-shot usage command exits after printing. Join the bounded RPCs instead
        // of returning local log totals while the server is still computing its reply.
        if waitForUsage {
            await statsTask?.value
        } else {
            let statsDeadline = Date().addingTimeInterval(Self.usageStatsWaitBudget)
            while Date() < statsDeadline, lock.withLock({ usageStatsTask?.key == statsKey && usageStats?.key != statsKey }) {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        let (stats, counting) = lock.withLock { (usageStats?.key == statsKey ? usageStats : nil, usageStatsTask?.key == statsKey) }
        var usageByAuth: [String: AccountUsage] = [:]
        if let categories = stats?.upstream?["upstreams"] as? [[String: Any]] {
            for cat in categories {
                guard let key = cat["key"] as? String, key.hasPrefix("auth:"),
                      let usage = AccountUsage(json: cat) else { continue }
                usageByAuth[String(key.dropFirst(5))] = usage
            }
        }
        var usageByAccountID: [String: AccountUsage] = [:]
        for acct in accounts {
            if let authIndex = acct.authIndex, let u = usageByAuth[authIndex] {
                usageByAccountID[acct.id] = u
            }
        }
        let overview = stats?.overview.flatMap(Self.parseOverview)
        let coreResp = await coreTask
        let running = target.remote || coreResp?["running"] as? Bool == true
        let modelCount: Int? = lock.withLock { self.modelCount?.count }
        let statusParts = [
            version.map { "EasyCLIProxyAPI v\($0)" },
            running ? "Running" : "Stopped",
            modelCount.map { "\($0) models" },
        ].compactMap { $0 }

        return ServerSourceSnapshot(
            sourceID: config.id,
            accounts: accounts,
            quotas: quotas,
            partialQuotaIDs: Set(quotas.keys).subtracting(liveIDs),
            failedQuotaIDs: failedQuotaIDs,
            liveQuotasFetched: liveQuotasFetched,
            usageByAccount: usageByAccountID,
            overview: overview,
            usagePending: stats == nil && counting,
            serverVersion: version,
            statusSummary: statusParts.joined(separator: " · ")
        )
    }

    private static func accountFiles(in credentials: [String: Any]) -> [[String: Any]] {
        (credentials["files"] as? [[String: Any]] ?? []).filter { file in
            let name = (file["name"] as? String ?? "").lowercased()
            let source = (file["source"] as? String ?? "").lowercased()
            let kinds = ["account_type", "auth_kind", "authKind"].compactMap { file[$0] as? String }
            return name.hasSuffix(".json") && (source.isEmpty || source == "file")
                && file["runtime_only"] as? Bool != true && file["runtimeOnly"] as? Bool != true
                && !kinds.contains { $0.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "") == "apikey" }
        }
    }

    /// One account as the server has it now, with its limits read from the provider for this call.
    func liveQuota(accountID: String) async throws -> (account: PoolAccount, quota: AccountQuota) {
        _ = try await ensureAuthenticated(waitForLogin: true)
        let target = try await connection(forceRefresh: true)
        let revision = target.remote ? target.revision : nil
        let files = Self.accountFiles(in: try await management("/credentials", revision: revision))
        guard let account = files.enumerated().lazy.map({ self.parseAccount(from: $1, position: $0) }).first(where: { $0.id == accountID }) else {
            throw SourceError.invalidResponse("The account is no longer on \(config.name).")
        }
        guard let quota = try await fetchQuota(for: account, revision: revision) else {
            throw SourceError.invalidResponse("\(config.name) got no limits for this account.")
        }
        return (account, quota)
    }

    /// Called when a background statistics fetch lands for a key that had no cached numbers yet
    /// (first load or a new usage period), so the owner can redraw without waiting for its timer.
    func setUsageStatsUpdatedHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { usageStatsHandler = handler }
    }

    private func startUsageStatsRefreshIfNeeded(key: String, args: [String: Any]) -> Task<Void, Never>? {
        // A period switch must never join (or inherit the retry delay of) another period.
        var superseded: Task<Void, Never>?
        defer { superseded?.cancel() }
        return lock.withLock {
            if let current = usageStatsTask, current.key == key { return current.task }
            superseded = usageStatsTask?.task
            usageStatsTask = nil
            if let cached = usageStats, cached.key == key, Date().timeIntervalSince(cached.at) < Self.usageStatsTTL { return nil }
            if let failure = usageStatsFailure, failure.key == key,
               Date().timeIntervalSince(failure.at) < Self.usageStatsRetryAfterFailure { return nil }
            let id = UUID()
            let task = Task { [weak self] in
                guard let self else { return }
                await self.refreshUsageStats(key: key, id: id, args: args)
            }
            usageStatsTask = (key, id, task)
            return task
        }
    }

    private func refreshUsageStats(key: String, id: UUID, args: [String: Any]) async {
        nonisolated(unsafe) let requestArgs = args
        async let upstream = try? rpcObject("get_usage_analysis", args: requestArgs, timeout: Self.usageStatsTimeout)
        async let overview = try? rpcObject("get_usage_overview", args: requestArgs, timeout: Self.usageStatsTimeout)
        let (u, o) = await (upstream, overview)
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard usageStatsTask?.id == id else { return nil }
            usageStatsTask = nil
            guard u != nil || o != nil else { usageStatsFailure = (key, Date()); return nil }
            usageStatsFailure = nil
            let previous = usageStats?.key == key ? usageStats : nil
            usageStats = (key, Date(), u ?? previous?.upstream, o ?? previous?.overview)
            return previous == nil ? usageStatsHandler : nil
        }
        handler?()
    }

    private func startModelCountRefreshIfNeeded(revision: Int?) {
        let shouldStart: Bool = lock.withLock {
            if modelCountInFlight { return false }
            if let cached = modelCount, Date().timeIntervalSince(cached.at) < Self.modelCountTTL { return false }
            modelCountInFlight = true
            return true
        }
        guard shouldStart else { return }
        Task { [weak self] in
            guard let self else { return }
            let resp = try? await self.rpc("get_core_models", args: revision.map { ["targetRevision": $0] } ?? [:], timeout: 60)
            let count: Int? = (resp as? [Any])?.count
                ?? ((resp as? [String: Any]).flatMap { ($0["models"] ?? $0["data"]) as? [Any] })?.count
            self.lock.withLock {
                self.modelCountInFlight = false
                // On failure keep the old count and try again in about two minutes.
                self.modelCount = resp != nil ? (Date(), count)
                    : (Date().addingTimeInterval(-(Self.modelCountTTL - 120)), self.modelCount?.count)
            }
        }
    }

    /// Nil when PoolBar cannot ask for the limits of this account.
    func fetchQuota(for account: PoolAccount, revision: Int? = nil) async throws -> AccountQuota? {
        guard !account.disabled, let index = account.authIndex else { return nil }
        let rev: Int?
        if let revision { rev = revision } else {
            let target = try await connection()
            rev = target.remote ? target.revision : nil
        }
        if let plugin = account.quotaPlugin {
            let json = try await management("/plugins/\(plugin)/quota", revision: rev, method: "POST", body: ["auth_index": index])
            return AccountQuota(provider: "plugin", json: json)
        }
        var header = ["Authorization": "Bearer $TOKEN$", "Accept": "application/json"]
        if account.providerKind == .gemini || account.providerKind == .antigravity {
            // Google Cloud Code quota summary; CLIProxyAPI substitutes the stored OAuth token for $TOKEN$.
            header["Content-Type"] = "application/json"
            var lastCode = 0
            var empty: AccountQuota?
            for endpoint in [
                "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
                "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
            ] {
                guard let (code, json) = try? await apiCallPOST(index: index, url: endpoint, header: header, data: "{}", revision: rev, timeoutMs: 10_000) else { continue }
                lastCode = code
                if (200..<300).contains(code), let json {
                    let quota = AccountQuota(provider: account.providerKind.rawIdentifier, json: json)
                    guard quota.windows.isEmpty else { return quota }
                    empty = quota
                }
            }
            if let empty { return empty }
            throw SourceError.server(lastCode, "Quota unavailable")
        }
        let url: String
        switch account.providerKind {
        case .claude:
            url = "https://api.anthropic.com/api/oauth/usage?cedar_ember=1"
            header["anthropic-beta"] = "oauth-2025-04-20"
            header["User-Agent"] = "claude-cli/2.1.321 (external, cli)"
        case .codex:
            url = "https://chatgpt.com/backend-api/wham/usage"
            if let aid = account.accountID { header["ChatGPT-Account-Id"] = aid }
            header["User-Agent"] = "codex-tui"
        case .copilot:
            url = "https://api.github.com/copilot_internal/user"
            header["User-Agent"] = "copilot/1.0.117"
        case .kimi:
            url = "https://api.kimi.com/coding/v1/usages"
            header["X-Msh-Platform"] = "poolbar"
        case .grok:
            url = grokBillingURL + "?format=credits"
            header["x-xai-token-auth"] = "xai-grok-cli"
            header["x-grok-client-version"] = "0.2.91"
        case .zcode:
            url = "https://api.z.ai/api/monitor/usage/quota/limit"
            header["Authorization"] = "$TOKEN$"
        default:
            return nil
        }
        let reqHeaders = header
        var codexCreditHeaders = header
        codexCreditHeaders["OpenAI-Beta"] = "codex-1"
        codexCreditHeaders["Originator"] = "Codex Desktop"
        let finalCreditHeaders = codexCreditHeaders

        async let usageTask = apiCallGET(index: index, url: url, header: reqHeaders, revision: rev)
        // Read the live Claude profile, but at most once per profile TTL per account: the plan
        // stored on the server goes stale after an upgrade, yet an extra Anthropic call on every
        // refresh doubles the traffic and trips HTTP 429, which drops the reset-credit data.
        let needsProfile = account.providerKind == .claude && lock.withLock {
            Date().timeIntervalSince(claudeProfileFetchedAt[index] ?? .distantPast) >= Self.claudeProfileTTL
        }
        if needsProfile { lock.withLock { claudeProfileFetchedAt[index] = Date() } }
        async let claudeProfileTask: [String: Any]? = needsProfile
            ? (try? await apiCallGET(index: index, url: "https://api.anthropic.com/api/oauth/profile", header: reqHeaders, revision: rev))
            : nil
        async let codexCreditsTask: [String: Any]? = account.providerKind == .codex
            ? (try? await apiCallGET(index: index, url: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits", header: finalCreditHeaders, revision: rev))
            : nil
        async let grokMonthlyTask: [String: Any]? = account.providerKind == .grok
            ? (try? await apiCallGET(index: index, url: grokBillingURL, header: reqHeaders, revision: rev))
            : nil

        var quotaJSON = try await usageTask
        if let profile = await claudeProfileTask {
            lock.withLock { claudeProfileCache[index] = profile }
            quotaJSON["claude_profile"] = profile
        } else if account.providerKind == .claude, let cached = lock.withLock({ claudeProfileCache[index] }) {
            quotaJSON["claude_profile"] = cached
        }
        if let credits = await codexCreditsTask { quotaJSON["rate_limit_reset_credits"] = credits }
        if let monthly = await grokMonthlyTask { quotaJSON["monthly_billing"] = monthly }
        let rawQuota = AccountQuota(provider: account.providerKind.rawIdentifier, json: quotaJSON)
        if account.providerKind == .claude, quotaJSON["claude_profile"] != nil, let livePlan = rawQuota.plan {
            lock.withLock { claudeLivePlan[index] = livePlan }
        }
        return rawQuota.plan == nil && account.plan != nil
            ? AccountQuota(
                windows: rawQuota.windows,
                plan: account.plan,
                balance: rawQuota.balance,
                resetCredits: rawQuota.resetCredits,
                creditExpiry: rawQuota.creditExpiry,
                resetOptions: rawQuota.resetOptions
            )
            : rawQuota
    }

    func consumeQuotaReset(for account: PoolAccount, option: QuotaResetOption, requestID: String) async throws -> String {
        guard !account.disabled, let index = account.authIndex else {
            throw SourceError.invalidResponse("Account is disabled or missing auth index.")
        }
        _ = try await ensureAuthenticated()
        let target = try await connection()
        let rev = target.remote ? target.revision : nil

        let summary: String
        switch option.kind {
        case .claudeGrant(let grantID, let cachedOrgID, _, _):
            let claudeHeaders = [
                "Authorization": "Bearer $TOKEN$",
                "Accept": "application/json",
                "Content-Type": "application/json",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-cli/2.1.321 (external, cli)",
            ]
            let orgID: String
            if let cachedOrgID, !cachedOrgID.isEmpty {
                orgID = cachedOrgID.lowercased()
            } else {
                let profile = try await apiCallGET(index: index, url: "https://api.anthropic.com/api/oauth/profile", header: claudeHeaders, revision: rev)
                guard let uuid = ((profile["organization"] as? [String: Any])?["uuid"] as? String)?.lowercased(), !uuid.isEmpty else {
                    throw SourceError.invalidResponse("Missing Claude organization UUID.")
                }
                orgID = uuid
            }
            let bodyData = try JSONSerialization.data(withJSONObject: [
                "program": "cedar_ember",
                "grant_id": grantID,
                "request_id": requestID,
            ])
            let (code, json) = try await apiCallPOST(
                index: index,
                url: "https://api.anthropic.com/api/organizations/\(percentEncodeQueryComponent(orgID))/reset_rate_limits",
                header: claudeHeaders,
                data: String(decoding: bodyData, as: UTF8.self),
                revision: rev,
                timeoutMs: 25_000
            )
            if code == 429 { throw SourceError.server(429, "Rate limited by Anthropic.") }
            if code == 401 || code == 403 { throw SourceError.server(code, "Authentication rejected by Anthropic.") }
            guard (200..<300).contains(code) else { throw SourceError.server(code, "Reset failed") }
            let result = (json?["result"] as? String ?? "").lowercased()
            switch result {
            case "reset": summary = "\(option.shortTitle) applied (\(option.detailText))."
            case "already_used": throw ResetCreditNotUsed(errorDescription: "This reset grant was already redeemed.", alreadyUsed: true)
            default: throw SourceError.invalidResponse("Reset returned: \(result.isEmpty ? "unknown" : result)")
            }

        case .codexCredit(let creditID):
            var headers = [
                "Authorization": "Bearer $TOKEN$",
                "Accept": "application/json",
                "Content-Type": "application/json",
                "User-Agent": "codex-tui",
                "OpenAI-Beta": "codex-1",
                "Originator": "Codex Desktop",
            ]
            if let accountID = account.accountID, !accountID.isEmpty {
                headers["ChatGPT-Account-Id"] = accountID
            }
            var payload: [String: Any] = ["redeem_request_id": requestID]
            if let creditID, !creditID.isEmpty { payload["credit_id"] = creditID }
            let bodyData = try JSONSerialization.data(withJSONObject: payload)
            let (code, json) = try await apiCallPOST(
                index: index,
                url: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume",
                header: headers,
                data: String(decoding: bodyData, as: UTF8.self),
                revision: rev,
                timeoutMs: 25_000
            )
            guard (200..<300).contains(code) else { throw SourceError.server(code, "Codex reset credit failed") }
            summary = try codexResetMessage(json)

        case .codexLBCredit:
            throw SourceError.invalidResponse("Unsupported reset kind.")
        }

        try? await resetCooldown(for: account)
        return summary
    }

    func modifyCredential(for account: PoolAccount, path: String, fields: [String: Any]) async throws {
        _ = try await ensureAuthenticated()
        let target = try await connection()
        let rev = target.remote ? target.revision : nil
        var body = fields
        body["name"] = account.rawAccountID
        if path == "/credentials/status", let idx = account.authIndex { body["auth_index"] = idx }
        _ = try await management(path, revision: rev, method: "PATCH", body: body)
    }

    func refreshToken(for account: PoolAccount) async throws {
        _ = try await ensureAuthenticated()
        let target = try await connection()
        let rev = target.remote ? target.revision : nil
        var body: [String: Any] = ["name": account.rawAccountID]
        if let idx = account.authIndex { body["auth_index"] = idx }
        let res = try await management("/credentials/refresh", revision: rev, method: "POST", body: body, timeoutMs: 60_000)
        if res["refreshed"] as? Bool == false || res["ok"] as? Bool == false {
            throw SourceError.invalidResponse((res["error"] as? String) ?? "Token refresh failed")
        }
    }

    func resetCooldown(for account: PoolAccount) async throws {
        guard let idx = account.authIndex else { throw SourceError.invalidResponse("Missing auth index") }
        _ = try await ensureAuthenticated()
        let target = try await connection()
        let rev = target.remote ? target.revision : nil
        let res = try await management("/routing/cooldown/reset", revision: rev, method: "POST", body: ["auth_index": idx])
        if res["ok"] as? Bool == false || ((res["status"] as? String).map { $0 != "ok" } ?? false) {
            throw SourceError.invalidResponse("Cooldown reset failed")
        }
    }

    func startOAuth(provider: String) async throws -> ServerOAuthSession {
        _ = try await ensureAuthenticated()
        let target = try await connection(forceRefresh: true)
        let rev = target.remote ? target.revision : nil
        var args: [String: Any] = ["provider": provider, "browser": "none"]
        if let rev { args["targetRevision"] = rev }
        let json = try await rpcObject("start_oauth_login", args: args)
        guard let addr = json["url"] as? String, let url = URL(string: addr),
              url.scheme?.lowercased() == "https", url.host != nil,
              let state = json["state"] as? String, !state.isEmpty else {
            throw SourceError.invalidResponse("Failed to start server OAuth flow.")
        }
        return ServerOAuthSession(
            sourceID: config.id,
            sourceKind: .easyCLIProxyAPI,
            provider: provider,
            authURL: url,
            state: state,
            flowID: nil,
            deviceAuthID: nil,
            userCode: json["userCode"] as? String,
            revision: rev
        )
    }

    func finishOAuth(_ session: ServerOAuthSession, callback: String) async throws {
        let trimmed = callback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let comps = URLComponents(string: trimmed),
                  ["http", "https"].contains(comps.scheme?.lowercased() ?? ""),
                  comps.host != nil,
                  comps.queryItems?.contains(where: { $0.name == "code" && !($0.value ?? "").isEmpty }) == true else {
                throw SourceError.invalidResponse("Invalid OAuth callback URL.")
            }
            if let expectedState = session.state {
                let returnedState = comps.queryItems?.first(where: { $0.name == "state" })?.value
                guard returnedState == expectedState else {
                    throw SourceError.invalidResponse("OAuth state mismatch.")
                }
            }
            var args: [String: Any] = ["provider": session.provider, "redirectUrl": trimmed]
            if let rev = session.revision { args["targetRevision"] = rev }
            _ = try await rpc("submit_oauth_callback", args: args)
        }
        guard let state = session.state else { return }
        var args: [String: Any] = ["state": state]
        if let rev = session.revision { args["targetRevision"] = rev }
        for _ in 0..<20 {
            let result = try await rpcObject("get_oauth_status", args: args)
            switch (result["status"] as? String)?.lowercased() {
            case "ok", "success": return
            case "wait", "pending": try await Task.sleep(for: .seconds(2))
            default: throw SourceError.invalidResponse((result["error"] as? String) ?? "OAuth sign-in failed.")
            }
        }
        throw SourceError.invalidResponse("Timed out waiting for OAuth callback.")
    }

    private func parseAccount(from file: [String: Any], position: Int) -> PoolAccount {
        let name = (file["name"] as? String) ?? "account-\(position)"
        let rawProvider = (file["provider"] ?? file["type"] ?? "unknown") as? String ?? "unknown"
        let providerKind = ProviderKind(rawProvider: rawProvider)
        let email = (file["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (file["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = (email?.isEmpty == false ? email : nil) ?? (label?.isEmpty == false ? label : nil) ?? name
        let disabled = file["disabled"] as? Bool == true
        let unavailable = file["unavailable"] as? Bool == true
        let status = (file["status"] as? String ?? "").lowercased()
        let statusMsg = (file["status_message"] ?? file["statusMessage"]) as? String ?? ""
        let requiresLogin = !disabled && (file["requires_sign_in"] as? Bool == true || status == "reauth" || status == "expired" || statusMsg.lowercased().contains("re-auth") || statusMsg.lowercased().contains("invalid_grant"))
        let cooldownDict = (file["model_cooldowns"] ?? file["modelCooldowns"]) as? [String: Any] ?? [:]
        let cooldownArray = (file["cooldowns"] as? [[String: Any]] ?? []).filter { item in
            let reason = (item["reason"] as? String ?? "").lowercased()
            let rem = quotaNumber(item["remaining_seconds"] ?? item["remainingSeconds"]) ?? 0
            return reason != "quota" && rem > 0
        }
        let cooldownCount = cooldownDict.count + cooldownArray.count
        let inCooldown = !disabled && (cooldownCount > 0 || status == "cooling" || status == "cooldown")
        let state: PoolAccountState = disabled ? .paused
            : requiresLogin ? .reauthRequired
            : inCooldown ? .cooling
            : (status == "quota_exceeded" || status == "rate_limited") ? .quotaExceeded
            : (unavailable || status == "error" || status == "unavailable") ? .unavailable
            : (status.isEmpty || status == "active" || status == "ready" || status == "ok") ? .available
            : .unknown
        let rawAuthIndex = file["auth_index"] ?? file["authIndex"]
        let authIndex: String? = {
            if let s = rawAuthIndex as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            if let i = quotaInt(rawAuthIndex) { return String(i) }
            return nil
        }()
        // CLIProxyAPI reads the workspace and plan of a Codex account from its ID token.
        let idToken = file["id_token"] as? [String: Any]
        let accountID = (file["account_id"] ?? file["accountId"] ?? file["chatgpt_account_id"] ?? idToken?["chatgpt_account_id"]) as? String
        let note = ((file["note"] ?? file["remark"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let priority = quotaInt(file["priority"])
        let plan: String? = [
            file["plan_type"],
            file["planType"],
            file["chatgpt_plan_type"],
            file["plan"],
            file["rate_limit_tier"],
            file["rateLimitTier"],
            file["organization_type"],
            file["organizationType"],
            idToken?["plan_type"],
        ].compactMap { formatPlanName($0 as? String) }.first
        // Like the server's own page: these providers are asked directly, and a plugin answers for the others.
        let askedDirectly: [ProviderKind] = [.claude, .codex, .kimi, .grok, .antigravity, .zcode]
        let plugin = askedDirectly.contains(providerKind) ? nil : file["quota_plugin_id"] as? String
        let reqs = quotaInt(file["success_count"] ?? file["successCount"] ?? file["success"])

        let caps = PoolAccountCapabilities(
            canPauseResume: true,
            canCycleRouting: true,
            canEditPriority: true,
            canEditNote: true,
            canResetCooldown: authIndex != nil,
            canRefreshToken: true,
            canReauth: true,
            canRemove: false,
            canToggleWarmup: false,
            dashboardURL: baseURL
        )
        return PoolAccount(
            id: "cpa:\(config.id):\(authIndex ?? name)",
            sourceID: config.id,
            sourceKind: .easyCLIProxyAPI,
            sourceName: config.name,
            rawAccountID: name,
            authIndex: authIndex,
            accountID: accountID,
            providerKind: providerKind,
            displayName: display,
            detailSubtitle: (note?.isEmpty == false ? note! : name),
            note: note?.isEmpty == true ? nil : note,
            disabled: disabled,
            requiresLogin: requiresLogin,
            inCooldown: inCooldown,
            cooldownCount: cooldownCount,
            state: state,
            plan: plan,
            priority: priority,
            routingPolicy: nil,
            securityWorkAuthorized: false,
            limitWarmupEnabled: nil,
            quotaPlugin: plugin,
            runtimeRequests: reqs,
            authMethod: {
                let raw = ["auth_type", "authType", "auth_kind", "authKind", "account_type"]
                    .compactMap { file[$0] as? String }
                    .first?.lowercased() ?? ""
                return (raw.contains("api") || raw.contains("key")) ? "API Key" : "OAuth"
            }(),
            capabilities: caps
        )
    }

    private static func parseOverview(_ json: [String: Any]) -> UsageOverview? {
        guard let totalRequests = quotaInt(json["totalRequests"]),
              let totalTokens = quotaInt(json["totalTokens"]) else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd-HH-mm"
        let dayDF = DateFormatter()
        dayDF.locale = Locale(identifier: "en_US_POSIX")
        dayDF.dateFormat = "yyyy-MM-dd"
        let rawTimeline = json["timeline"] as? [[String: Any]] ?? []
        let points: [(Date, Double)] = rawTimeline.compactMap { row in
            guard let tok = quotaNumber(row["tokens"]) else { return nil }
            if let h = row["hour"] as? String, let d = df.date(from: h) ?? dayDF.date(from: h) ?? quotaDate(h) {
                return (d, tok)
            }
            if let ts = row["timestamp"] ?? row["time"], let d = quotaDate(ts) {
                return (d, tok)
            }
            return nil
        }
        return UsageOverview(
            totalRequests: totalRequests,
            successCount: quotaInt(json["successCount"]) ?? 0,
            failureCount: quotaInt(json["failureCount"]) ?? 0,
            canceledCount: quotaInt(json["canceledCount"]) ?? 0,
            totalTokens: totalTokens,
            estimatedCost: quotaNumber(json["estimatedCost"]),
            pricedRequests: quotaInt(json["pricedRequests"]),
            timeline: points
        )
    }

    private func apiCallGET(index: String, url: String, header: [String: String], revision: Int?) async throws -> [String: Any] {
        let payload = try await management("/requests/api-call", revision: revision, method: "POST",
                                           body: ["authIndex": index, "method": "GET", "url": url, "header": header], timeoutMs: 10_000)
        let code = (payload["status_code"] ?? payload["statusCode"]) as? Int ?? 0
        guard (200..<300).contains(code) else { throw SourceError.server(code, "Quota unavailable") }
        let raw = payload["body"] ?? payload["bodyText"]
        let json: [String: Any]?
        if let str = raw as? String { json = (try? JSONSerialization.jsonObject(with: Data(str.utf8))) as? [String: Any] }
        else { json = raw as? [String: Any] }
        guard let json else { throw SourceError.invalidResponse("quota") }
        return json
    }

    private func apiCallPOST(index: String, url: String, header: [String: String], data: String, revision: Int?, timeoutMs: Int) async throws -> (Int, [String: Any]?) {
        let payload = try await management("/requests/api-call", revision: revision, method: "POST",
                                           body: ["authIndex": index, "method": "POST", "url": url, "header": header, "data": data], timeoutMs: timeoutMs)
        let code = (payload["status_code"] ?? payload["statusCode"]) as? Int ?? 0
        let raw = payload["body"] ?? payload["bodyText"]
        let json: [String: Any]?
        if let str = raw as? String { json = (try? JSONSerialization.jsonObject(with: Data(str.utf8))) as? [String: Any] }
        else { json = raw as? [String: Any] }
        return (code, json)
    }

    private func management(_ path: String, revision: Int?, method: String = "GET", body: [String: Any]? = nil, timeoutMs: Int? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["method": method, "path": path]
        request["targetRevision"] = revision
        request["body"] = body
        if let timeoutMs { request["timeoutMs"] = timeoutMs }
        let reqTimeout = timeoutMs.map { max(15.0, Double($0) / 1000.0 + 5.0) }
        return try await rpcObject("management_request", args: ["request": request], timeout: reqTimeout)
    }

    private func rpcObject(_ name: String, args: [String: Any] = [:], timeout: TimeInterval? = nil) async throws -> [String: Any] {
        guard let value = try await rpc(name, args: args, timeout: timeout) as? [String: Any] else {
            throw SourceError.invalidResponse(name)
        }
        return value
    }

    private func rpc(_ name: String, args: [String: Any] = [:], timeout: TimeInterval? = nil) async throws -> Any {
        do {
            return try await rpcOnce(name, args: args, timeout: timeout)
        } catch SourceError.loginRequired {
            _ = try await ensureAuthenticated()
            return try await rpcOnce(name, args: args, timeout: timeout)
        }
    }

    private func rpcOnce(_ name: String, args: [String: Any], timeout: TimeInterval? = nil) async throws -> Any {
        let result = try await send(path: "/api/rpc/\(name)", method: "POST", body: args, timeout: timeout)
        guard let wrapper = result as? [String: Any], wrapper["ok"] as? Bool == true else {
            let msg = ((result as? [String: Any])?["error"] as? String) ?? "RPC \(name) failed"
            throw SourceError.invalidResponse(msg)
        }
        return wrapper["data"] ?? NSNull()
    }

    private func send(path: String, method: String, body: [String: Any]? = nil, timeout: TimeInterval? = nil) async throws -> Any {
        guard let url = joinServerURL(baseURL, path) else { throw SourceError.invalidURL }
        let requestEpoch = lock.withLock { authEpoch }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let timeout { req.timeoutInterval = timeout }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("webui", forHTTPHeaderField: "X-ECPA-Client")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await sourceData(session, for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let parsed = try? JSONSerialization.jsonObject(with: data)
        let serverError = ((parsed as? [String: Any])?["error"] as? String)
            ?? ((parsed as? [String: Any])?["message"] as? String)
            ?? ((parsed as? [String: Any])?["detail"] as? String)
        if code == 401 {
            resetAuth(ifEpochMatches: requestEpoch)
            if path == "/api/auth/login" {
                throw SourceError.authFailed(serverError ?? "Invalid password")
            }
            throw SourceError.loginRequired(config.name)
        }
        guard (200..<300).contains(code) else {
            let fallback = String((String(data: data, encoding: .utf8) ?? "").prefix(160))
            throw SourceError.server(code, serverError ?? (fallback.isEmpty ? "Request failed" : fallback))
        }
        return parsed ?? NSNull()
    }
}

// MARK: - codex-lb Source Client

final class CodexLBClient: @unchecked Sendable {
    let config: PoolServerSourceConfig
    private let baseURL: URL
    private let session: URLSession
    private let lock = NSLock()
    private var authenticated = false
    private var authEpoch: UInt64 = 0
    private var isAdmin = false
    private var awaitingTotp = false
    private var serverVersion: String?
    private var probedCredits: [String: (count: Int, expiresAt: Date?, fetchedAt: Date, failed: Bool)] = [:]

    init(config: PoolServerSourceConfig, sessionConfiguration: URLSessionConfiguration = .ephemeral) throws {
        guard let normalized = normalizeServerURL(config.baseURL), let url = URL(string: normalized) else {
            throw SourceError.invalidURL
        }
        self.config = config
        self.baseURL = url
        let cfg = sessionConfiguration
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 90
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        cfg.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: cfg)
    }

    static func passwordKey(for sourceID: String) -> String { "server.codexlb.password.\(sourceID)" }

    func invalidate() { session.invalidateAndCancel() }

    func resetAuth(ifEpochMatches expectedEpoch: UInt64? = nil) {
        lock.withLock {
            if let expectedEpoch, expectedEpoch != authEpoch { return }
            authenticated = false
            isAdmin = false
            awaitingTotp = false
            authEpoch &+= 1
        }
    }

    func ensureAuthenticated(password: String? = nil, forceLogin: Bool = false) async throws {
        if !forceLogin {
            let state = lock.withLock { (authenticated, awaitingTotp) }
            if state.0 { return }
            if state.1 { throw SourceError.totpRequired }
        }
        let sessionJSON = try await requestJSON(path: "/api/dashboard-auth/session", method: "GET")
        let alreadyAuthed = sessionJSON["authenticated"] as? Bool == true
        let passwordRequired = sessionJSON["passwordRequired"] as? Bool ?? true
        let role = (sessionJSON["role"] as? String ?? "").lowercased()
        let desiredRole = (config.loginRole ?? "admin").lowercased()
        // A server without a password has nothing to sign in to, also when Test or a saved edit asks for a new login.
        if alreadyAuthed && (!passwordRequired || (!forceLogin && (role.isEmpty || desiredRole != "admin" || role == "admin"))) {
            let effectiveAdmin = role.isEmpty || role == "admin"
            lock.withLock { authenticated = true; awaitingTotp = false; isAdmin = effectiveAdmin; authEpoch &+= 1 }
            return
        }
        if !forceLogin && (sessionJSON["totpRequiredOnLogin"] as? Bool == true) && !alreadyAuthed {
            lock.withLock { awaitingTotp = true }
            throw SourceError.totpRequired
        }
        let pw = password ?? PoolBarKeychain.read(account: Self.passwordKey(for: config.id))
        if desiredRole == "guest" && (sessionJSON["guestAccessEnabled"] as? Bool == true) {
            let body: [String: Any]? = (pw?.isEmpty == false) ? ["password": pw!] : nil
            let res = try await requestJSON(path: "/api/dashboard-auth/guest/login", method: "POST", body: body)
            guard res["authenticated"] as? Bool == true else { throw SourceError.loginRequired(config.name) }
            lock.withLock { authenticated = true; awaitingTotp = false; isAdmin = false; authEpoch &+= 1 }
            return
        }
        guard let pw, !pw.isEmpty else { throw SourceError.loginRequired(config.name) }
        let res = try await requestJSON(path: "/api/dashboard-auth/password/login", method: "POST", body: ["password": pw])
        if res["totpRequiredOnLogin"] as? Bool == true {
            lock.withLock { awaitingTotp = true }
            throw SourceError.totpRequired
        }
        guard res["authenticated"] as? Bool == true else { throw SourceError.loginRequired(config.name) }
        let loggedRole = (res["role"] as? String ?? "admin").lowercased()
        lock.withLock { authenticated = true; awaitingTotp = false; isAdmin = (loggedRole == "admin"); authEpoch &+= 1 }
    }

    func verifyTotp(_ code: String) async throws {
        let res = try await requestJSON(path: "/api/dashboard-auth/totp/verify", method: "POST", body: ["code": code])
        guard res["authenticated"] as? Bool == true else { throw SourceError.loginRequired(config.name) }
        let role = (res["role"] as? String ?? "admin").lowercased()
        lock.withLock { authenticated = true; awaitingTotp = false; isAdmin = (role == "admin"); authEpoch &+= 1 }
    }

    func testConnection(password: String? = nil) async throws -> ServerConnectionTestResult {
        resetAuth()
        try await ensureAuthenticated(password: password, forceLogin: true)
        let overview = try await requestJSON(path: "/api/dashboard/overview?timeframe=1d", method: "GET")
        let count = (overview["accounts"] as? [[String: Any]])?.count ?? 0
        let ver = lock.withLock { serverVersion }
        let verText = ver.map { "v\($0)" } ?? "connected"
        let roleText = lock.withLock { isAdmin ? "admin" : "guest" }
        return ServerConnectionTestResult(
            version: ver,
            accountCount: count,
            summary: "codex-lb \(verText) (\(roleText)) · \(count) account(s)"
        )
    }

    func probeUsageResetCredits(accountID rawID: String) async throws -> (count: Int, expiresAt: Date?) {
        let encoded = percentEncodeQueryComponent(rawID)
        let res = try await authorizedJSON(path: "/api/accounts/\(encoded)/usage-reset-credits", method: "GET")
        let inner = (res["rateLimitResetCredits"] ?? res["rate_limit_reset_credits"]) as? [String: Any]
        let count = quotaInt(inner?["availableCount"] ?? inner?["available_count"] ?? res["availableCount"] ?? res["available_count"]) ?? 0
        var expiry = quotaDate(inner?["nearestExpiresAt"] ?? inner?["nearest_expires_at"] ?? res["nearestExpiresAt"] ?? res["nearest_expires_at"])
        if expiry == nil {
            let items = (inner?["credits"] ?? inner?["items"] ?? res["credits"] ?? res["items"]) as? [[String: Any]] ?? []
            let now = Date()
            expiry = items
                .filter { (($0["status"] as? String) ?? "available").lowercased() == "available" }
                .compactMap { quotaDate($0["expiresAt"] ?? $0["expires_at"]) }
                .filter { $0 > now }
                .min()
        }
        return (max(0, count), expiry)
    }

    /// `creditsOnlyFor` limits the extra requests for reset credits to one account.
    func fetchSnapshot(period: UsagePeriod, creditsOnlyFor accountID: String? = nil, probeResetCredits: Bool = true) async throws -> ServerSourceSnapshot {
        let overview = try await authorizedJSON(path: "/api/dashboard/overview?timeframe=\(period.codexLBTimeframe)", method: "GET")
        let canWrite = lock.withLock { isAdmin }
        let rawAccounts = overview["accounts"] as? [[String: Any]] ?? []
        var accounts: [PoolAccount] = []
        var quotas: [String: AccountQuota] = [:]

        for raw in rawAccounts {
            guard let rawID = raw["accountId"] as? String else { continue }
            let email = (raw["email"] as? String) ?? rawID
            let alias = (raw["alias"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = (alias?.isEmpty == false ? alias : nil) ?? (raw["displayName"] as? String) ?? email
            let status = (raw["status"] as? String ?? "").lowercased()
            let disabled = status == "paused" || status == "disabled"
            let requiresLogin = status == "deactivated" || status == "reauth_required"
            let quotaExceeded = status == "quota_exceeded" || status == "rate_limited"
            let state: PoolAccountState = disabled ? .paused
                : requiresLogin ? .reauthRequired
                : quotaExceeded ? .quotaExceeded
                : (status == "active" || status == "available" || status == "ok") ? .available
                : .unknown
            let plan = formatPlanName(raw["planType"] as? String)
            let policy = (raw["routingPolicy"] as? String) ?? "normal"
            let secAuth = raw["securityWorkAuthorized"] as? Bool == true
            let warmup = raw["limitWarmupEnabled"] as? Bool

            let usageDict = raw["usage"] as? [String: Any]
            var windows: [QuotaWindow] = []
            if let p = quotaNumber(usageDict?["primaryRemainingPercent"]) {
                let mins = quotaNumber(raw["windowMinutesPrimary"])
                let dur = mins.map { $0 * 60 } ?? 18_000
                windows.append(QuotaWindow(label: codexWindowLabel(dur, fallback: "Primary"), remaining: min(100, max(0, p)), reset: quotaDate(raw["resetAtPrimary"]), duration: dur))
            }
            if let s = quotaNumber(usageDict?["secondaryRemainingPercent"]) {
                let mins = quotaNumber(raw["windowMinutesSecondary"])
                let dur = mins.map { $0 * 60 } ?? 604_800
                windows.append(QuotaWindow(label: codexWindowLabel(dur, fallback: "Secondary"), remaining: min(100, max(0, s)), reset: quotaDate(raw["resetAtSecondary"]), duration: dur))
            }
            if let m = quotaNumber(usageDict?["monthlyRemainingPercent"]) {
                let mins = quotaNumber(raw["windowMinutesMonthly"])
                windows.append(QuotaWindow(label: "Monthly", remaining: min(100, max(0, m)), reset: quotaDate(raw["resetAtMonthly"]), duration: mins.map { $0 * 60 }))
            }
            let creditCount = quotaInt(raw["availableResetCredits"])
            let creditExpiry = quotaDate(raw["resetCreditNearestExpiresAt"])
            var resetOptions: [QuotaResetOption] = []
            if let c = creditCount, c > 0 {
                resetOptions.append(QuotaResetOption(
                    id: "codexlb:\(rawID)",
                    buttonTitle: c == 1 ? "1 reset" : "\(c) resets",
                    shortTitle: "Reset Quota",
                    detailText: "Consumes 1 codex-lb rate-limit reset credit",
                    remainingCount: c,
                    expiresAt: creditExpiry,
                    kind: .codexLBCredit
                ))
            }
            let balance: String? = (raw["creditsUnlimited"] as? Bool == true) ? "Unlimited"
                : quotaNumber(raw["creditsBalance"]).flatMap { $0 > 0 ? "\($0.formatted()) credits" : nil }

            let accountID = "codexlb:\(config.id):\(rawID)"
            quotas[accountID] = AccountQuota(
                windows: windows,
                plan: plan,
                balance: balance,
                resetCredits: creditCount,
                creditExpiry: creditExpiry,
                resetOptions: resetOptions
            )

            let caps = PoolAccountCapabilities(
                canPauseResume: canWrite,
                canCycleRouting: canWrite,
                canEditPriority: false,
                canEditNote: canWrite,
                canResetCooldown: false,
                canRefreshToken: false,
                canReauth: canWrite,
                canRemove: false,
                canToggleWarmup: canWrite,
                dashboardURL: baseURL
            )
            accounts.append(PoolAccount(
                id: accountID,
                sourceID: config.id,
                sourceKind: .codexLB,
                sourceName: config.name,
                rawAccountID: rawID,
                authIndex: nil,
                accountID: rawID,
                providerKind: .codex,
                displayName: display,
                detailSubtitle: (alias?.isEmpty == false ? email : rawID),
                note: alias,
                disabled: disabled,
                requiresLogin: requiresLogin,
                inCooldown: quotaExceeded,
                cooldownCount: 0,
                state: state,
                plan: plan,
                priority: nil,
                routingPolicy: policy,
                securityWorkAuthorized: secAuth,
                limitWarmupEnabled: warmup,
                quotaPlugin: nil,
                runtimeRequests: nil,
                authMethod: "OAuth",
                capabilities: caps
            ))
        }

        // Live-probe reset credits when overview reports 0/nil (per-replica in-memory snapshot may be cold)
        let now = Date()
        var probeCandidates: [PoolAccount] = []
        for acct in accounts {
            guard !acct.disabled && !acct.requiresLogin, accountID == nil || acct.id == accountID else { continue }
            let overviewCount = quotas[acct.id]?.resetCredits ?? 0
            let overviewExpiry = quotas[acct.id]?.creditExpiry
            // Probe when the overview has no credits (cold snapshot) or has credits but no expiry time.
            guard overviewCount == 0 || overviewExpiry == nil else { continue }
            let cached = lock.withLock { probedCredits[acct.rawAccountID] }
            if let cached {
                let ttl: TimeInterval = cached.failed ? 60 : 300
                if now.timeIntervalSince(cached.fetchedAt) < ttl {
                    if !cached.failed && cached.count > 0, cached.expiresAt != nil || overviewCount == 0, let existing = quotas[acct.id] {
                        let exp = cached.expiresAt ?? existing.creditExpiry
                        let opt = QuotaResetOption(
                            id: "codexlb:\(acct.rawAccountID)",
                            buttonTitle: cached.count == 1 ? "1 reset" : "\(cached.count) resets",
                            shortTitle: "Reset Quota",
                            detailText: "Consumes 1 codex-lb rate-limit reset credit",
                            remainingCount: cached.count,
                            expiresAt: exp,
                            kind: .codexLBCredit
                        )
                        quotas[acct.id] = AccountQuota(
                            windows: existing.windows, plan: existing.plan, balance: existing.balance,
                            resetCredits: cached.count, creditExpiry: exp, resetOptions: [opt]
                        )
                    }
                    continue
                }
            }
            probeCandidates.append(acct)
        }
        if probeResetCredits && !probeCandidates.isEmpty {
            await withTaskGroup(of: (PoolAccount, (count: Int, expiresAt: Date?)?).self) { group in
                for acct in probeCandidates.prefix(6) {
                    group.addTask {
                        let res = try? await self.probeUsageResetCredits(accountID: acct.rawAccountID)
                        return (acct, res)
                    }
                }
                for await (acct, probed) in group {
                    guard let probed else {
                        lock.withLock { probedCredits[acct.rawAccountID] = (0, nil, Date(), true) }
                        continue
                    }
                    lock.withLock { probedCredits[acct.rawAccountID] = (probed.count, probed.expiresAt, Date(), false) }
                    if probed.count > 0, probed.expiresAt != nil || (quotas[acct.id]?.resetCredits ?? 0) == 0, let existing = quotas[acct.id] {
                        let exp = probed.expiresAt ?? existing.creditExpiry
                        let opt = QuotaResetOption(
                            id: "codexlb:\(acct.rawAccountID)",
                            buttonTitle: probed.count == 1 ? "1 reset" : "\(probed.count) resets",
                            shortTitle: "Reset Quota",
                            detailText: "Consumes 1 codex-lb rate-limit reset credit",
                            remainingCount: probed.count,
                            expiresAt: exp,
                            kind: .codexLBCredit
                        )
                        quotas[acct.id] = AccountQuota(
                            windows: existing.windows, plan: existing.plan, balance: existing.balance,
                            resetCredits: probed.count, creditExpiry: exp, resetOptions: [opt]
                        )
                    }
                }
            }
        }

        let summaryObj = overview["summary"] as? [String: Any]
        let metricsObj = summaryObj?["metrics"] as? [String: Any]
        let costObj = summaryObj?["cost"] as? [String: Any]
        let trendsObj = overview["trends"] as? [String: Any]
        let tokenPoints: [(Date, Double)] = (trendsObj?["tokens"] as? [[String: Any]] ?? []).compactMap { pt in
            guard let d = quotaDate(pt["t"]), let v = quotaNumber(pt["v"]) else { return nil }
            return (d, v)
        }
        let parsedOverview: UsageOverview? = metricsObj.map { m in
            let reqs = max(0, quotaInt(m["requests"]) ?? 0)
            // `errorRate` is a ratio. Older servers send no counts.
            let errRate = min(1, max(0, quotaNumber(m["errorRate"]) ?? 0))
            let estimatedFailures = (Double(reqs) * errRate).rounded()
            let fails = min(reqs, max(0, quotaInt(m["errorCount"]) ?? Int(exactly: estimatedFailures) ?? reqs))
            let cancelled = min(reqs - fails, max(0, quotaInt(m["cancelledCount"]) ?? 0))
            return UsageOverview(
                totalRequests: reqs,
                successCount: reqs - fails - cancelled,
                failureCount: fails,
                canceledCount: cancelled,
                totalTokens: quotaInt(m["tokens"]) ?? 0,
                estimatedCost: quotaNumber(costObj?["totalUsd"]),
                pricedRequests: reqs,
                timeline: tokenPoints
            )
        }
        let ver = lock.withLock { serverVersion }
        let status = ver.map { "codex-lb v\($0)" } ?? "codex-lb"

        return ServerSourceSnapshot(
            sourceID: config.id,
            accounts: accounts,
            quotas: quotas,
            failedQuotaIDs: [],
            liveQuotasFetched: true,
            usageByAccount: [:],
            overview: parsedOverview,
            serverVersion: ver,
            statusSummary: status
        )
    }

    func pauseOrReactivate(_ account: PoolAccount, pause: Bool) async throws {
        let encoded = percentEncodeQueryComponent(account.rawAccountID)
        let action = pause ? "pause" : "reactivate"
        _ = try await authorizedJSON(path: "/api/accounts/\(encoded)/\(action)", method: "POST")
    }

    func updateRoutingPolicy(_ account: PoolAccount, policy: String) async throws {
        let encoded = percentEncodeQueryComponent(account.rawAccountID)
        _ = try await authorizedJSON(path: "/api/accounts/\(encoded)/routing-policy", method: "PUT", body: ["routingPolicy": policy])
    }

    func updateAlias(_ account: PoolAccount, alias: String) async throws {
        let encoded = percentEncodeQueryComponent(account.rawAccountID)
        let val: Any = alias.isEmpty ? NSNull() : alias
        _ = try await authorizedJSON(path: "/api/accounts/\(encoded)/alias", method: "PUT", body: ["alias": val])
    }

    func setLimitWarmup(_ account: PoolAccount, enabled: Bool) async throws {
        let encoded = percentEncodeQueryComponent(account.rawAccountID)
        _ = try await authorizedJSON(path: "/api/accounts/\(encoded)/limit-warmup", method: "PUT", body: ["enabled": enabled])
    }

    func consumeResetCredit(_ account: PoolAccount, redeemRequestID: String) async throws -> String {
        let encoded = percentEncodeQueryComponent(account.rawAccountID)
        defer { lock.withLock { _ = probedCredits.removeValue(forKey: account.rawAccountID) } }
        do {
            // The server asks Codex several times before it answers.
            let res = try await authorizedJSON(
                path: "/api/accounts/\(encoded)/rate-limit-reset-credits/consume",
                method: "POST",
                body: ["redeemRequestId": redeemRequestID],
                timeout: 60
            )
            return try codexResetMessage(res)
        } catch SourceError.server(409, let message) where message.hasPrefix("No available reset credit") {
            throw ResetCreditNotUsed(errorDescription: "\(config.name) has no reset credit for this account now.")
        }
    }

    func startOAuth(account: PoolAccount, method: String = "browser") async throws -> ServerOAuthSession {
        let res = try await authorizedJSON(
            path: "/api/oauth/start",
            method: "POST",
            body: ["forceMethod": method, "accountId": account.rawAccountID]
        )
        // The server sends null for the address that does not apply.
        let rawURL = ["authorizationUrl", "verificationUrl", "url"].lazy.compactMap { res[$0] as? String }.first
        guard let rawURL, let url = URL(string: rawURL) else {
            throw SourceError.invalidResponse("codex-lb did not return an OAuth authorization URL.")
        }
        return ServerOAuthSession(
            sourceID: config.id,
            sourceKind: .codexLB,
            provider: "codex",
            authURL: url,
            state: nil,
            flowID: res["flowId"] as? String,
            deviceAuthID: res["deviceAuthId"] as? String,
            userCode: res["userCode"] as? String,
            revision: nil
        )
    }

    func finishOAuth(_ session: ServerOAuthSession, callback: String) async throws {
        let trimmed = callback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var body: [String: Any] = ["callbackUrl": trimmed]
            if let flowID = session.flowID { body["flowId"] = flowID }
            // A refused callback is HTTP 200 as well.
            let res = try await authorizedJSON(path: "/api/oauth/manual-callback", method: "POST", body: body)
            guard (res["status"] as? String)?.lowercased() != "error" else { throw oauthFailure(res) }
            return
        }
        if let deviceAuthID = session.deviceAuthID, let userCode = session.userCode {
            var body: [String: Any] = ["deviceAuthId": deviceAuthID, "userCode": userCode]
            if let flowID = session.flowID { body["flowId"] = flowID }
            // This only starts or reports the server's own polling. The status below has the result.
            _ = try await authorizedJSON(path: "/api/oauth/complete", method: "POST", body: body)
        }
        for _ in 0..<25 {
            var path = "/api/oauth/status"
            if let flowID = session.flowID {
                path += "?flowId=\(percentEncodeQueryComponent(flowID))"
            }
            let res = try await authorizedJSON(path: path, method: "GET")
            let status = (res["status"] as? String ?? "").lowercased()
            if status == "completed" || status == "success" || status == "ok" { return }
            if status == "failed" || status == "error" || status == "expired" { throw oauthFailure(res) }
            try await Task.sleep(for: .seconds(2))
        }
        throw SourceError.invalidResponse("Timed out waiting for codex-lb OAuth completion.")
    }

    private func oauthFailure(_ res: [String: Any]) -> SourceError {
        .invalidResponse((res["errorMessage"] ?? res["error"]) as? String ?? "codex-lb OAuth failed.")
    }

    private func authorizedJSON(path: String, method: String, body: [String: Any]? = nil, timeout: TimeInterval? = nil) async throws -> [String: Any] {
        try await ensureAuthenticated()
        do {
            return try await requestJSON(path: path, method: method, body: body, timeout: timeout)
        } catch SourceError.loginRequired {
            try await ensureAuthenticated()
            return try await requestJSON(path: path, method: method, body: body, timeout: timeout)
        }
    }

    private func requestJSON(path: String, method: String, body: [String: Any]? = nil, timeout: TimeInterval? = nil) async throws -> [String: Any] {
        guard let url = joinServerURL(baseURL, path) else { throw SourceError.invalidURL }
        let requestEpoch = lock.withLock { authEpoch }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let timeout { req.timeoutInterval = timeout }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await sourceData(session, for: req)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if let v = http?.value(forHTTPHeaderField: "X-App-Version"), !v.isEmpty {
            lock.withLock { serverVersion = v }
        }
        let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let nestedErrMsg = (parsed?["error"] as? [String: Any])?["message"] as? String
        let detail = nestedErrMsg
            ?? (parsed?["detail"] as? String)
            ?? (parsed?["error"] as? String)
            ?? (parsed?["message"] as? String)
        if code == 401 {
            resetAuth(ifEpochMatches: requestEpoch)
            if path.contains("/login") || path.contains("/totp/") {
                throw SourceError.authFailed(detail ?? "Invalid credentials")
            }
            throw SourceError.loginRequired(config.name)
        }
        guard (200..<300).contains(code) else {
            throw SourceError.server(code, detail ?? String((String(data: data, encoding: .utf8) ?? "").prefix(160)))
        }
        guard let json = parsed else {
            throw SourceError.invalidResponse("Expected JSON object")
        }
        return json
    }
}

// MARK: - Sub2API Source Client
//
// NOT TESTED against a live Sub2API server. Written from the public source of
// https://github.com/Wei-Shaw/sub2api (admin routes under /api/v1/admin, `x-api-key` admin key auth).
// Response shapes are parsed defensively (optional {code,data} envelope, several list keys).

/// Keychain account that stores a server source's secret (password, or the Sub2API admin API key).
func serverPasswordKey(kind: PoolSourceKind, id: String) -> String {
    switch kind {
    case .easyCLIProxyAPI: return EasyCLIProxyAPIClient.passwordKey(for: id)
    case .codexLB: return CodexLBClient.passwordKey(for: id)
    case .sub2api: return Sub2APIClient.passwordKey(for: id)
    case .ccSwitch, .omniRoute, .nineRouter, .liteLLM, .openCodex: return "server.\(kind.rawValue).password.\(id)"
    case .direct: return "server.direct.password.\(id)"
    }
}

/// Unwraps an optional `{ "code": 0, "message": "...", "data": ... }` envelope.
func unwrapSub2APIEnvelope(_ value: Any?) throws -> Any? {
    guard let dict = value as? [String: Any] else { return value }
    if let code = quotaInt(dict["code"]), code != 0 {
        throw SourceError.invalidResponse((dict["message"] as? String) ?? "Sub2API error \(code)")
    }
    return dict.keys.contains("data") ? dict["data"] : dict
}

/// Account rows from either a bare array or an object holding the array under a common key.
func sub2apiItems(_ value: Any?) -> [[String: Any]] {
    if let array = value as? [[String: Any]] { return array }
    if let dict = value as? [String: Any] {
        for key in ["items", "list", "accounts", "records", "data"] {
            if let array = dict[key] as? [[String: Any]] { return array }
        }
    }
    return []
}

func parseSub2APIAccount(_ file: [String: Any], config: PoolServerSourceConfig, now: Date = Date()) -> PoolAccount? {
    let rawID = quotaInt(file["id"]).map(String.init) ?? (file["id"] as? String)
    guard let rawID, !rawID.isEmpty else { return nil }
    let name = ((file["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "account-\(rawID)"
    let platform = (file["platform"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let provider = ProviderKind(rawProvider: platform)
    let type = (file["type"] as? String ?? "").lowercased()
    let status = (file["status"] as? String ?? "").lowercased()
    let schedulable = file["schedulable"] as? Bool ?? true
    let errorMessage = (file["error_message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

    let blockDates = ["rate_limit_reset_at", "overload_until", "temp_unschedulable_until"].compactMap { quotaDate(file[$0]) }.filter { $0 > now }
    let inCooldown = !blockDates.isEmpty
    let lowerError = errorMessage.lowercased()
    let requiresLogin = lowerError.contains("invalid_grant") || lowerError.contains("re-auth") || lowerError.contains("reauth")
    let hasError = status == "error" || !errorMessage.isEmpty
    // The server also takes a failed account out of routing. That is an error, not a pause.
    let disabled = ["inactive", "disabled"].contains(status) || (!schedulable && status != "error")

    let state: PoolAccountState = disabled ? .paused
        : requiresLogin ? .reauthRequired
        : inCooldown ? .cooling
        : hasError ? .unavailable
        : (status.isEmpty || status == "active" || status == "ok") ? .available
        : .unknown

    let authMethod: String? = type.contains("oauth") || type.contains("setup") ? "OAuth" : type.contains("api") ? "API Key" : nil
    var caps = PoolAccountCapabilities()
    caps.canPauseResume = true
    caps.canResetCooldown = true
    caps.dashboardURL = URL(string: config.baseURL)
    return PoolAccount(
        id: "sub2api:\(config.id):\(rawID)",
        sourceID: config.id,
        sourceKind: .sub2api,
        sourceName: config.name,
        rawAccountID: rawID,
        authIndex: nil,
        accountID: nil,
        providerKind: provider,
        displayName: name,
        detailSubtitle: platform.isEmpty ? "#\(rawID)" : "\(platform) · #\(rawID)",
        note: nil,
        disabled: disabled,
        requiresLogin: requiresLogin,
        inCooldown: inCooldown,
        cooldownCount: blockDates.count,
        state: state,
        plan: nil,
        priority: quotaInt(file["priority"]),
        routingPolicy: nil,
        securityWorkAuthorized: false,
        limitWarmupEnabled: nil,
        quotaPlugin: nil,
        runtimeRequests: nil,
        authMethod: authMethod,
        capabilities: caps
    )
}

/// Sub2API reports Anthropic windows under the same keys as `/api/oauth/usage`
/// (`five_hour`, `seven_day`, `seven_day_sonnet`, plus `seven_day_fable`), so Claude reuses that parser.
/// The windows of a Codex account come from its row in the account list: the usage route can send a model request.
/// Other platforms report their own shapes and are not mapped yet.
func sub2apiQuota(from usage: [String: Any], provider: ProviderKind, now: Date = Date()) -> AccountQuota? {
    if provider == .codex, let seen = usage["extra"] as? [String: Any] {
        let windows = [("5h", "5h", 18_000.0), ("7d", "Weekly", 604_800.0)].compactMap { key, label, duration -> QuotaWindow? in
            guard let used = quotaNumber(seen["codex_\(key)_used_percent"]) else { return nil }
            let reset = quotaDate(seen["codex_\(key)_reset_at"])
            if let reset, reset <= now { return QuotaWindow(label: label, remaining: 100, reset: nil, duration: duration) }
            return QuotaWindow(label: label, remaining: min(100, max(0, 100 - used)), reset: reset, duration: duration)
        }
        return windows.isEmpty ? nil : AccountQuota(windows: windows)
    }
    guard provider == .claude else { return nil }
    var json = usage
    if json["iguana_necktie"] == nil, let fable = json["seven_day_fable"] as? [String: Any] {
        json["iguana_necktie"] = fable
    }
    let quota = AccountQuota(provider: "claude", json: json, now: now)
    return quota.windows.isEmpty ? nil : quota
}

final class Sub2APIClient: @unchecked Sendable {
    let config: PoolServerSourceConfig
    private let baseURL: URL
    private let session: URLSession
    private let lock = NSLock()
    private var quotaCache: [String: (at: Date, quota: AccountQuota?)] = [:]
    private static let quotaTTL: TimeInterval = 60
    private static let pageSize = 200
    private static let maxPages = 10

    init(config: PoolServerSourceConfig) throws {
        guard let normalized = normalizeServerURL(config.baseURL), let url = URL(string: normalized) else {
            throw SourceError.invalidURL
        }
        self.config = config
        self.baseURL = url
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    static func passwordKey(for sourceID: String) -> String { "server.sub2api.password.\(sourceID)" }

    func invalidate() { session.invalidateAndCancel() }

    private func send(_ path: String, method: String = "GET", body: [String: Any]? = nil, apiKey: String? = nil) async throws -> Any? {
        let key = apiKey ?? PoolBarKeychain.read(account: Self.passwordKey(for: config.id))
        guard let key, !key.isEmpty else { throw SourceError.loginRequired(config.name) }
        guard let url = joinServerURL(baseURL, "/api/v1/admin" + path) else { throw SourceError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await sourceData(session, for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let parsed = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
        if code == 401 || code == 403 {
            throw SourceError.authFailed("Sub2API rejected the admin API key (HTTP \(code)).")
        }
        guard (200..<300).contains(code) else {
            let message = ((parsed as? [String: Any])?["message"] as? String) ?? "Request failed"
            throw SourceError.server(code, message)
        }
        return try unwrapSub2APIEnvelope(parsed)
    }

    private func fetchAccountRows(apiKey: String? = nil, firstPageOnly: Bool = false) async throws -> (rows: [[String: Any]], total: Int?) {
        var rows: [[String: Any]] = []
        var total: Int?
        let size = firstPageOnly ? 1 : Self.pageSize
        for page in 1...(firstPageOnly ? 1 : Self.maxPages) {
            let payload = try await send("/accounts?page=\(page)&page_size=\(size)", apiKey: apiKey)
            let batch = sub2apiItems(payload)
            if total == nil, let dict = payload as? [String: Any] { total = quotaInt(dict["total"]) }
            rows.append(contentsOf: batch)
            if batch.isEmpty || (total ?? rows.count) <= rows.count || batch.count < size { break }
        }
        return (rows, total)
    }

    func testConnection(password: String? = nil) async throws -> ServerConnectionTestResult {
        let result = try await fetchAccountRows(apiKey: password, firstPageOnly: true)
        let count = result.total ?? result.rows.count
        return ServerConnectionTestResult(version: nil, accountCount: count,
                                          summary: "Sub2API · \(count) account\(count == 1 ? "" : "s") · not tested")
    }

    func fetchSnapshot(period: UsagePeriod) async throws -> ServerSourceSnapshot {
        let (rows, _) = try await fetchAccountRows()
        var accounts: [PoolAccount] = []
        var quotas: [String: AccountQuota] = [:]
        for row in rows {
            guard let account = parseSub2APIAccount(row, config: config) else { continue }
            accounts.append(account)
            quotas[account.id] = sub2apiQuota(from: row, provider: account.providerKind)
        }
        var failed: Set<String> = []
        let now = Date()
        let targets = accounts.filter { !$0.disabled && $0.providerKind == .claude }
        for offset in stride(from: 0, to: targets.count, by: 4) {
            let batch = Array(targets.dropFirst(offset).prefix(4))
            await withTaskGroup(of: (String, AccountQuota?, Bool).self) { group in
                for acct in batch {
                    let cached = lock.withLock { quotaCache[acct.id] }
                    if let cached, now.timeIntervalSince(cached.at) < Self.quotaTTL {
                        group.addTask { (acct.id, cached.quota, false) }
                        continue
                    }
                    group.addTask {
                        do {
                            let usage = try await self.send("/accounts/\(acct.rawAccountID)/usage") as? [String: Any]
                            let quota = usage.flatMap { sub2apiQuota(from: $0, provider: acct.providerKind) }
                            self.lock.withLock { self.quotaCache[acct.id] = (Date(), quota) }
                            return (acct.id, quota, false)
                        } catch {
                            return (acct.id, nil, true)
                        }
                    }
                }
                for await (id, quota, didFail) in group {
                    if let quota { quotas[id] = quota } else if didFail { failed.insert(id) }
                }
            }
        }
        return ServerSourceSnapshot(
            sourceID: config.id, accounts: accounts, quotas: quotas, failedQuotaIDs: failed,
            liveQuotasFetched: true, usageByAccount: [:], overview: nil, serverVersion: nil,
            statusSummary: "Sub2API · \(accounts.count) account\(accounts.count == 1 ? "" : "s") · not tested"
        )
    }

    func setSchedulable(_ account: PoolAccount, schedulable: Bool) async throws {
        _ = try await send("/accounts/\(account.rawAccountID)/schedulable", method: "POST", body: ["schedulable": schedulable])
        _ = lock.withLock { quotaCache.removeValue(forKey: account.id) }
    }

    func resetCooldown(for account: PoolAccount) async throws {
        _ = try await send("/accounts/\(account.rawAccountID)/clear-rate-limit", method: "POST")
        if account.state == .unavailable {
            _ = try? await send("/accounts/\(account.rawAccountID)/clear-error", method: "POST")
        }
        _ = lock.withLock { quotaCache.removeValue(forKey: account.id) }
    }
}
