import CryptoKit
import Darwin
import Foundation
import Network

// MARK: - Providers & Sources

enum ProviderKind: Hashable, Codable {
    case claude
    case codex
    case copilot
    case gemini
    case antigravity
    case grok
    case qwen
    case kimi
    case opencode
    case devin
    case zcode
    case openrouter
    case deepseek
    case other(String)

    init(rawProvider: String) {
        let lower = rawProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "claude", "anthropic":
            self = .claude
        case "codex", "openai", "openai-codex", "openai_codex", "chatgpt":
            self = .codex
        case "copilot", "github", "github-copilot", "github_copilot":
            self = .copilot
        case "gemini", "gemini-cli", "gemini_cli", "google", "aistudio", "vertex":
            self = .gemini
        case "antigravity", "agy":
            self = .antigravity
        case "grok", "xai":
            self = .grok
        case "qwen":
            self = .qwen
        case "kimi", "moonshot":
            self = .kimi
        case "opencode", "opencode-go", "opencode_go", "opencode-zen", "opencode_zen":
            self = .opencode
        case "devin", "cognition", "swe2", "swe-2":
            self = .devin
        case "zcode", "zai", "z.ai", "z-ai", "glm", "zhipu", "bigmodel":
            self = .zcode
        case "openrouter":
            self = .openrouter
        case "deepseek":
            self = .deepseek
        default:
            self = .other(lower.isEmpty ? "other" : lower)
        }
    }

    var rawIdentifier: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .copilot: return "copilot"
        case .gemini: return "gemini"
        case .antigravity: return "antigravity"
        case .grok: return "grok"
        case .qwen: return "qwen"
        case .kimi: return "kimi"
        case .opencode: return "opencode"
        case .devin: return "devin"
        case .zcode: return "zcode"
        case .openrouter: return "openrouter"
        case .deepseek: return "deepseek"
        case .other(let raw): return raw
        }
    }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .copilot: return "Copilot"
        case .gemini: return "Gemini"
        case .antigravity: return "Antigravity"
        case .grok: return "Grok"
        case .qwen: return "Qwen"
        case .kimi: return "Kimi"
        case .opencode: return "OpenCode"
        case .devin: return "Devin"
        case .zcode: return "Z.ai"
        case .openrouter: return "OpenRouter"
        case .deepseek: return "DeepSeek"
        case .other(let raw):
            return raw.isEmpty ? "Other" : raw.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ProviderKind(rawProvider: raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawIdentifier)
    }
}

enum PoolSourceKind: String, Codable, CaseIterable, Identifiable {
    case direct = "direct"
    case easyCLIProxyAPI = "easycliproxyapi"
    case codexLB = "codex-lb"
    case sub2api = "sub2api"
    case ccSwitch = "cc-switch"
    case omniRoute = "omniroute"
    case nineRouter = "9router"
    case liteLLM = "litellm"
    case openCodex = "opencodex"

    var id: Self { self }

    var displayName: String {
        switch self {
        case .direct: return "Direct"
        case .easyCLIProxyAPI: return "CLIProxyAPI"
        case .codexLB: return "codex-lb"
        case .sub2api: return "Sub2API"
        case .ccSwitch: return "CC Switch"
        case .omniRoute: return "OmniRoute"
        case .nineRouter: return "9router"
        case .liteLLM: return "LiteLLM"
        case .openCodex: return "opencodex"
        }
    }

    /// Sources written from the public docs/source only, never run against a live server.
    var isExperimental: Bool { self == .sub2api || isReadOnlyGateway }

    var isReadOnlyGateway: Bool {
        switch self {
        case .ccSwitch, .omniRoute, .nineRouter, .liteLLM, .openCodex: return true
        default: return false
        }
    }

    var requiresGatewayKey: Bool { self == .omniRoute || self == .liteLLM || self == .openCodex }

    func normalizedEndpoint(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if self == .ccSwitch {
            guard value.hasPrefix("~/") || value.hasPrefix("/") else { return nil }
            return (value as NSString).standardizingPath
        }
        guard let endpoint = normalizeServerURL(value) else { return nil }
        guard isReadOnlyGateway else { return endpoint }
        guard let url = URL(string: endpoint), let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil else { return nil }
        if requiresGatewayKey, url.scheme?.lowercased() != "https",
           !["127.0.0.1", "localhost", "[::1]", "::1"].contains(host.lowercased()) { return nil }
        return endpoint
    }

    /// `localhost` counts as 127.0.0.1 only here: the saved address stays as it was typed.
    func isSameServer(_ a: String, _ b: String) -> Bool {
        func key(_ raw: String) -> String {
            let endpoint = normalizedEndpoint(raw) ?? raw
            guard var url = URLComponents(string: endpoint), let host = url.host?.lowercased() else { return endpoint }
            url.host = host == "localhost" ? "127.0.0.1" : host
            return url.string ?? endpoint
        }
        return key(a) == key(b)
    }
}

struct PoolServerSourceConfig: Codable, Equatable, Identifiable {
    let id: String
    var kind: PoolSourceKind
    var name: String
    var baseURL: String
    var enabled: Bool
    var loginRole: String? // "admin" or "guest" for codex-lb

    init(id: String = UUID().uuidString, kind: PoolSourceKind, name: String, baseURL: String, enabled: Bool = true, loginRole: String? = "admin") {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = baseURL
        self.enabled = enabled
        self.loginRole = loginRole
    }
}

struct LegacyServerCandidate: Equatable {
    let kind: PoolSourceKind
    let name: String
    let baseURL: String
    let loginRole: String
    let sourceApp: String
}

struct DetectedServerInfo: Equatable {
    let kind: PoolSourceKind
    let baseURL: String
    let suggestedName: String
    let authRequired: Bool
    let guestAvailable: Bool
    let version: String?
}

struct DirectAccountRecord: Codable, Equatable, Identifiable {
    let id: String
    var provider: ProviderKind
    var email: String
    var accountID: String?
    var organizationID: String?
    var note: String?
    var disabled: Bool
    var cachedPlan: String?
    var importSource: String?

    init(
        id: String = UUID().uuidString,
        provider: ProviderKind,
        email: String,
        accountID: String? = nil,
        organizationID: String? = nil,
        note: String? = nil,
        disabled: Bool = false,
        cachedPlan: String? = nil,
        importSource: String? = nil
    ) {
        self.id = id
        self.provider = provider
        self.email = email
        self.accountID = accountID
        self.organizationID = organizationID
        self.note = note
        self.disabled = disabled
        self.cachedPlan = cachedPlan
        self.importSource = importSource
    }
}

func stableAccountID(_ record: DirectAccountRecord) -> String? {
    guard let raw = record.accountID?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty, !raw.hasPrefix("key:") else { return nil }
    return raw
}

func legacyImportSource(note: String?) -> String? {
    switch note {
    case "Imported from Codex CLI": return "codex-cli"
    case "Imported from Claude CLI": return "claude-cli"
    case "Imported from Gemini CLI": return "gemini-cli"
    case "Imported from Kimi CLI": return "kimi-cli"
    case "Imported from Qwen CLI": return "qwen-cli"
    case "Imported from OpenCode": return "opencode"
    case "Imported from OMP": return "omp"
    case "Imported from Hermes": return "hermes"
    case "Imported from Pi": return "pi"
    default: return nil
    }
}

func importSourcesMatch(_ owned: String, _ candidate: String) -> Bool {
    owned == candidate || (!owned.contains(":") && candidate.hasPrefix(owned + ":"))
}

/// A ChatGPT account ID names the workspace, and its members share it. Only the email tells them apart.
/// CLIProxyAPI shows the file name, such as codex-dev@example.com-team.json, when it knows no email.
private func areDifferentWorkspaceMembers(_ provider: ProviderKind, plan: String?, _ lhs: String, _ rhs: String) -> Bool {
    guard provider == .codex, let plan, !["Free", "Go", "Plus", "Pro", "Prolite", "Promax"].contains(plan),
          lhs.contains("@"), rhs.contains("@") else { return false }
    let (lhs, rhs) = (lhs.lowercased(), rhs.lowercased())
    return lhs != rhs && !(lhs.hasSuffix(".json") && lhs.contains("-" + rhs))
}

func directAccountIdentitiesCompatible(_ lhs: DirectAccountRecord, _ rhs: DirectAccountRecord) -> Bool {
    guard lhs.provider == rhs.provider,
          !areDifferentWorkspaceMembers(lhs.provider, plan: lhs.cachedPlan ?? rhs.cachedPlan, lhs.email, rhs.email) else { return false }
    if let a = stableAccountID(lhs), let b = stableAccountID(rhs), a != b { return false }
    if let a = lhs.organizationID?.lowercased(), let b = rhs.organizationID?.lowercased(),
       !a.isEmpty, !b.isEmpty, a != b {
        return false
    }
    return true
}

func directAccountMatches(existing: DirectAccountRecord, incoming: DirectAccountRecord) -> Bool {
    guard directAccountIdentitiesCompatible(existing, incoming) else { return false }
    if let id = stableAccountID(existing), id == stableAccountID(incoming) { return true }
    if let owned = existing.importSource, let source = incoming.importSource, importSourcesMatch(owned, source) {
        return true
    }
    if let id = existing.accountID, !id.isEmpty, id == incoming.accountID { return true }
    return existing.email.lowercased() == incoming.email.lowercased()
}

// MARK: - Unified Account & Quota Models

struct SourceHealth: Equatable, Codable {
    let sourceID: String
    let name: String
    let kind: PoolSourceKind
    let ok: Bool
    let summary: String
    let error: String?
    var localNetworkBlocked = false
    var gatewayEndpoint: String?
    var gatewayUsage: GatewayUsageReport?
}

enum PoolAccountState: Equatable, Codable {
    case available
    case cooling
    case quotaExceeded
    case paused
    case reauthRequired
    case unavailable
    case unknown
}

enum RoutingPriorityTone: Equatable {
    case neutral
    case burnFirst
    case preserve
}

struct RoutingPriorityPresentation: Equatable {
    let label: String
    let tone: RoutingPriorityTone
    let symbolName: String?
}

struct PoolAccountCapabilities: Equatable, Codable {
    var canPauseResume: Bool = false
    var canCycleRouting: Bool = false
    var canEditPriority: Bool = false
    var canEditNote: Bool = false
    var canResetCooldown: Bool = false
    var canRefreshToken: Bool = false
    var canReauth: Bool = false
    var canRemove: Bool = false
    var canToggleWarmup: Bool = false
    var dashboardURL: URL? = nil
}

struct PoolAccount: Equatable, Identifiable, Codable {
    let id: String
    let sourceID: String
    let sourceKind: PoolSourceKind
    let sourceName: String
    let rawAccountID: String
    let authIndex: String?
    let accountID: String?
    let providerKind: ProviderKind
    let displayName: String
    let detailSubtitle: String
    let note: String?
    let disabled: Bool
    let requiresLogin: Bool
    let inCooldown: Bool
    let cooldownCount: Int
    let state: PoolAccountState
    let plan: String?
    let priority: Int?
    let routingPolicy: String?
    let securityWorkAuthorized: Bool
    let limitWarmupEnabled: Bool?
    let quotaPlugin: String?
    let runtimeRequests: Int?
    let authMethod: String?
    let capabilities: PoolAccountCapabilities

    init(
        id: String,
        sourceID: String,
        sourceKind: PoolSourceKind,
        sourceName: String,
        rawAccountID: String,
        authIndex: String?,
        accountID: String?,
        providerKind: ProviderKind,
        displayName: String,
        detailSubtitle: String,
        note: String?,
        disabled: Bool,
        requiresLogin: Bool,
        inCooldown: Bool,
        cooldownCount: Int,
        state: PoolAccountState,
        plan: String?,
        priority: Int?,
        routingPolicy: String?,
        securityWorkAuthorized: Bool,
        limitWarmupEnabled: Bool?,
        quotaPlugin: String?,
        runtimeRequests: Int?,
        authMethod: String? = nil,
        capabilities: PoolAccountCapabilities
    ) {
        self.id = id
        self.sourceID = sourceID
        self.sourceKind = sourceKind
        self.sourceName = sourceName
        self.rawAccountID = rawAccountID
        self.authIndex = authIndex
        self.accountID = accountID
        self.providerKind = providerKind
        self.displayName = displayName
        self.detailSubtitle = detailSubtitle
        self.note = note
        self.disabled = disabled
        self.requiresLogin = requiresLogin
        self.inCooldown = inCooldown
        self.cooldownCount = cooldownCount
        self.state = state
        self.plan = plan
        self.priority = priority
        self.routingPolicy = routingPolicy
        self.securityWorkAuthorized = securityWorkAuthorized
        self.limitWarmupEnabled = limitWarmupEnabled
        self.quotaPlugin = quotaPlugin
        self.runtimeRequests = runtimeRequests
        self.authMethod = authMethod
        self.capabilities = capabilities
    }

    func isActive(sourceHealth: [String: SourceHealth]) -> Bool {
        state == .available && !disabled && !requiresLogin && !inCooldown && sourceHealth[sourceID]?.ok != false
    }

    var routingPresentation: RoutingPriorityPresentation? {
        if let policy = routingPolicy?.lowercased() {
            switch policy {
            case "burn_first", "burn-first":
                return RoutingPriorityPresentation(label: "Burn first", tone: .burnFirst, symbolName: "flame.fill")
            case "preserve":
                return RoutingPriorityPresentation(label: "Preserve", tone: .preserve, symbolName: "shield")
            default:
                return RoutingPriorityPresentation(label: "Normal", tone: .neutral, symbolName: nil)
            }
        }
        if capabilities.canCycleRouting {
            return routingPriorityPresentation(priority)
        }
        return nil
    }

    func updating(
        note: String?? = nil,
        detailSubtitle: String? = nil,
        disabled: Bool? = nil,
        inCooldown: Bool? = nil,
        cooldownCount: Int? = nil,
        state: PoolAccountState? = nil,
        priority: Int?? = nil,
        routingPolicy: String?? = nil,
        limitWarmupEnabled: Bool?? = nil
    ) -> PoolAccount {
        PoolAccount(
            id: id,
            sourceID: sourceID,
            sourceKind: sourceKind,
            sourceName: sourceName,
            rawAccountID: rawAccountID,
            authIndex: authIndex,
            accountID: accountID,
            providerKind: providerKind,
            displayName: displayName,
            detailSubtitle: detailSubtitle ?? self.detailSubtitle,
            note: note ?? self.note,
            disabled: disabled ?? self.disabled,
            requiresLogin: requiresLogin,
            inCooldown: inCooldown ?? self.inCooldown,
            cooldownCount: cooldownCount ?? self.cooldownCount,
            state: state ?? self.state,
            plan: plan,
            priority: priority ?? self.priority,
            routingPolicy: routingPolicy ?? self.routingPolicy,
            securityWorkAuthorized: securityWorkAuthorized,
            limitWarmupEnabled: limitWarmupEnabled ?? self.limitWarmupEnabled,
            quotaPlugin: quotaPlugin,
            runtimeRequests: runtimeRequests,
            authMethod: authMethod,
            capabilities: capabilities
        )
    }
}

func inferDirectAuthMethod(for record: DirectAccountRecord) -> String {
    switch record.provider {
    case .claude, .codex, .copilot, .gemini, .antigravity, .grok, .kimi, .qwen:
        return "OAuth"
    case .devin:
        if record.importSource?.hasPrefix("omp") == true || record.note?.contains("OMP") == true {
            return "OAuth"
        }
        return "API Key"
    case .opencode, .zcode, .openrouter, .deepseek, .other:
        return "API Key"
    }
}

struct AccountUsage: Equatable, Codable {
    let requests: Int
    let failures: Int
    let tokens: Int

    init(requests: Int, failures: Int, tokens: Int) {
        self.requests = requests
        self.failures = failures
        self.tokens = tokens
    }

    init?(json: [String: Any]) {
        guard let requests = json["requests"] as? Int else { return nil }
        self.requests = requests
        self.failures = json["failures"] as? Int ?? 0
        self.tokens = json["tokens"] as? Int ?? 0
    }
}

/// Usage counters and grant counts arrive from independent sources. Discard an
/// invalid total instead of trapping or wrapping it into a plausible figure.
func countSum(_ values: some Sequence<Int>) -> Int? {
    var total = 0
    for value in values {
        guard value >= 0, value <= Int.max - total else { return nil }
        total += value
    }
    return total
}

struct UsageOverview: Equatable {
    let totalRequests: Int
    let successCount: Int
    let failureCount: Int
    let canceledCount: Int
    let totalTokens: Int
    let estimatedCost: Double?
    let pricedRequests: Int?
    let timeline: [(date: Date, tokens: Double)]

    static func == (lhs: UsageOverview, rhs: UsageOverview) -> Bool {
        guard lhs.totalRequests == rhs.totalRequests,
              lhs.successCount == rhs.successCount,
              lhs.failureCount == rhs.failureCount,
              lhs.canceledCount == rhs.canceledCount,
              lhs.totalTokens == rhs.totalTokens,
              lhs.estimatedCost == rhs.estimatedCost,
              lhs.pricedRequests == rhs.pricedRequests,
              lhs.timeline.count == rhs.timeline.count else { return false }
        for (a, b) in zip(lhs.timeline, rhs.timeline) {
            if a.date != b.date || a.tokens != b.tokens { return false }
        }
        return true
    }

    var reportsOutcomes: Bool {
        countSum([successCount, failureCount, canceledCount]) == totalRequests
    }

    var errorRate: Double {
        totalRequests > 0 ? Double(failureCount) / Double(totalRequests) * 100 : 0
    }

    func tokenSeries(period: UsagePeriod, now: Date = Date()) -> [Double] {
        let bucket = period.bucketSeconds
        let start = now.addingTimeInterval(-period.seconds).timeIntervalSince1970
        let count = Int(period.seconds / bucket)
        var bins = Array(repeating: 0.0, count: count)
        for point in timeline {
            let time = point.date.timeIntervalSince1970
            guard time >= start, time <= now.timeIntervalSince1970 else { continue }
            let index = min(count - 1, Int((time - start) / bucket))
            bins[index] += point.tokens
        }
        return bins
    }

    static func merge(_ items: [UsageOverview]) -> UsageOverview? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 { return items[0] }
        guard let totalReq = countSum(items.map(\.totalRequests)),
              let totalSuccess = countSum(items.map(\.successCount)),
              let totalFail = countSum(items.map(\.failureCount)),
              let totalCancel = countSum(items.map(\.canceledCount)),
              let totalTok = countSum(items.map(\.totalTokens)) else { return nil }
        let costs = items.compactMap(\.estimatedCost)
        let totalCost = costs.isEmpty ? nil : costs.reduce(0, +)
        let priced = items.compactMap(\.pricedRequests)
        let totalPriced = priced.isEmpty ? nil : countSum(priced)
        let allTimeline = items.flatMap(\.timeline).sorted { $0.date < $1.date }
        return UsageOverview(
            totalRequests: totalReq,
            successCount: totalSuccess,
            failureCount: totalFail,
            canceledCount: totalCancel,
            totalTokens: totalTok,
            estimatedCost: totalCost,
            pricedRequests: totalPriced,
            timeline: allTimeline
        )
    }
}


private struct UsageTimelinePointCoding: Codable, Equatable {
    let date: Date
    let tokens: Double
}

extension UsageOverview: Codable {
    private enum CodingKeys: String, CodingKey {
        case totalRequests, successCount, failureCount, canceledCount, totalTokens, estimatedCost, pricedRequests, timeline
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            totalRequests: try c.decode(Int.self, forKey: .totalRequests),
            successCount: try c.decode(Int.self, forKey: .successCount),
            failureCount: try c.decode(Int.self, forKey: .failureCount),
            canceledCount: try c.decode(Int.self, forKey: .canceledCount),
            totalTokens: try c.decode(Int.self, forKey: .totalTokens),
            estimatedCost: try c.decodeIfPresent(Double.self, forKey: .estimatedCost),
            pricedRequests: try c.decodeIfPresent(Int.self, forKey: .pricedRequests),
            timeline: (try c.decodeIfPresent([UsageTimelinePointCoding].self, forKey: .timeline) ?? []).map { ($0.date, $0.tokens) }
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(totalRequests, forKey: .totalRequests)
        try c.encode(successCount, forKey: .successCount)
        try c.encode(failureCount, forKey: .failureCount)
        try c.encode(canceledCount, forKey: .canceledCount)
        try c.encode(totalTokens, forKey: .totalTokens)
        try c.encodeIfPresent(estimatedCost, forKey: .estimatedCost)
        try c.encodeIfPresent(pricedRequests, forKey: .pricedRequests)
        try c.encode(timeline.map { UsageTimelinePointCoding(date: $0.date, tokens: $0.tokens) }, forKey: .timeline)
    }
}

struct PoolBarRuntimeCache: Codable, Equatable {
    static let currentVersion = 1

    let version: Int
    let fetchedAt: Date
    let usagePeriodRaw: String
    let accounts: [PoolAccount]
    let quotas: [String: AccountQuota]
    let quotaErrors: [String]
    let accountUsage: [String: AccountUsage]
    let overview: UsageOverview?
    let overviewIsLocalCLI: Bool
    let sourceHealth: [String: SourceHealth]
    let providerIncidents: [String: ProviderIncident]
    /// Older than `fetchedAt` while a server is still counting: then the usage is from an earlier refresh.
    let usageFetchedAt: Date

    init(
        fetchedAt: Date,
        usagePeriodRaw: String,
        accounts: [PoolAccount],
        quotas: [String: AccountQuota],
        quotaErrors: Set<String>,
        accountUsage: [String: AccountUsage],
        overview: UsageOverview?,
        overviewIsLocalCLI: Bool,
        sourceHealth: [String: SourceHealth],
        providerIncidents: [String: ProviderIncident],
        usageFetchedAt: Date? = nil
    ) {
        self.version = Self.currentVersion
        self.fetchedAt = fetchedAt
        self.usageFetchedAt = usageFetchedAt ?? fetchedAt
        self.usagePeriodRaw = usagePeriodRaw
        self.accounts = accounts
        self.quotas = quotas
        self.quotaErrors = quotaErrors.sorted()
        self.accountUsage = accountUsage
        self.overview = overview
        self.overviewIsLocalCLI = overviewIsLocalCLI
        self.sourceHealth = sourceHealth
        self.providerIncidents = providerIncidents
    }

    private enum CodingKeys: String, CodingKey {
        case version, fetchedAt, usagePeriodRaw, accounts, quotas, quotaErrors, accountUsage
        case overview, overviewIsLocalCLI, sourceHealth, providerIncidents, usageFetchedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decode(Int.self, forKey: .version)
        self.fetchedAt = try c.decode(Date.self, forKey: .fetchedAt)
        self.usageFetchedAt = try c.decodeIfPresent(Date.self, forKey: .usageFetchedAt) ?? fetchedAt
        self.usagePeriodRaw = try c.decode(String.self, forKey: .usagePeriodRaw)
        self.accounts = try c.decodeIfPresent([PoolAccount].self, forKey: .accounts) ?? []
        self.quotas = try c.decodeIfPresent([String: AccountQuota].self, forKey: .quotas) ?? [:]
        self.quotaErrors = try c.decodeIfPresent([String].self, forKey: .quotaErrors) ?? []
        self.accountUsage = try c.decodeIfPresent([String: AccountUsage].self, forKey: .accountUsage) ?? [:]
        self.overview = try c.decodeIfPresent(UsageOverview.self, forKey: .overview)
        self.overviewIsLocalCLI = try c.decodeIfPresent(Bool.self, forKey: .overviewIsLocalCLI) ?? false
        self.sourceHealth = try c.decodeIfPresent([String: SourceHealth].self, forKey: .sourceHealth) ?? [:]
        self.providerIncidents = try c.decodeIfPresent([String: ProviderIncident].self, forKey: .providerIncidents) ?? [:]
    }

    var usagePeriod: UsagePeriod? { UsagePeriod(rawValue: usagePeriodRaw) }

    /// The menu and CLI share one file. A delayed local scan or incident check may
    /// supplement its own snapshot, but must not replace a newer refresh.
    @discardableResult
    func save(to url: URL, supplement: Bool) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return false }
        // The data file is atomically replaced, so use a stable sibling for the lock.
        let lock = open(url.path + ".lock", O_CREAT | O_WRONLY | O_EXLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        if supplement {
            struct Header: Decodable {
                let fetchedAt: Date
                let usagePeriodRaw: String
            }
            guard let current = try? Data(contentsOf: url),
                  let header = try? JSONDecoder().decode(Header.self, from: current),
                  header.fetchedAt == fetchedAt, header.usagePeriodRaw == usagePeriodRaw else { return false }
        }
        return writeUserOnlyAtomically(data, to: url)
    }
}

enum UsagePeriod: String, CaseIterable, Identifiable, Codable {
    case day = "Last 24 hours"
    case week = "Last 7 days"
    case month = "Last 30 days"
    var id: Self { self }
    var shortLabel: String { self == .day ? "24h" : self == .week ? "7d" : "30d" }
    var seconds: TimeInterval { self == .day ? 86_400 : self == .week ? 604_800 : 2_592_000 }
    var bucketSeconds: TimeInterval { self == .day ? 3_600 : self == .week ? 43_200 : 86_400 }
    var codexLBTimeframe: String { self == .day ? "1d" : self == .week ? "7d" : "30d" }

    var next: UsagePeriod {
        switch self {
        case .day: return .week
        case .week: return .month
        case .month: return .day
        }
    }

    /// The server ignores a field that it does not know, and then counts its whole history.
    func easyCPAQuery(ending end: Date = Date()) -> [String: Any] {
        ["start": end.addingTimeInterval(-seconds).formatted(.iso8601), "end": end.formatted(.iso8601)]
    }
}

// MARK: - Quota Windows & Reset Credits

struct QuotaWindow: Equatable, Codable {
    let label: String
    let remaining: Double?
    let reset: Date?
    let duration: TimeInterval?
    /// The provider gave no number, only that a limit is reached.
    var assumed: Bool?

    func pace(now: Date = Date()) -> (expected: Double, text: String)? {
        guard let rawRemaining = remaining, let reset, let duration, duration > 0 else { return nil }
        let clampedRemaining = min(100, max(0, rawRemaining))
        let until = reset.timeIntervalSince(now)
        guard until > 0, until < duration else { return nil }
        let expected = min(100, max(0, until / duration * 100))
        if clampedRemaining <= 0.1 { return (expected, "Empty until reset") }
        let elapsed = duration - until
        let used = 100 - clampedRemaining
        guard elapsed >= max(300, duration * 0.05) else { return nil }
        if used <= 0.1 { return (expected, "Unused") }
        let rate = used / elapsed
        let remainingTime = clampedRemaining / rate
        if remainingTime < until - 60 {
            return (expected, "Runs out in \(shortDuration(remainingTime))")
        }
        let reserve = Int((clampedRemaining - rate * until).rounded())
        if reserve >= 5 { return (expected, "\(reserve)% in reserve") }
        return (expected, "On pace")
    }
}

enum QuotaResetKind: Equatable, Codable {
    case claudeGrant(grantID: String, organizationID: String?, clears: [String], label: String)
    case codexCredit(creditID: String?)
    case codexLBCredit
}

/// Reset credits are lost when they expire unused, so their expiry is shown next to them:
/// the time left within a week, the date beyond that.
enum ResetExpiryUrgency: Equatable { case relaxed, soon, urgent }

private let resetExpiryDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "MMM d"
    return formatter
}()

func resetExpiryInfo(_ expiresAt: Date?, now: Date = Date()) -> (text: String, urgency: ResetExpiryUrgency)? {
    guard let expiresAt else { return nil }
    let left = expiresAt.timeIntervalSince(now)
    guard left > 0 else { return nil }
    if left > 7 * 86_400 { return ("until \(resetExpiryDateFormatter.string(from: expiresAt))", .relaxed) }
    let urgency: ResetExpiryUrgency = left <= 6 * 3600 ? .urgent : left <= 48 * 3600 ? .soon : .relaxed
    return ("\(shortDuration(left)) left", urgency)
}

/// codex-lb reports reset-credit expiry only while its "Reset-credit polling" background job is on.
let codexLBUnknownExpiryHint = "codex-lb did not report when these credits expire. Turn on Reset-credit polling in codex-lb Settings › Background jobs to show it."

/// Notification tiers (seconds before expiry), widest first.
let resetExpiryAlertTiers: [(seconds: TimeInterval, tag: String)] = [(172_800, "48h"), (43_200, "12h"), (10_800, "3h")]

/// The single tier to announce now, or nil. Already-passed wider tiers are marked delivered
/// so that a credit first seen close to expiry produces one notification, not three.
func resetExpiryAlertToDeliver(left: TimeInterval, delivered: Set<String>, keyPrefix: String) -> (key: String, covered: [String])? {
    guard left > 0 else { return nil }
    let reached = resetExpiryAlertTiers.filter { left <= $0.seconds }
    guard let tightest = reached.last else { return nil }
    let key = "\(keyPrefix)|\(tightest.tag)"
    guard !delivered.contains(key) else { return nil }
    return (key, reached.map { "\(keyPrefix)|\($0.tag)" })
}

struct QuotaResetOption: Equatable, Codable {
    let id: String
    let buttonTitle: String
    let shortTitle: String
    let detailText: String
    let remainingCount: Int
    let expiresAt: Date?
    let kind: QuotaResetKind
}

struct AccountQuota: Equatable, Codable {
    let windows: [QuotaWindow]
    let plan: String?
    let balance: String?
    let resetCredits: Int?
    let creditExpiry: Date?
    let resetOptions: [QuotaResetOption]
    /// When PoolBar asked the provider for these limits. Nil when a server reports what it knows on each refresh.
    var readAt: Date?

    init(
        windows: [QuotaWindow],
        plan: String? = nil,
        balance: String? = nil,
        resetCredits: Int? = nil,
        creditExpiry: Date? = nil,
        resetOptions: [QuotaResetOption] = []
    ) {
        self.windows = windows
        self.plan = plan
        self.balance = balance
        self.resetCredits = resetCredits
        self.creditExpiry = creditExpiry
        self.resetOptions = resetOptions
    }

    init(provider: String, json: [String: Any], now: Date = Date()) {
        var rows: [QuotaWindow] = []
        var claudeCredits: String?
        func remaining(_ value: Any?) -> Double? {
            guard let used = quotaNumber(value) else { return nil }
            return min(100, max(0, 100 - used))
        }
        let lowerProvider = provider.lowercased()
        let spendLimit = (json["spend_control"] as? [String: Any])?["individual_limit"] as? [String: Any]
        if lowerProvider == "claude" || lowerProvider == "anthropic" {
            for (key, label, duration) in [
                ("five_hour", "5h", 18_000.0), ("seven_day", "Weekly", 604_800.0),
                ("seven_day_opus", "Opus", 604_800.0), ("seven_day_sonnet", "Sonnet", 604_800.0),
                ("seven_day_cowork", "Cowork", 604_800.0), ("seven_day_oauth_apps", "OAuth apps", 604_800.0),
                ("iguana_necktie", "Fable / Mythos", 604_800.0)
            ] {
                guard let row = json[key] as? [String: Any] else { continue }
                let left = remaining(row["utilization"])
                let reset = quotaDate(row["resets_at"] ?? row["resetsAt"])
                if left != nil || reset != nil {
                    rows.append(QuotaWindow(label: label, remaining: left, reset: reset, duration: duration))
                }
            }
            for entry in json["limits"] as? [[String: Any]] ?? [] {
                let kind = (entry["kind"] as? String ?? "").lowercased()
                let group = (entry["group"] as? String ?? "").lowercased()
                let scope = entry["scope"] as? [String: Any]
                let model = scope?["model"] as? [String: Any]
                let rawModelName = ((model?["display_name"] ?? model?["displayName"] ?? model?["id"]) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let label: String?
                let duration: Double?
                if let rawModelName, !rawModelName.isEmpty {
                    label = rawModelName.lowercased() == "fable" ? "Fable / Mythos" : rawModelName
                    duration = (group == "weekly" || kind.contains("weekly")) ? 604_800.0
                        : (group == "session" || kind.contains("session")) ? 18_000.0 : nil
                } else if kind == "session" && !rows.contains(where: { $0.label == "5h" }) {
                    label = "5h"
                    duration = 18_000.0
                } else if kind == "weekly_all" && !rows.contains(where: { $0.label == "Weekly" }) {
                    label = "Weekly"
                    duration = 604_800.0
                } else {
                    label = nil
                    duration = nil
                }
                guard let label, !rows.contains(where: { $0.label.lowercased() == label.lowercased() }) else { continue }
                let left = remaining(entry["percent_precise"] ?? entry["percentPrecise"] ?? entry["percent"])
                let reset = quotaDate(entry["resets_at"] ?? entry["resetsAt"])
                if left != nil || reset != nil {
                    rows.append(QuotaWindow(label: label, remaining: left, reset: reset, duration: duration))
                }
            }
            if let extra = (json["extra_usage"] ?? json["extraUsage"]) as? [String: Any], extra["is_enabled"] as? Bool == true {
                // Usage credits, read the way the Claude app reads them: amounts in cents, the cap resets with the UTC calendar month.
                let used = quotaNumber(extra["used_credits"]), cap = quotaNumber(extra["monthly_limit"])
                let percent = quotaNumber(extra["utilization"]) ?? cap.flatMap { cap in used.map { cap > 0 ? $0 / cap * 100 : 100 } }
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = .gmt
                let month = utc.dateInterval(of: .month, for: now)
                if let left = remaining(percent) {
                    rows.append(QuotaWindow(label: "Extra usage", remaining: left, reset: month?.end, duration: month?.duration))
                }
                if let used {
                    let style = FloatingPointFormatStyle<Double>.Currency(code: extra["currency"] as? String ?? "USD").locale(Locale(identifier: "en_US"))
                    let money = { (cents: Double) in (cents / 100).formatted(style) }
                    claudeCredits = cap.map { "\(money(used)) / \(money($0)) credits" } ?? "\(money(used)) credits used"
                }
            }
        } else if lowerProvider == "codex" || lowerProvider == "openai" {
            func addLimits(_ value: Any?, prefix: String = "") {
                guard let limit = value as? [String: Any] else { return }
                for (snake, camel, fallback) in [("primary_window", "primaryWindow", "Primary"), ("secondary_window", "secondaryWindow", "Secondary")] {
                    guard let row = (limit[snake] ?? limit[camel]) as? [String: Any] else { continue }
                    let duration = quotaNumber(row["limit_window_seconds"] ?? row["limitWindowSeconds"])
                    if duration == 0 { continue }
                    let label = codexWindowLabel(duration, fallback: fallback)
                    let reset = quotaDate(row["reset_at"] ?? row["resetAt"])
                        ?? quotaNumber(row["reset_after_seconds"] ?? row["resetAfterSeconds"]).map { now.addingTimeInterval($0) }
                    let reached = limit["limit_reached"] as? Bool == true || limit["allowed"] as? Bool == false
                    let left = remaining(row["used_percent"] ?? row["usedPercent"])
                    let assumed = left == nil && reached && reset != nil
                    rows.append(QuotaWindow(label: prefix + label, remaining: assumed ? 0 : left, reset: reset, duration: duration, assumed: assumed ? true : nil))
                }
            }
            addLimits(json["rate_limit"] ?? json["rateLimit"])
            addLimits(json["code_review_rate_limit"] ?? json["codeReviewRateLimit"], prefix: "Review ")
            for entry in (json["additional_rate_limits"] ?? json["additionalRateLimits"]) as? [[String: Any]] ?? [] {
                let label = (entry["limit_name"] ?? entry["limitName"]) as? String ?? "Additional"
                addLimits(entry["rate_limit"] ?? entry["rateLimit"], prefix: label + " ")
            }
            if let spendLimit {
                let reset = quotaDate(spendLimit["reset_at"])
                // Workspace spend limits reset monthly: the pace window is the calendar month before the reset.
                let duration = reset.flatMap { r in Calendar.current.date(byAdding: .month, value: -1, to: r).map { r.timeIntervalSince($0) } }
                let left = quotaNumber(spendLimit["remaining_percent"]).map { min(100, max(0, $0)) }
                rows.append(QuotaWindow(label: "Monthly", remaining: left, reset: reset, duration: duration))
            }
        } else if lowerProvider == "plugin" || lowerProvider == "antigravity" || lowerProvider == "gemini" {
            for group in json["groups"] as? [[String: Any]] ?? [] {
                let title = (group["displayName"] ?? group["display_name"]) as? String
                for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                    let window = bucket["window"] as? String
                    let left = quotaNumber(bucket["remainingFraction"] ?? bucket["remaining_fraction"]).map { min(100, max(0, $0 * 100)) }
                    let reset = quotaDate(bucket["resetTime"] ?? bucket["reset_time"])
                    let label = [title, window].compactMap { $0 }.joined(separator: " · ")
                    rows.append(QuotaWindow(label: label.isEmpty ? "Quota" : label, remaining: left, reset: reset, duration: nil))
                }
            }
        } else if lowerProvider == "copilot",
                  let snapshots = json["quota_snapshots"] as? [String: Any] {
            for (key, label) in [("premium_interactions", "Premium"), ("chat", "Chat"), ("completions", "Completions")] {
                guard let row = snapshots[key] as? [String: Any] else { continue }
                let left = row["unlimited"] as? Bool == true ? 100 : quotaNumber(row["percent_remaining"]).map { min(100, max(0, $0)) }
                rows.append(QuotaWindow(label: label, remaining: left, reset: quotaDate(json["quota_reset_date_utc"] ?? json["quota_reset_date"]), duration: nil))
            }
        } else if lowerProvider == "kimi" || lowerProvider == "moonshot" {
            for (idx, entry) in (json["limits"] as? [[String: Any]] ?? []).enumerated() {
                let detail = (entry["detail"] as? [String: Any]) ?? entry
                let windowObj = entry["window"] as? [String: Any]
                let durVal = quotaNumber(windowObj?["duration"])
                let unit = (windowObj?["timeUnit"] ?? windowObj?["time_unit"]) as? String ?? ""
                let durationSeconds: TimeInterval? = {
                    guard let durVal, durVal > 0 else { return nil }
                    let lowerUnit = unit.lowercased()
                    if lowerUnit.contains("day") { return durVal * 86_400 }
                    if lowerUnit.contains("hour") { return durVal * 3_600 }
                    if lowerUnit.contains("minute") { return durVal * 60 }
                    return durVal
                }()
                let limit = quotaNumber(detail["limit"])
                let used = quotaNumber(detail["used"])
                let explicitRem = quotaNumber(detail["remaining"])
                let pctLeft: Double? = {
                    if let limit, limit > 0 {
                        if let explicitRem { return min(100, max(0, explicitRem / limit * 100)) }
                        if let used { return min(100, max(0, (limit - used) / limit * 100)) }
                    }
                    if let ratio = quotaNumber(detail["used_ratio"] ?? detail["usedRatio"]) {
                        let pct = ratio <= 1.0 ? ratio * 100 : ratio
                        return min(100, max(0, 100 - pct))
                    }
                    return remaining(detail["used_percent"] ?? detail["usedPercent"])
                }()
                let reset = quotaDate(detail["reset_at"] ?? detail["resetAt"] ?? detail["reset_time"] ?? detail["resetTime"])
                    ?? quotaNumber(detail["ttl"]).map { now.addingTimeInterval($0) }
                let rawLabel = (entry["name"] ?? entry["scope"]) as? String
                let label: String = {
                    if let d = durationSeconds {
                        if abs(d - 18_000) < 600 { return "5h" }
                        if abs(d - 604_800) < 3_600 { return "Weekly" }
                    }
                    if let rawLabel, !rawLabel.isEmpty { return rawLabel }
                    return idx == 0 ? "5h" : "Weekly"
                }()
                if pctLeft != nil || reset != nil {
                    rows.append(QuotaWindow(label: label, remaining: pctLeft, reset: reset, duration: durationSeconds))
                }
            }
            // The Kimi CLI labels this one "Weekly limit"; `limits` holds the shorter windows.
            if !rows.contains(where: { $0.label == "Weekly" }), let usage = json["usage"] as? [String: Any],
               let limit = quotaNumber(usage["limit"]), limit > 0 {
                let left = quotaNumber(usage["remaining"]) ?? limit - (quotaNumber(usage["used"]) ?? 0)
                let reset = quotaDate(usage["reset_at"] ?? usage["resetAt"] ?? usage["reset_time"] ?? usage["resetTime"])
                rows.append(QuotaWindow(label: "Weekly", remaining: min(100, max(0, left / limit * 100)), reset: reset, duration: 604_800))
            }
            if let usages = json["usages"] as? [String: Any] {
                for (key, label) in [("limit_month_code", "Code Monthly"), ("limit_month_total", "Monthly")] {
                    guard let item = usages[key] as? [String: Any],
                          let ratio = quotaNumber(item["used_ratio"] ?? item["usedRatio"]) else { continue }
                    let usedPct = ratio <= 1.0 ? ratio * 100 : ratio
                    let left = min(100, max(0, 100 - usedPct))
                    let reset = quotaDate(item["reset_at"] ?? item["resetAt"] ?? item["reset_time"] ?? item["resetTime"])
                    rows.append(QuotaWindow(label: label, remaining: left, reset: reset, duration: 2_592_000))
                }
            }
        } else if lowerProvider == "grok" || lowerProvider == "xai" {
            func parseGrokWindow(_ dict: [String: Any], label: String, duration: TimeInterval?) {
                let pctLeft: Double? = {
                    if let rem = quotaNumber(dict["remaining_percent"] ?? dict["remainingPercent"]) {
                        return min(100, max(0, rem))
                    }
                    if let used = quotaNumber(dict["used_percent"] ?? dict["usedPercent"] ?? dict["usage_percent"] ?? dict["usagePercent"]) {
                        return min(100, max(0, 100 - used))
                    }
                    if let limit = quotaNumber(dict["limit"] ?? dict["quota"] ?? dict["total"] ?? dict["credits_limit"] ?? dict["creditsLimit"]), limit > 0 {
                        if let rem = quotaNumber(dict["remaining"] ?? dict["credits_remaining"] ?? dict["creditsRemaining"]) {
                            return min(100, max(0, rem / limit * 100))
                        }
                        if let used = quotaNumber(dict["used"] ?? dict["credits_used"] ?? dict["creditsUsed"]) {
                            return min(100, max(0, (limit - used) / limit * 100))
                        }
                    }
                    return nil
                }()
                let reset = quotaDate(dict["reset_at"] ?? dict["resetAt"] ?? dict["period_end"] ?? dict["periodEnd"] ?? dict["resets_at"] ?? dict["resetsAt"])
                if pctLeft != nil || reset != nil {
                    rows.append(QuotaWindow(label: label, remaining: pctLeft, reset: reset, duration: duration))
                }
            }
            let month = (json["monthly_billing"] as? [String: Any])?["config"] as? [String: Any]
            func amount(_ key: String) -> Double? { quotaNumber((month?[key] as? [String: Any])?["val"]) }
            let monthlyLimit = amount("monthlyLimit") ?? 0
            if let config = json["config"] as? [String: Any], let period = config["currentPeriod"] as? [String: Any] {
                let left = remaining(config["creditUsagePercent"])
                let type = period["type"] as? String ?? ""
                let (label, duration): (String, Double?) = type.hasSuffix("WEEKLY") ? ("Weekly", 604_800)
                    : type.hasSuffix("MONTHLY") ? ("Monthly", 2_592_000) : ("Credits", nil)
                // Without a percentage, the monthly amount is the limit that counts.
                if left != nil || monthlyLimit <= 0 {
                    rows.append(QuotaWindow(label: label, remaining: left, reset: quotaDate(period["end"]), duration: duration))
                }
            }
            if monthlyLimit > 0, rows.first?.label != "Monthly" {
                rows.append(QuotaWindow(label: "Monthly", remaining: remaining(amount("used").map { $0 / monthlyLimit * 100 }),
                                        reset: quotaDate(month?["billingPeriodEnd"]), duration: 2_592_000))
            }
            for (key, label, dur) in [
                ("session", "5h", 18_000.0), ("five_hour", "5h", 18_000.0),
                ("daily", "Daily", 86_400.0),
                ("weekly", "Weekly", 604_800.0),
                ("monthly", "Monthly", 2_592_000.0),
            ] {
                if let w = json[key] as? [String: Any] {
                    parseGrokWindow(w, label: label, duration: dur)
                }
            }
            for entry in (json["windows"] ?? json["limits"]) as? [[String: Any]] ?? [] {
                let label = (entry["label"] ?? entry["name"] ?? entry["window"]) as? String ?? "Quota"
                let dur = quotaNumber(entry["window_seconds"] ?? entry["windowSeconds"])
                parseGrokWindow(entry, label: label, duration: dur)
            }
            if rows.isEmpty {
                let target = (json["billing"] as? [String: Any]) ?? (json["usage"] as? [String: Any]) ?? json
                parseGrokWindow(target, label: "Billing", duration: nil)
            }
        } else if lowerProvider == "zcode" || lowerProvider == "zai" || lowerProvider == "z.ai" || lowerProvider == "glm" || lowerProvider == "bigmodel" {
            let dataObj = (json["data"] as? [String: Any]) ?? json
            for (idx, entry) in (dataObj["limits"] as? [[String: Any]] ?? []).enumerated() {
                let kind = ((entry["type"] as? String) ?? "").uppercased()
                let unit = quotaInt(entry["unit"])
                let (label, duration): (String, TimeInterval?) = {
                    switch unit {
                    case 3: return ("5h", 18_000.0)
                    case 6: return ("Weekly", 604_800.0)
                    case 5: return (kind == "TIME_LIMIT" ? "MCP Monthly" : "Monthly", 2_592_000.0)
                    default:
                        if kind == "TIME_LIMIT" { return ("MCP", nil) }
                        return (idx == 0 ? "5h" : "Weekly", idx == 0 ? 18_000.0 : 604_800.0)
                    }
                }()
                let left = remaining(entry["percentage"] ?? entry["used_percent"] ?? entry["usedPercent"])
                let reset = quotaDate(entry["nextResetTime"] ?? entry["next_reset_time"] ?? entry["resetAt"] ?? entry["reset_at"])
                if left != nil || reset != nil {
                    rows.append(QuotaWindow(label: label, remaining: left, reset: reset, duration: duration))
                }
            }
        } else if lowerProvider == "devin" || lowerProvider == "cognition" || lowerProvider == "swe2" {
            let dataObj = (json["data"] as? [String: Any]) ?? json
            let billed = quotaNumber(dataObj["billed_acus"] ?? dataObj["billedAcus"] ?? dataObj["used_acus"] ?? dataObj["usedAcus"])
            let limit = quotaNumber(dataObj["acu_limit"] ?? dataObj["acuLimit"] ?? dataObj["limit_acus"] ?? dataObj["limitAcus"] ?? dataObj["total_acus"])
            let explicitRem = quotaNumber(dataObj["remaining_acus"] ?? dataObj["remainingAcus"])
            let pctLeft: Double? = {
                if let rem = quotaNumber(dataObj["remaining_percent"] ?? dataObj["remainingPercent"]) {
                    return min(100, max(0, rem))
                }
                if let usedPct = quotaNumber(dataObj["used_percent"] ?? dataObj["usedPercent"]) {
                    return min(100, max(0, 100 - usedPct))
                }
                if let limit, limit > 0 {
                    if let explicitRem { return min(100, max(0, explicitRem / limit * 100)) }
                    if let billed { return min(100, max(0, (limit - billed) / limit * 100)) }
                }
                return nil
            }()
            let reset = quotaDate(dataObj["period_end"] ?? dataObj["periodEnd"] ?? dataObj["reset_at"] ?? dataObj["resetAt"])
            if pctLeft != nil || reset != nil {
                rows.append(QuotaWindow(label: "ACU", remaining: pctLeft, reset: reset, duration: 2_592_000))
            }
        } else if lowerProvider == "opencode" || lowerProvider == "opencode-go" || lowerProvider == "opencode-zen" {
            if let usageObj = json["usage"] as? [String: Any] {
                for (key, label, duration) in [
                    ("rolling", "5h", 18_000.0),
                    ("weekly", "Weekly", 604_800.0),
                    ("monthly", "Monthly", 2_592_000.0),
                ] {
                    guard let row = usageObj[key] as? [String: Any] else { continue }
                    let left = remaining(row["percent"] ?? row["used_percent"] ?? row["usedPercent"])
                    let reset = quotaDate(row["resetsAt"] ?? row["resets_at"] ?? row["resetAt"] ?? row["reset_at"])
                    if left != nil || reset != nil {
                        rows.append(QuotaWindow(label: label, remaining: left, reset: reset, duration: duration))
                    }
                }
            }
            if rows.isEmpty {
                let dataObj = (json["data"] as? [String: Any]) ?? json
                let limit = quotaNumber(dataObj["limit_usd"] ?? dataObj["limitUsd"] ?? dataObj["limit"])
                let used = quotaNumber(dataObj["used_usd"] ?? dataObj["usedUsd"] ?? dataObj["used"])
                let rem = quotaNumber(dataObj["remaining_usd"] ?? dataObj["remainingUsd"] ?? dataObj["balance"])
                let pctLeft: Double? = {
                    if let p = quotaNumber(dataObj["remaining_percent"] ?? dataObj["remainingPercent"]) { return min(100, max(0, p)) }
                    if let u = quotaNumber(dataObj["used_percent"] ?? dataObj["usedPercent"]) { return min(100, max(0, 100 - u)) }
                    if let limit, limit > 0 {
                        if let rem { return min(100, max(0, rem / limit * 100)) }
                        if let used { return min(100, max(0, (limit - used) / limit * 100)) }
                    }
                    return nil
                }()
                let reset = quotaDate(dataObj["reset_at"] ?? dataObj["resetAt"] ?? dataObj["period_end"])
                if pctLeft != nil || reset != nil {
                    rows.append(QuotaWindow(label: "Quota", remaining: pctLeft, reset: reset, duration: nil))
                }
            }
        } else if lowerProvider == "openrouter" {
            let dataObj = (json["data"] as? [String: Any]) ?? json
            if let limit = quotaNumber(dataObj["limit"]), limit > 0 {
                let rem = quotaNumber(dataObj["limit_remaining"]) ?? max(0, limit - (quotaNumber(dataObj["usage"]) ?? 0))
                let pct = min(100, max(0, rem / limit * 100))
                rows.append(QuotaWindow(label: "Credits", remaining: pct, reset: nil, duration: nil))
            } else if let freeObj = dataObj["free_model_daily_requests"] as? [String: Any],
                      let freeLimit = quotaNumber(freeObj["limit"]), freeLimit > 0 {
                let freeRem = quotaNumber(freeObj["remaining"]) ?? max(0, freeLimit - (quotaNumber(freeObj["used"]) ?? 0))
                let pct = min(100, max(0, freeRem / freeLimit * 100))
                rows.append(QuotaWindow(label: "Daily Free", remaining: pct, reset: nil, duration: 86_400))
            }
        } else if lowerProvider == "deepseek" {
            if let info = deepSeekBalance(json) {
                let total = quotaNumber(info["total_balance"]) ?? 0
                let available = (json["is_available"] as? Bool) ?? (total > 0)
                rows.append(QuotaWindow(label: "Balance", remaining: (available && total > 0) ? 100 : 0, reset: nil, duration: nil))
            }
        }
        windows = rows
        let subscription = json["subscription"] as? [String: Any]
        let claudeProfile = json["claude_profile"] as? [String: Any]
        let dataObj = json["data"] as? [String: Any]
        let inferredPlan: String? = {
            if lowerProvider == "opencode" || lowerProvider == "opencode-go" {
                if (json["usage"] as? [String: Any])?["rolling"] != nil { return "Go" }
            }
            if lowerProvider == "openrouter" {
                if let isFree = dataObj?["is_free_tier"] as? Bool { return isFree ? "Free" : "Paid" }
            }
            if lowerProvider == "deepseek" {
                if let avail = json["is_available"] as? Bool { return avail ? "Active" : "Empty" }
            }
            return nil
        }()
        // Split up: a single long `??` chain over `Any?` times out the type checker on older Swift.
        let planCandidates: [Any?] = [
            json["plan_type"], json["planType"], json["copilot_plan"],
            dataObj?["level"], dataObj?["plan"], dataObj?["tier"],
            subscription?["plan"], subscription?["tierName"], subscription?["tier_name"],
        ]
        let firstPlanValue: Any? = planCandidates.lazy.compactMap { $0 }.first
        let rawPlan: String? = parseClaudeProfilePlan(claudeProfile) ?? (firstPlanValue as? String) ?? inferredPlan
        plan = formatPlanName(rawPlan)
        let credits = json["credits"] as? [String: Any]
        if let claudeCredits {
            balance = claudeCredits
        } else if let spendLimit, (spendLimit["unit"] as? String ?? "credit") == "credit",
           let used = quotaNumber(spendLimit["used"]), let cap = quotaNumber(spendLimit["limit"]) {
            balance = "\(used.rounded().formatted()) / \(cap.rounded().formatted()) credits"
        } else if credits?["unlimited"] as? Bool == true {
            balance = "Unlimited"
        } else if let bal = quotaNumber(credits?["balance"]), bal > 0 {
            // Codex pays with credits once a window is exhausted; say so instead of
            // showing a bare 0% bar next to a balance.
            let exhausted = (lowerProvider == "codex" || lowerProvider == "openai")
                && windows.contains { ($0.remaining ?? 100) <= 0 }
            balance = exhausted ? "Using credits · \(bal.formatted())" : "\(bal.formatted()) credits"
        } else if lowerProvider == "openrouter", let dataObj {
            if let rem = quotaNumber(dataObj["limit_remaining"]) {
                balance = String(format: "$%.2f left", rem)
            } else if let freeObj = dataObj["free_model_daily_requests"] as? [String: Any],
                      let rem = quotaInt(freeObj["remaining"]),
                      let lim = quotaInt(freeObj["limit"]), lim > 0 {
                balance = "\(rem)/\(lim) free req"
            } else if let used = quotaNumber(dataObj["usage"]), used > 0 {
                balance = String(format: "$%.2f used", used)
            } else {
                balance = nil
            }
        } else if lowerProvider == "deepseek", let info = deepSeekBalance(json), let total = quotaNumber(info["total_balance"]) {
            let cur = (info["currency"] as? String ?? "USD").uppercased()
            let sym = cur == "CNY" ? "¥" : "$"
            balance = String(format: "%@%.2f %@", sym, total, cur)
        } else if let remACU = quotaNumber(dataObj?["remaining_acus"] ?? dataObj?["remainingAcus"] ?? json["remaining_acus"]), remACU > 0 {
            balance = "\(remACU.formatted()) ACUs"
        } else if let billedACU = quotaNumber(dataObj?["billed_acus"] ?? dataObj?["billedAcus"] ?? json["billed_acus"]), billedACU > 0 {
            balance = "\(billedACU.formatted()) ACUs used"
        } else if let remUSD = quotaNumber(dataObj?["balance"] ?? dataObj?["remaining_usd"] ?? json["balance"]), remUSD > 0 {
            balance = String(format: "$%.2f", remUSD)
        } else {
            balance = nil
        }

        let claudeOrgID = ((claudeProfile?["organization"] as? [String: Any])?["uuid"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Missing metadata (e.g. embedded quota headers) differs from a provider
        // explicitly reporting no usable credits.
        if (lowerProvider == "claude" || lowerProvider == "anthropic"),
           let block = json["cedar_ember"] as? [String: Any] {
            resetOptions = parseClaudeResetOptions(block, organizationID: claudeOrgID, now: now)
            resetCredits = countSum(resetOptions.map(\.remainingCount))
        } else if (lowerProvider == "codex" || lowerProvider == "openai"),
                  let block = (json["rate_limit_reset_credits"] ?? json["rateLimitResetCredits"]) as? [String: Any] {
            let option = parseCodexResetOption(block, now: now)
            resetOptions = option.map { [$0] } ?? []
            resetCredits = option?.remainingCount ?? 0
        } else {
            resetOptions = []
            resetCredits = nil
        }
        creditExpiry = resetOptions.compactMap(\.expiresAt).min()
    }

    /// This answer has no limits, so `mergingMetadata` leaves the old ones on the card.
    func leavesOldLimits(of previous: AccountQuota?) -> Bool {
        windows.isEmpty && previous?.windows.isEmpty == false
    }

    /// `partial` marks a quota read from traffic headers. Those carry a few windows and no balance,
    /// so the rest stays as last reported. A full response replaces both.
    func mergingMetadata(from previous: AccountQuota?, partial: Bool = false) -> AccountQuota {
        guard let previous else { return self }
        // Count, expiry and actions refer to a single grant snapshot. Mixing them
        // can resurrect a button even when the newest response says zero.
        let credits = resetCredits == nil && resetOptions.isEmpty && creditExpiry == nil ? previous : self
        var rows = windows.isEmpty ? previous.windows : windows
        if partial {
            rows = previous.windows.map { old in windows.first { $0.label == old.label } ?? old }
                + windows.filter { new in !previous.windows.contains { $0.label == new.label } }
        }
        var merged = AccountQuota(
            windows: rows,
            plan: plan ?? previous.plan,
            balance: partial ? previous.balance : balance,
            resetCredits: credits.resetCredits,
            creditExpiry: credits.creditExpiry,
            resetOptions: credits.resetOptions
        )
        merged.readAt = partial || windows.isEmpty ? previous.readAt : readAt
        return merged
    }

    func currentCredits(at now: Date) -> AccountQuota {
        let valid = resetOptions.filter { $0.remainingCount > 0 && ($0.expiresAt ?? .distantFuture) > now }
        let exhausted = (resetCredits ?? 1) <= 0
        guard exhausted || valid.count != resetOptions.count || (creditExpiry ?? .distantFuture) <= now else { return self }
        let options = exhausted ? [] : valid
        // A group only carries its nearest expiry. Avoid guessing how many remain
        // after that date until the provider supplies a new count.
        let count = exhausted ? 0 : (options.isEmpty ? nil : countSum(options.map(\.remainingCount)))
        var current = AccountQuota(windows: windows, plan: plan, balance: balance, resetCredits: count,
                                   creditExpiry: options.compactMap(\.expiresAt).min(), resetOptions: options)
        current.readAt = readAt
        return current
    }
}

/// Extracts live Anthropic unified rate-limit windows (`5h`, `Weekly`, `Fable / Mythos`)
/// embedded by EasyCLIProxyAPI in each `/credentials` file's `quota` and `model_quotas` fields.
/// These signals are captured directly from proxied inference responses (zero extra upstream calls).
/// Signals observed before `since` are ignored.
func parseEasyCPAEmbeddedQuota(from file: [String: Any], plan: String?, since: Date = .distantPast, now: Date = Date()) -> AccountQuota? {
    var entries: [(observedAt: Date, signals: [String: String])] = []

    func appendEntry(_ raw: Any?) {
        guard let dict = raw as? [String: Any],
              let rawSignals = dict["signals"] as? [String: Any], !rawSignals.isEmpty else { return }
        var lowered: [String: String] = [:]
        for (k, v) in rawSignals {
            if let s = v as? String {
                lowered[k.lowercased()] = s
            } else if let n = quotaNumber(v) {
                lowered[k.lowercased()] = String(n)
            }
        }
        guard !lowered.isEmpty else { return }
        let obs = quotaDate(dict["observed_at"] ?? dict["observedAt"]) ?? Date.distantPast
        guard obs >= since else { return }
        entries.append((obs, lowered))
    }

    appendEntry(file["quota"])
    if let modelQuotas = (file["model_quotas"] ?? file["modelQuotas"]) as? [String: Any] {
        for (_, val) in modelQuotas {
            appendEntry(val)
        }
    }
    guard !entries.isEmpty else { return nil }

    struct BestWindow {
        let observedAt: Date
        let window: QuotaWindow
    }
    let specs: [(prefix: String, label: String, duration: TimeInterval)] = [
        ("5h", "5h", 18_000),
        ("7d", "Weekly", 604_800),
        ("7d_oi", "Fable / Mythos", 604_800),
    ]
    var bestByLabel: [String: BestWindow] = [:]

    for entry in entries {
        for spec in specs {
            let base = "anthropic-ratelimit-unified-\(spec.prefix)-"
            let rawUtil = entry.signals[base + "utilization"]
            let rawReset = entry.signals[base + "reset"]
            let rawStatus = entry.signals[base + "status"]?.lowercased()
            guard rawUtil != nil || rawStatus != nil else { continue }

            let resetDate = rawReset.flatMap { quotaDate($0) }
            let remaining: Double
            if let resetDate, resetDate <= now {
                // Window reset has already passed since this traffic header was observed.
                remaining = 100
            } else if let util = rawUtil.flatMap(quotaNumber) {
                // A fraction that passes 1.0 once the limit is exceeded.
                remaining = min(100, max(0, 100 - util * 100))
            } else if rawStatus == "rejected" {
                remaining = 0
            } else {
                continue
            }
            let effectiveReset = (resetDate != nil && resetDate! <= now) ? nil : resetDate
            let candidate = QuotaWindow(label: spec.label, remaining: remaining, reset: effectiveReset, duration: spec.duration)
            if let existing = bestByLabel[spec.label] {
                // Prefer the most recent observation; if timestamps tie, keep the tighter remaining value.
                if entry.observedAt > existing.observedAt
                    || (entry.observedAt == existing.observedAt && (candidate.remaining ?? 100) < (existing.window.remaining ?? 100)) {
                    bestByLabel[spec.label] = BestWindow(observedAt: entry.observedAt, window: candidate)
                }
            } else {
                bestByLabel[spec.label] = BestWindow(observedAt: entry.observedAt, window: candidate)
            }
        }
    }

    let orderedWindows = specs.compactMap { bestByLabel[$0.label]?.window }
    guard !orderedWindows.isEmpty else { return nil }
    return AccountQuota(windows: orderedWindows, plan: plan)
}

// MARK: - Parsing & Formatting Helpers

func shortSHA256Hex(_ text: String, length: Int = 8) -> String {
    let digest = SHA256.hash(data: Data(text.utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return String(hex.prefix(max(1, length)))
}

func shortDuration(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int((seconds / 60).rounded()))
    if minutes >= 1_440 { return "\(minutes / 1_440)d \((minutes % 1_440) / 60)h" }
    if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
    return "\(minutes)m"
}

/// DeepSeek lists one balance per currency. The first one with money counts.
private func deepSeekBalance(_ json: [String: Any]) -> [String: Any]? {
    let infos = json["balance_infos"] as? [[String: Any]]
    return infos?.first { (quotaNumber($0["total_balance"]) ?? 0) > 0 } ?? infos?.first
}

func quotaNumber(_ value: Any?) -> Double? {
    let result: Double?
    if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
        result = number.doubleValue
    } else {
        result = (value as? String).flatMap(Double.init)
    }
    return result?.isFinite == true ? result : nil
}

func quotaInt(_ value: Any?) -> Int? {
    if let number = value as? NSNumber {
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number)
    }
    if let str = value as? String { return Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return nil
}

func quotaBool(_ value: Any?) -> Bool? {
    if let flag = value as? Bool { return flag }
    if let str = value as? String {
        switch str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }
    return nil
}

func parseInternetDateTime(_ text: String) -> Date? {
    var text = text
    return text.withUTF8 { bytes -> Date? in
        let count = bytes.count
        guard count >= 20 else { return nil }
        func digits(_ start: Int, _ length: Int) -> Int? {
            var value = 0
            for i in start..<(start + length) {
                let byte = bytes[i]
                guard byte >= 48 && byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard bytes[4] == 45, bytes[7] == 45, bytes[10] == 84 || bytes[10] == 116, bytes[13] == 58, bytes[16] == 58,
              let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2), let second = digits(17, 2),
              (1...12).contains(month), hour < 24, minute < 60, second < 60 else { return nil }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let maxDay: Int
        switch month {
        case 2: maxDay = leap ? 29 : 28
        case 4, 6, 9, 11: maxDay = 30
        default: maxDay = 31
        }
        guard day >= 1 && day <= maxDay else { return nil }

        var index = 19
        var fraction = 0.0
        if bytes[index] == 46 {
            index += 1
            var scale = 0.1
            let start = index
            while index < count, bytes[index] >= 48, bytes[index] <= 57 {
                fraction += Double(bytes[index] - 48) * scale
                scale /= 10
                index += 1
            }
            guard index > start, index < count else { return nil }
        }

        var offset = 0
        switch bytes[index] {
        case 90, 122:
            index += 1
        case 43, 45:
            let sign = bytes[index] == 43 ? 1 : -1
            if index + 6 == count, bytes[index + 3] == 58, let h = digits(index + 1, 2), let m = digits(index + 4, 2) {
                offset = sign * (h * 3600 + m * 60)
            } else if index + 5 == count, let h = digits(index + 1, 2), let m = digits(index + 3, 2) {
                offset = sign * (h * 3600 + m * 60)
            } else {
                return nil
            }
            index = count
        default:
            return nil
        }
        guard index == count else { return nil }

        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        let seconds = days * 86_400 + hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }
}

private let isoDateFallbackLock = NSLock()

func quotaDate(_ value: Any?) -> Date? {
    if let raw = value as? String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Copilot sends a plain date, which means midnight UTC.
        if let date = parseInternetDateTime(trimmed) ?? parseInternetDateTime(trimmed + "T00:00:00Z") { return date }
        isoDateFallbackLock.lock()
        let parsed = ISO8601DateFormatter.fractional.date(from: trimmed)
            ?? ISO8601DateFormatter.standard.date(from: trimmed)
        isoDateFallbackLock.unlock()
        if let parsed { return parsed }
    }
    guard let number = quotaNumber(value), number > 0 else { return nil }
    let seconds = number > 100_000_000_000 ? number / 1000 : number
    guard seconds < 253_402_300_800 else { return nil } // ISO 8601 through year 9999.
    return Date(timeIntervalSince1970: seconds)
}

func formatPlanName(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    let lower = trimmed.lowercased().replacingOccurrences(of: "-", with: "_")
    if lower.contains("ultra") || lower.contains("max_20x") || lower.contains("max 20x") { return "Ultra" }
    if lower.contains("max_5x") || lower.contains("max 5x") { return "Max" }
    switch lower {
    case "max", "claude_max": return "Max"
    case "pro", "claude_pro": return "Pro"
    case "prolite": return "Prolite"
    case "promax": return "Promax"
    case "plus": return "Plus"
    case "team", "claude_team": return "Team"
    case "enterprise", "claude_enterprise": return "Enterprise"
    case "free": return "Free"
    case "business": return "Business"
    case "individual": return "Individual"
    case "default_claude_ai", "default", "unknown": return nil
    default:
        return trimmed.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

func parseClaudeProfilePlan(_ profile: [String: Any]?) -> String? {
    guard let profile else { return nil }
    let account = profile["account"] as? [String: Any]
    let org = profile["organization"] as? [String: Any]
    if let displayName = (org?["plan_display_name"] ?? org?["planDisplayName"]) as? String,
       let formatted = formatPlanName(displayName) {
        return formatted
    }
    if quotaBool(account?["has_claude_ultra"] ?? account?["hasClaudeUltra"]) == true {
        return "Ultra"
    }
    if let tier = (org?["rate_limit_tier"] ?? org?["rateLimitTier"]) as? String {
        let lower = tier.lowercased()
        if lower.contains("ultra") || lower.contains("20x") { return "Ultra" }
        if lower.contains("5x") { return "Max" }
    }
    let orgType = ((org?["organization_type"] ?? org?["organizationType"]) as? String ?? "").lowercased()
    if orgType.contains("ultra") { return "Ultra" }
    let hasMax = quotaBool(account?["has_claude_max"] ?? account?["hasClaudeMax"])
    let hasPro = quotaBool(account?["has_claude_pro"] ?? account?["hasClaudePro"])
    if hasMax == true { return "Max" }
    if hasPro == true { return "Pro" }
    let subStatus = ((org?["subscription_status"] ?? org?["subscriptionStatus"]) as? String ?? "").lowercased()
    if orgType == "claude_enterprise" && (subStatus.isEmpty || subStatus == "active") { return "Enterprise" }
    if orgType == "claude_team" && (subStatus.isEmpty || subStatus == "active") { return "Team" }
    if hasMax == false && hasPro == false { return "Free" }
    return nil
}

func parseClaudeResetOptions(_ block: [String: Any]?, organizationID: String?, now: Date = Date()) -> [QuotaResetOption] {
    guard let block, quotaBool(block["eligible"]) == true else { return [] }
    if let cooldown = quotaDate(block["cooldown_until"] ?? block["cooldownUntil"]), cooldown > now {
        return []
    }
    let atLimit = quotaBool(block["at_limit"] ?? block["atLimit"]) ?? false
    let nextGrantID = (block["next_grant_id"] ?? block["nextGrantId"]) as? String
    let rawGrants = block["grants"] as? [[String: Any]] ?? []

    struct UsableGrant {
        let id: String
        let label: String
        let resetsLeft: Int
        let clears: [String]
        let endsAt: Date?
        let shortTitle: String
        let detailText: String
        let sortRank: Int
    }

    var usable: [UsableGrant] = []
    for raw in rawGrants {
        guard let id = (raw["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { continue }
        guard let left = quotaInt(raw["resets_left"] ?? raw["resetsLeft"]), left > 0 else { continue }
        if quotaBool(raw["paused"]) == true { continue }
        guard quotaBool(raw["usable_now"] ?? raw["usableNow"]) == true else { continue }
        let requiresLimit = quotaBool(raw["use_requires_limit"] ?? raw["useRequiresLimit"]) ?? true
        if requiresLimit && !atLimit { continue }
        if let starts = quotaDate(raw["starts_at"] ?? raw["startsAt"]), starts > now { continue }
        let ends = quotaDate(raw["ends_at"] ?? raw["endsAt"])
        if let ends, ends <= now { continue }

        let clears = (raw["clears"] as? [String] ?? []).map { $0.lowercased() }
        let label = ((raw["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clearsWeekly = clears.contains("seven_day")
        let clearsFable = clears.contains("seven_day_overage_included")
        let clearsFiveHour = clears.contains("five_hour")

        let shortTitle: String
        let detailText: String
        let rank: Int
        if clearsWeekly && clearsFable {
            shortTitle = "Reset Full"
            detailText = "Clears Weekly + Fable / Mythos limits"
            rank = 0
        } else if clearsWeekly {
            shortTitle = "Reset Weekly"
            detailText = clearsFiveHour ? "Clears 5h + Weekly limits" : "Clears Weekly limit"
            rank = 1
        } else if clearsFable {
            shortTitle = "Reset Fable"
            detailText = "Clears Fable / Mythos cap"
            rank = 2
        } else if clearsFiveHour {
            shortTitle = "Reset 5h"
            detailText = "Clears 5h session limit"
            rank = 3
        } else {
            shortTitle = "Reset Quota"
            detailText = label.isEmpty ? "Resets active rate limit" : label
            rank = 4
        }
        usable.append(UsableGrant(
            id: id, label: label, resetsLeft: left, clears: clears,
            endsAt: ends, shortTitle: shortTitle, detailText: detailText, sortRank: rank
        ))
    }

    var grouped: [String: [UsableGrant]] = [:]
    var order: [String] = []
    for grant in usable.sorted(by: { lhs, rhs in
        if lhs.sortRank != rhs.sortRank { return lhs.sortRank < rhs.sortRank }
        if (lhs.id == nextGrantID) != (rhs.id == nextGrantID) { return lhs.id == nextGrantID }
        let a = lhs.endsAt ?? .distantFuture
        let b = rhs.endsAt ?? .distantFuture
        if a != b { return a < b }
        return lhs.id < rhs.id
    }) {
        if grouped[grant.shortTitle] == nil {
            order.append(grant.shortTitle)
            grouped[grant.shortTitle] = []
        }
        grouped[grant.shortTitle]?.append(grant)
    }

    return order.compactMap { title in
        guard let list = grouped[title], let chosen = list.first else { return nil }
        guard let totalLeft = countSum(list.map(\.resetsLeft)) else { return nil }
        let earliestExpiry = list.compactMap(\.endsAt).min()
        let compactLabel: String
        switch chosen.shortTitle {
        case "Reset Full": compactLabel = "\(totalLeft) full"
        case "Reset Weekly": compactLabel = "\(totalLeft) weekly"
        case "Reset Fable": compactLabel = "\(totalLeft) fable"
        case "Reset 5h": compactLabel = "\(totalLeft) 5h"
        default: compactLabel = totalLeft == 1 ? "1 reset" : "\(totalLeft) resets"
        }
        return QuotaResetOption(
            id: "claude:\(chosen.id)",
            buttonTitle: compactLabel,
            shortTitle: chosen.shortTitle,
            detailText: chosen.detailText,
            remainingCount: totalLeft,
            expiresAt: earliestExpiry,
            kind: .claudeGrant(
                grantID: chosen.id,
                organizationID: organizationID,
                clears: chosen.clears,
                label: chosen.label
            )
        )
    }
}

func parseCodexResetOption(_ payload: [String: Any]?, now: Date = Date()) -> QuotaResetOption? {
    guard let payload else { return nil }
    let items = (payload["credits"] ?? payload["items"]) as? [[String: Any]] ?? []
    var availableItems: [(id: String?, expiry: Date?)] = []
    for item in items {
        let status = ((item["status"] as? String) ?? "available").lowercased()
        guard status == "available" else { continue }
        let expiry = quotaDate(item["expires_at"] ?? item["expiresAt"])
        if let expiry, expiry <= now { continue }
        let creditID = ((item["credit_id"] ?? item["creditId"] ?? item["id"]) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        availableItems.append((creditID?.isEmpty == true ? nil : creditID, expiry))
    }
    availableItems.sort { ($0.expiry ?? .distantFuture) < ($1.expiry ?? .distantFuture) }
    let count = quotaInt(payload["applicable_available_count"] ?? payload["applicableAvailableCount"]
        ?? payload["available_count"] ?? payload["availableCount"]) ?? availableItems.count
    guard count > 0 else { return nil }
    let earliest = availableItems.first
    return QuotaResetOption(
        id: "codex",
        buttonTitle: count == 1 ? "1 reset" : "\(count) resets",
        shortTitle: "Reset Quota",
        detailText: "Consumes 1 ChatGPT / Codex rate-limit reset credit",
        remainingCount: count,
        expiresAt: earliest?.expiry,
        kind: .codexCredit(creditID: earliest?.id)
    )
}

/// The provider answered, and this request used no credit.
struct ResetCreditNotUsed: LocalizedError {
    let errorDescription: String?
    /// An earlier request used the credit, for example the one before a retry.
    var alreadyUsed = false
}

/// What a Codex reset request did. Codex answers HTTP 200 also when it used no credit.
func codexResetMessage(_ json: [String: Any]?) throws -> String {
    let code = (json?["code"] as? String)?.lowercased()
    switch code {
    case "reset":
        let count = quotaInt(json?["windows_reset"] ?? json?["windowsReset"])
        return count.map { $0 == 1 ? "Reset 1 quota window." : "Reset \($0) quota windows." } ?? "Reset credit redeemed."
    case "already_redeemed": throw ResetCreditNotUsed(errorDescription: "This reset credit was already redeemed.", alreadyUsed: true)
    case "nothing_to_reset": throw ResetCreditNotUsed(errorDescription: "There is nothing to reset now. This request used no credit.")
    case "no_credit": throw ResetCreditNotUsed(errorDescription: "This account has no reset credit left.")
    default: throw SourceError.invalidResponse("Reset returned: \(code ?? "unknown")")
    }
}

/// A used credit cannot be returned, so `poolbar reset` needs a limit that is at least this much used.
let resetCreditMinimumUsed = 99.0

/// The limit that decides whether `poolbar reset` may use a credit: the longest one that the credit clears.
/// A shorter limit comes back soon by itself.
func resetCreditLimit(for option: QuotaResetOption, in windows: [QuotaWindow]) -> QuotaWindow? {
    let label: String?
    switch option.kind {
    case .claudeGrant(_, _, let clears, _):
        label = [("seven_day", "Weekly"), ("seven_day_overage_included", "Fable / Mythos"), ("five_hour", "5h")].first { clears.contains($0.0) }?.1
    case .codexCredit, .codexLBCredit: label = "Weekly"
    }
    return windows.first { $0.label == label }
}

/// The monthly amount that only some plans have. With `?format=credits` it answers with the current credit period instead.
let grokBillingURL = "https://cli-chat-proxy.grok.com/v1/billing"

/// Codex limits are named by their length. The Codex CLI accepts lengths that are 5 % off; 7 % also covers a 28-day month.
func codexWindowLabel(_ seconds: Double?, fallback: String) -> String {
    let lengths: [(Double, String)] = [(18_000, "5h"), (86_400, "Daily"), (604_800, "Weekly"), (2_592_000, "Monthly")]
    return lengths.first { abs((seconds ?? 0) - $0.0) <= $0.0 * 0.07 }?.1 ?? fallback
}

func menuBarWindowTag(for label: String) -> String {
    switch label {
    case "5h": return "5h"
    case "Weekly": return "W"
    case "Fable / Mythos", "Fable": return "F"
    default: return label
    }
}

func selectMenuBarWindows(
    from windows: [QuotaWindow],
    showFiveHours: Bool,
    showWeekly: Bool,
    showFable: Bool
) -> [(tag: String, remaining: Double)] {
    let preferredLabels = [
        (showFiveHours, "5h"),
        (showWeekly, "Weekly"),
        (showFable, "Fable / Mythos"),
    ].filter(\.0).map(\.1)

    var selected: [(tag: String, remaining: Double)] = []
    for label in preferredLabels {
        guard selected.count < 2 else { break }
        if let remaining = windows.first(where: { $0.label == label })?.remaining {
            selected.append((menuBarWindowTag(for: label), remaining))
        }
    }
    if selected.isEmpty {
        selected = Array(windows.compactMap { w in
            w.remaining.map { (menuBarWindowTag(for: w.label), $0) }
        }.prefix(2))
    }
    return selected
}

/// The low-quota alert to show now, for the limit that has the least left. `shown` has the reset time of the limit for each alert.
/// The app keeps it on disk, so a restart does not repeat an alert. A reset time that moves by a second does not either.
func lowQuotaAlertToDeliver(accountID: String, windows: [QuotaWindow], shown: inout [String: Double], now: Date = Date()) -> (key: String, remaining: Double, window: QuotaWindow)? {
    let activeWindows = windows.filter { w in
        if let reset = w.reset, reset <= now { return false }
        // Extra usage is a spend cap on top of the plan; a spent cap would otherwise mask 5h/Weekly alerts until it resets.
        return w.remaining != nil && w.label != "Extra usage"
    }
    guard let (window, remaining) = activeWindows
        .compactMap({ w in w.remaining.map { (w, $0) } })
        .min(by: { $0.1 < $1.1 }) else { return nil }
    let critical = "low10|\(accountID)|\(window.label)", low = "low30|\(accountID)|\(window.label)"
    if remaining >= 40 {
        shown[critical] = nil
        shown[low] = nil
    }
    guard remaining < 30 else { return nil }
    // Balances have no reset time. They can alert again on the next UTC day.
    let reset = window.reset?.timeIntervalSince1970 ?? ((now.timeIntervalSince1970 / 86_400).rounded(.down) + 1) * 86_400
    let key = remaining < 10 ? critical : low
    guard abs((shown[key] ?? 0) - reset) > 1_800 else { return nil }
    shown[key] = reset
    shown[low] = reset
    return (key, remaining, window)
}

func groupAccountsByProvider(_ accounts: [PoolAccount]) -> [(provider: ProviderKind, accounts: [PoolAccount])] {
    var order: [ProviderKind] = []
    var grouped: [ProviderKind: [PoolAccount]] = [:]
    for account in accounts {
        let kind = account.providerKind
        if grouped[kind] == nil {
            order.append(kind)
            grouped[kind] = []
        }
        grouped[kind]?.append(account)
    }
    return order.compactMap { kind in
        grouped[kind].map { (kind, $0) }
    }
}

func isCountedForQuota(_ account: PoolAccount) -> Bool {
    !account.disabled && !account.requiresLogin
}

func canonicalAccountIdentity(_ account: PoolAccount) -> String {
    let normalizedName = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return "\(account.providerKind.rawIdentifier)|\(normalizedName)"
}

/// When deduplication is enabled, hides `.direct` entries that match an existing load-balancer
/// account for the same `(provider, email)` or `(provider, accountID)` so users who connect
/// both Direct OAuth and a proxy/LB do not see duplicate bars.
func isAutoGeneratedAccountNote(_ note: String?) -> Bool {
    guard let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return false }
    return trimmed.hasPrefix("Imported from ")
        || trimmed.hasPrefix("Synced from ")
        || trimmed == "Direct API / Token"
}

func menuBarDisplayLabel(for account: PoolAccount) -> String {
    if let note = account.note?.trimmingCharacters(in: .whitespacesAndNewlines),
       !note.isEmpty,
       !isAutoGeneratedAccountNote(note) {
        return note
    }
    let name = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    if let range = name.range(of: "opencode-go · ", options: .caseInsensitive) {
        return "go·" + name[range.upperBound...]
    }
    if let range = name.range(of: "opencode · ", options: .caseInsensitive) {
        return "oc·" + name[range.upperBound...]
    }
    return accountEmailPrefix(name) ?? name
}

func deduplicatePoolAccounts(
    _ accounts: [PoolAccount], quotas: [String: AccountQuota] = [:],
    sourceHealth: [String: SourceHealth] = [:], enabled: Bool
) -> [PoolAccount] {
    guard enabled else { return accounts }
    var serverIdentities: Set<String> = []
    var serverAccountNames: [String: [String]] = [:]
    for account in accounts where account.sourceKind != .direct && !account.sourceKind.isReadOnlyGateway && account.isActive(sourceHealth: sourceHealth) {
        serverIdentities.insert(canonicalAccountIdentity(account))
        let sub = account.detailSubtitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if sub.contains("@") {
            serverIdentities.insert("\(account.providerKind.rawIdentifier)|\(sub)")
        }
        if let aid = account.accountID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !aid.isEmpty {
            serverAccountNames["\(account.providerKind.rawIdentifier)|\(aid)", default: []].append(account.displayName)
        }
    }
    var seenOpenCodeBillingResets: Set<Int> = []
    return accounts.filter { account in
        guard account.sourceKind == .direct else { return true }
        if serverIdentities.contains(canonicalAccountIdentity(account)) { return false }
        if let aid = account.accountID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !aid.isEmpty,
           let names = serverAccountNames["\(account.providerKind.rawIdentifier)|\(aid)"],
           !names.allSatisfy({ areDifferentWorkspaceMembers(account.providerKind, plan: account.plan, $0, account.displayName) }) {
            return false
        }
        // Multiple active OpenCode Go API keys belonging to the same account share the exact same Monthly billing reset timestamp.
        if account.providerKind == .opencode, account.isActive(sourceHealth: sourceHealth),
           let monthlyReset = quotas[account.id]?.windows.first(where: { $0.label.lowercased() == "monthly" })?.reset {
            let sec = Int(monthlyReset.timeIntervalSince1970.rounded())
            if !seenOpenCodeBillingResets.insert(sec).inserted {
                return false
            }
        }
        return true
    }
}

func formatStatusSummaryReport(
    accounts: [PoolAccount],
    quotas: [String: AccountQuota],
    sourceHealth: [String: SourceHealth] = [:],
    incidentLines: [String] = [],
    now: Date = Date()
) -> String {
    let active = accounts.filter { $0.isActive(sourceHealth: sourceHealth) }.count
    var lines: [String] = ["PoolBar Status (\(active)/\(accounts.count) active)"]
    for inc in incidentLines {
        lines.append("⚠ \(inc)")
    }
    for acct in accounts {
        let q = quotas[acct.id]
        let plan = (q?.plan ?? acct.plan).map { " \($0)" } ?? ""
        let header = "[\(acct.providerKind.displayName)\(plan)] \(acct.displayName) (\(acct.sourceName))"
        let winSummary = (q?.windows ?? []).compactMap { w -> String? in
            guard let r = w.remaining else { return nil }
            let reset = w.reset.flatMap { $0 > now ? " (\(shortDuration($0.timeIntervalSince(now))))" : nil } ?? ""
            return "\(menuBarWindowTag(for: w.label)) \(Int(r.rounded()))%\(reset)"
        }.joined(separator: " · ")
        let statusTag = acct.disabled ? " [Paused]" : acct.inCooldown ? " [Cooling]" : acct.requiresLogin ? " [Re-auth]" : ""
        let resets = (q?.resetOptions ?? []).map(\.buttonTitle).joined(separator: ", ")
        let resetPart = resets.isEmpty ? "" : " · resets: \(resets)"
        lines.append("- \(header): \(winSummary.isEmpty ? "—" : winSummary)\(statusTag)\(resetPart)")
    }
    return lines.joined(separator: "\n")
}

func formatQuotaPercent(_ value: Double) -> String {
    guard value.isFinite else { return "0%" }
    return "\(Int(min(max(value.rounded(), 0), 100)))%"
}

func accountEmailPrefix(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    if let at = value.firstIndex(of: "@") {
        let prefix = String(value[..<at])
        return prefix.isEmpty ? value : prefix
    }
    if value.hasSuffix(".json") {
        return String(value.dropLast(5))
    }
    return value
}

func accountMeterLabel(_ value: String?, maxWidth: CGFloat, width: (String) -> CGFloat) -> String? {
    guard let value, !value.isEmpty else { return nil }
    guard width(value) > maxWidth else { return value }
    let marker = ".."
    var kept = ""
    for character in value {
        let candidate = kept + String(character)
        guard width(candidate + marker) <= maxWidth else { break }
        kept = candidate
    }
    while kept.hasSuffix(".") { kept.removeLast() }
    return kept + marker
}

func nextRoutingPriority(after priority: Int?) -> Int {
    let current = priority ?? 0
    if current == 0 { return 1 }
    if current > 0 { return -1 }
    return 0
}

func nextCodexLBRoutingPolicy(after policy: String?) -> String {
    switch (policy ?? "normal").lowercased() {
    case "normal": return "burn_first"
    case "burn_first", "burn-first": return "preserve"
    default: return "normal"
    }
}

func routingPriorityPresentation(_ priority: Int?) -> RoutingPriorityPresentation {
    let value = priority ?? 0
    if value > 0 {
        return RoutingPriorityPresentation(label: value == 1 ? "Priority +1" : "Priority +\(value)", tone: .burnFirst, symbolName: "flame.fill")
    }
    if value < 0 {
        return RoutingPriorityPresentation(label: "Priority \(value)", tone: .preserve, symbolName: "shield")
    }
    return RoutingPriorityPresentation(label: "Normal", tone: .neutral, symbolName: nil)
}

let codexLBRoutingPolicies: [(policy: String, title: String)] = [("normal", "Normal"), ("burn_first", "Burn first"), ("preserve", "Preserve")]

// MARK: - Account Card Layout

/// Height of the leading cards that fit in `budget`, capped at `maxCards`. The first card always
/// counts, and the list never ends on a half-visible card.
func visibleCardListHeight(_ heights: [CGFloat], gap: CGFloat, maxCards: Int, budget: CGFloat) -> CGFloat {
    var total: CGFloat = 0
    for (index, height) in heights.prefix(maxCards).enumerated() {
        let next = total + (index > 0 ? gap : 0) + height
        if index > 0, next > budget { break }
        total = next
    }
    return total
}

/// The rows under a card's two columns: the tightest of the other windows, because order and alerts use it,
/// then the spend cap on its own row, as in the Claude app.
func cardRowWindows(_ windows: [QuotaWindow]) -> [QuotaWindow] {
    let rest = windows.dropFirst(2)
    let tightest = rest.filter { $0.label != "Extra usage" }.min { ($0.remaining ?? 101) < ($1.remaining ?? 101) }
    return [tightest, rest.first { $0.label == "Extra usage" }].compactMap { $0 }
}

/// Windows that still show room but cannot be used before they reset. A spent daily, weekly, or
/// monthly cap blocks the account until it frees up, so a window that resets by then only looks
/// usable. Spent caps stay prominent, and so does Extra usage, which keeps working past plan limits.
func blockedQuotaWindows(_ windows: [QuotaWindow], now: Date = Date()) -> (labels: Set<String>, cap: QuotaWindow)? {
    let spent = windows.filter { w in
        ["Daily", "Weekly", "Monthly"].contains(w.label) && (w.remaining.map { $0 < 0.5 } ?? false) && (w.reset.map { $0 > now } ?? true)
    }
    guard let cap = spent.max(by: { ($0.reset ?? .distantFuture) < ($1.reset ?? .distantFuture) }) else { return nil }
    let freedAt = cap.reset?.addingTimeInterval(60) ?? .distantFuture
    let labels = Set(windows.filter { w in
        w.label != "Extra usage" && !spent.contains(w) && (w.reset.map { $0 <= freedAt } ?? true)
    }.map(\.label)).subtracting(spent.map(\.label))
    return labels.isEmpty ? nil : (labels, cap)
}

/// Detail beside the window name in a compact quota column: the reset countdown, plus a run-out
/// time when the current pace empties the window first. The run-out time is an estimate, so its
/// largest unit is enough ("Runs out in 3d 23h" becomes "Out 3d") and both fit in a narrow column.
func compactQuotaDetail(reset: Date?, note: String?, paceText: String?, now: Date = Date()) -> (text: String, runsOut: String?)? {
    let runsOut = paceText.flatMap { pace -> String? in
        guard pace.hasPrefix("Runs out in "), let unit = pace.dropFirst("Runs out in ".count).split(separator: " ").first else { return nil }
        return "Out \(unit)"
    }
    let text = reset.map { $0 > now ? shortDuration($0.timeIntervalSince(now)) : "Reset due" } ?? note ?? ""
    return text.isEmpty && runsOut == nil ? nil : (text, runsOut)
}

func normalizeServerURL(_ raw: String) -> String? {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if !trimmed.contains("://") { trimmed = "http://" + trimmed }
    guard let url = URL(string: trimmed),
          let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
          url.host != nil, (1...65_535).contains(url.port ?? 80),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    // Server passwords and API keys belong in the credential backend, not in a persisted URL.
    components.user = nil
    components.password = nil
    guard var text = components.string else { return nil }
    while text.hasSuffix("/") { text.removeLast() }
    return text
}

func isLocalNetworkHost(_ host: String) -> Bool {
    let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if lower.hasSuffix(".local") || lower.hasSuffix(".local.") { return true }
    if lower.contains(":") {
        return lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd")
    }
    let octets = lower.split(separator: ".").compactMap { UInt8($0) }
    guard octets.count == 4 else { return false }
    switch (octets[0], octets[1]) {
    case (10, _), (192, 168), (169, 254): return true
    case (172, 16...31): return true
    default: return false
    }
}

func isLocalNetworkAccessDenied(_ error: Error, host: String?) -> Bool {
    let nsError = error as NSError
    guard nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorNotConnectedToInternet else { return false }
    var details: [[String: Any]] = [nsError.userInfo]
    if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError { details.append(underlying.userInfo) }
    let prohibited = details.contains { info in
        info["_NSURLErrorNWPathKey"].map { String(describing: $0).localizedCaseInsensitiveContains("local network prohibited") } ?? false
    }
    return prohibited || (host.map(isLocalNetworkHost) ?? false)
}

/// macOS lists an app under Privacy > Local Network only after it triggers the permission prompt;
/// a plain TCP connect to a LAN IP can fail as "prohibited" without ever registering the app.
/// A short Bonjour browse reliably raises the prompt and adds PoolBar to the list.
private var localNetworkProbe: NWBrowser?
func triggerLocalNetworkPermissionPrompt(servers: [String] = []) {
    // A short raw TCP connect to each LAN server is what makes macOS raise the Local Network prompt
    // for a new code signature (the Bonjour browse alone did not).
    for raw in servers {
        guard let url = URL(string: raw), let host = url.host, isLocalNetworkHost(host),
              let port = UInt16(exactly: url.port ?? 80).flatMap(NWEndpoint.Port.init(rawValue:)) else { continue }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        conn.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { conn.cancel() }
    }
    guard localNetworkProbe == nil else { return }
    let browser = NWBrowser(for: .bonjour(type: "_poolbar-probe._tcp", domain: nil), using: NWParameters())
    browser.stateUpdateHandler = { _ in }
    browser.browseResultsChangedHandler = { _, _ in }
    browser.start(queue: .main)
    localNetworkProbe = browser
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
        localNetworkProbe?.cancel()
        localNetworkProbe = nil
    }
}

let localNetworkPrivacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!

func joinServerURL(_ base: URL, _ path: String) -> URL? {
    var root = base.absoluteString
    while root.hasSuffix("/") { root.removeLast() }
    return URL(string: root + (path.hasPrefix("/") ? path : "/" + path))
}

// MARK: - PKCE & JWT Helpers

func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// Strict RFC 3986 query value encoding (encodes `:`, `/`, `+`, `=`, `&`, spaces, etc.)
/// matching Go's `url.Values.Encode()` / JS `encodeURIComponent`, avoiding Swift
/// `URLComponents.queryItems` leaving `:` and `/` unencoded in `redirect_uri` / `scope`.
func percentEncodeQueryComponent(_ value: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

func buildPercentEncodedQuery(_ params: [(String, String)]) -> String {
    params.map { "\(percentEncodeQueryComponent($0.0))=\(percentEncodeQueryComponent($0.1))" }
        .joined(separator: "&")
}

func generateOAuthState() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    return base64URLEncode(Data(bytes))
}

func generatePKCEPair() -> (verifier: String, challenge: String) {
    var bytes = [UInt8](repeating: 0, count: 96)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    let verifier = base64URLEncode(Data(bytes))
    let challenge = pkceChallenge(for: verifier)
    return (verifier, challenge)
}

func pkceChallenge(for verifier: String) -> String {
    let hash = SHA256.hash(data: Data(verifier.utf8))
    return base64URLEncode(Data(hash))
}

func decodeJWTPayload(_ jwt: String) -> [String: Any]? {
    let parts = jwt.split(separator: ".")
    guard parts.count >= 2 else { return nil }
    var base64 = String(parts[1])
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let rem = base64.count % 4
    if rem > 0 { base64 += String(repeating: "=", count: 4 - rem) }
    guard let data = Data(base64Encoded: base64) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func jwtExpiry(_ jwt: String) -> Date? {
    guard let exp = quotaNumber(decodeJWTPayload(jwt)?["exp"]), exp > 0 else { return nil }
    return Date(timeIntervalSince1970: exp)
}

// MARK: - App Versions & Self-Update Verification

func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
    func split(_ value: String) -> (core: [Int], pre: [String]) {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        text = String(text.split(separator: "+", maxSplits: 1).first ?? "")
        let parts = text.split(separator: "-", maxSplits: 1).map(String.init)
        let core = (parts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let pre = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
        return (core, pre)
    }
    let a = split(lhs), b = split(rhs)
    for index in 0..<max(a.core.count, b.core.count, 3) {
        let x = index < a.core.count ? a.core[index] : 0
        let y = index < b.core.count ? b.core[index] : 0
        if x != y { return x < y ? .orderedAscending : .orderedDescending }
    }
    switch (a.pre.isEmpty, b.pre.isEmpty) {
    case (true, true): return .orderedSame
    case (true, false): return .orderedDescending
    case (false, true): return .orderedAscending
    case (false, false):
        for index in 0..<max(a.pre.count, b.pre.count) {
            guard index < a.pre.count else { return .orderedAscending }
            guard index < b.pre.count else { return .orderedDescending }
            let x = a.pre[index], y = b.pre[index]
            if x == y { continue }
            if let xi = Int(x), let yi = Int(y) { return xi < yi ? .orderedAscending : .orderedDescending }
            return x < y ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }
}

/// Atomically writes user-only data without briefly exposing it with default umask permissions.
@discardableResult
func writeUserOnlyAtomically(_ data: Data, to url: URL) -> Bool {
    let dir = url.deletingLastPathComponent()
    let fm = FileManager.default
    do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
        return false
    }
    _ = dir.path.withCString { chmod($0, 0o700) }
    let tempURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    let fd = tempURL.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, 0o600) }
    guard fd >= 0 else { return false }
    var wroteAll = false
    data.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { wroteAll = true; return }
        var remaining = rawBuf.count
        var offset = 0
        while remaining > 0 {
            let n = Darwin.write(fd, base.advanced(by: offset), remaining)
            if n < 0 {
                if errno == EINTR { continue }
                return
            }
            offset += n
            remaining -= n
        }
        wroteAll = true
    }
    let synced = wroteAll && (Darwin.fsync(fd) == 0)
    _ = Darwin.close(fd)
    guard synced else {
        try? fm.removeItem(at: tempURL)
        return false
    }
    let renamed = tempURL.path.withCString { src in
        url.path.withCString { dst in
            Darwin.rename(src, dst) == 0
        }
    }
    guard renamed else {
        try? fm.removeItem(at: tempURL)
        return false
    }
    _ = url.path.withCString { chmod($0, 0o600) }
    return true
}

func isNewerVersion(_ candidate: String, than current: String) -> Bool {
    compareVersions(candidate, current) == .orderedDescending
}

func isAppUpdateAsset(_ name: String) -> Bool {
    name.hasPrefix("PoolBar-") && name.hasSuffix(".dmg")
}

func sha256FromDigest(_ digest: String?) -> String? {
    guard let digest, digest.lowercased().hasPrefix("sha256:") else { return nil }
    let hex = String(digest.dropFirst(7)).lowercased()
    return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? hex : nil
}

enum UpdateInstallMode {
    case inApp, releasePage, localBuild

    init(current: CodeSignatureSummary?, bundlePath: String, parentWritable: Bool) {
        guard let current, parentWritable, bundlePath.hasSuffix(".app"),
              !bundlePath.hasPrefix("/Volumes/"), !bundlePath.contains("/AppTranslocation/") else {
            self = .releasePage
            return
        }
        self = current.isLocallySigned ? .localBuild : .inApp
    }
}

func sha256Checksum(forAsset assetName: String, inChecksums text: String) -> String? {
    for line in text.split(whereSeparator: \.isNewline) {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 2 else { continue }
        let name = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
        guard name == assetName || (name as NSString).lastPathComponent == assetName else { continue }
        let candidate = String(parts[0]).lowercased()
        if candidate.count == 64 && candidate.allSatisfy(\.isHexDigit) {
            return candidate
        }
    }
    return nil
}

// MARK: - Update Signature Trust

struct CodeSignatureSummary: Equatable {
    let identifier: String?
    let teamIdentifier: String?
    let certificateFingerprints: [String]
    let leafCommonName: String?
    /// Whether SecTrust successfully evaluated the leaf certificate chain to the pinned Apple Root CA.
    /// Embedded-but-unused certificates must never count as chain trust.
    let certificateChainValidated: Bool

    static let appleRootCASHA256 = "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024"
    /// The self-signed certificate build.sh prefers, so macOS keeps privacy grants between builds.
    static let localSigningName = "PoolBar Local Signing"

    var leafFingerprint: String? { certificateFingerprints.first }
    var isSigned: Bool { !certificateFingerprints.isEmpty }
    var isLocallySigned: Bool { isSigned && teamIdentifier == nil && leafCommonName == Self.localSigningName }
    var isAppleAnchored: Bool {
        certificateChainValidated && certificateFingerprints.contains(Self.appleRootCASHA256)
    }
    var isDeveloperIDSigned: Bool {
        isAppleAnchored && leafCommonName?.hasPrefix("Developer ID Application:") == true
    }
}

enum UpdateSignatureValidation: Equatable {
    case trusted
    /// Trusted like an ad-hoc release, but it must be signed with this Mac's local certificate before it replaces the app.
    case needsLocalSignature
    case unsigned
    case untrusted(String)
}

enum UpdateSigningPolicy {
    /// Pin the exact Developer ID team once the release signing certificate is provisioned.
    /// Continuity pinning still protects users after their first signed release even while this is nil.
    static let expectedDeveloperTeamID: String? = nil
    /// Optional exact leaf certificate pin for a project-controlled update signing certificate.
    static let pinnedLeafCertificateSHA256: String? = nil
}

func validateUpdateSignature(downloaded: CodeSignatureSummary, current: CodeSignatureSummary?) -> UpdateSignatureValidation {
    let signerPinned = !(UpdateSigningPolicy.pinnedLeafCertificateSHA256 ?? "").isEmpty
        || !(UpdateSigningPolicy.expectedDeveloperTeamID ?? "").isEmpty
    guard downloaded.isSigned, let downloadedLeaf = downloaded.leafFingerprint else {
        // Releases are ad-hoc signed until a Developer ID certificate is provisioned. An ad-hoc
        // install may take an ad-hoc update (SHA-256 digest, bundle id, and strict codesign checks
        // still apply), but a certificate-signed install never downgrades to an unsigned update.
        if !signerPinned, let current, !current.isSigned { return .trusted }
        if !signerPinned, let current, current.isLocallySigned { return .needsLocalSignature }
        return .unsigned
    }

    if let pinned = UpdateSigningPolicy.pinnedLeafCertificateSHA256?.lowercased(), !pinned.isEmpty {
        return downloadedLeaf == pinned
            ? .trusted
            : .untrusted("The update signer certificate does not match the pinned PoolBar update certificate.")
    }

    if let expectedTeam = UpdateSigningPolicy.expectedDeveloperTeamID, !expectedTeam.isEmpty {
        guard downloaded.teamIdentifier == expectedTeam else {
            return .untrusted("The update is signed by team \(downloaded.teamIdentifier ?? "unknown"), not \(expectedTeam).")
        }
        guard downloaded.isDeveloperIDSigned else {
            return .untrusted("The update is not an Apple-anchored Developer ID signature.")
        }
        return .trusted
    }

    if let currentLeaf = current?.leafFingerprint, currentLeaf == downloadedLeaf {
        return .trusted
    }
    if let currentTeam = current?.teamIdentifier, !currentTeam.isEmpty,
       let downloadedTeam = downloaded.teamIdentifier, downloadedTeam == currentTeam,
       downloaded.isAppleAnchored {
        // Certificate renewal or rollover within the same Apple Developer team.
        return .trusted
    }

    if current?.isSigned == true {
        return .untrusted("The update signer changed and does not match the installed app's signer or Apple Developer team.")
    }

    // Bootstrap path for users upgrading from the early ad-hoc releases. Rejecting ad-hoc and
    // self-signed updates here is deliberate: the first signed release must chain to Apple.
    // Once installed, the continuity checks above pin subsequent updates to the same signer/team.
    if downloaded.isDeveloperIDSigned { return .trusted }
    return .untrusted("The update must be signed with an Apple-anchored Developer ID certificate or the same signer as the installed app.")
}

extension ISO8601DateFormatter {
    static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let standard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
