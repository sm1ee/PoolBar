import AppKit
import Foundation
import SwiftUI

enum AccountSort: String, CaseIterable, Identifiable, Codable {
    case lowest = "Usage (worst first)"
    case highest = "Usage (best first)"
    case reset = "Reset time"
    case name = "Name"
    case source = "Source order"
    var id: Self { self }

    var shortLabel: String {
        switch self {
        case .lowest: return "Worst"
        case .highest: return "Best"
        case .reset: return "Reset"
        case .name: return "Name"
        case .source: return "Source"
        }
    }

    var next: AccountSort {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

enum UsageChartStyle: String, CaseIterable, Identifiable, Codable {
    case bar = "Bar", line = "Line", area = "Area"
    var id: Self { self }
}

enum PoolTheme: String, CaseIterable, Identifiable, Codable {
    case system = "System", light = "Light", dark = "Dark"
    var id: Self { self }
}

enum MeterStyle: String, CaseIterable, Identifiable, Codable {
    case combined = "Combined", percent = "Combined + percent", accounts = "Per account", named = "Per account + name"
    var id: Self { self }
}

enum MeterColors: String, CaseIterable, Identifiable, Codable {
    case warnings = "Warnings Only", full = "Full Color", usage = "Usage Only", mono = "Monochrome"
    var id: Self { self }
}

enum AccountMutationKind: Equatable {
    case status
    case routing
    case cooldown
    case refresh
    case note
    case reauth
    case resetCredit
}

struct PoolPreferences: Codable, Equatable {
    var themeRaw = PoolTheme.system.rawValue
    var brightness = 1.0
    var chartRaw = UsageChartStyle.area.rawValue
    var sortRaw = AccountSort.lowest.rawValue
    var periodRaw = UsagePeriod.week.rawValue
    var meterRaw = MeterStyle.named.rawValue
    var colorsRaw = MeterColors.full.rawValue
    var showUsage = true
    var showMeter = true
    var showSparkline = false
    var showFiveHours = true
    var showWeekly = true
    var showFable = true
    var attentionOnly = false
    var shortcut = false
    var alerts = true

    var theme: PoolTheme { PoolTheme(rawValue: themeRaw) ?? .system }
    var chart: UsageChartStyle { UsageChartStyle(rawValue: chartRaw) ?? .area }
    var sort: AccountSort { AccountSort(rawValue: sortRaw) ?? .lowest }
    var period: UsagePeriod { UsagePeriod(rawValue: periodRaw) ?? .week }
    var meter: MeterStyle { MeterStyle(rawValue: meterRaw) ?? .named }
    var colors: MeterColors { MeterColors(rawValue: colorsRaw) ?? .full }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        themeRaw = try c.decodeIfPresent(String.self, forKey: .themeRaw) ?? PoolTheme.system.rawValue
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 1.0
        chartRaw = try c.decodeIfPresent(String.self, forKey: .chartRaw) ?? UsageChartStyle.area.rawValue
        sortRaw = try c.decodeIfPresent(String.self, forKey: .sortRaw) ?? AccountSort.lowest.rawValue
        periodRaw = try c.decodeIfPresent(String.self, forKey: .periodRaw) ?? UsagePeriod.week.rawValue
        meterRaw = try c.decodeIfPresent(String.self, forKey: .meterRaw) ?? MeterStyle.named.rawValue
        colorsRaw = try c.decodeIfPresent(String.self, forKey: .colorsRaw) ?? MeterColors.full.rawValue
        showUsage = try c.decodeIfPresent(Bool.self, forKey: .showUsage) ?? true
        showMeter = try c.decodeIfPresent(Bool.self, forKey: .showMeter) ?? true
        showSparkline = try c.decodeIfPresent(Bool.self, forKey: .showSparkline) ?? false
        showFiveHours = try c.decodeIfPresent(Bool.self, forKey: .showFiveHours) ?? true
        showWeekly = try c.decodeIfPresent(Bool.self, forKey: .showWeekly) ?? true
        showFable = try c.decodeIfPresent(Bool.self, forKey: .showFable) ?? true
        attentionOnly = try c.decodeIfPresent(Bool.self, forKey: .attentionOnly) ?? false
        shortcut = try c.decodeIfPresent(Bool.self, forKey: .shortcut) ?? false
        alerts = try c.decodeIfPresent(Bool.self, forKey: .alerts) ?? true
    }
}

struct SourceHealth: Equatable {
    let sourceID: String
    let name: String
    let kind: PoolSourceKind
    let ok: Bool
    let summary: String
    let error: String?
}

@MainActor
final class PoolBarStore: ObservableObject {
    private static let prefsKey = "poolbar.preferences.v1"
    private static let directKey = "poolbar.directAccounts.v1"
    private static let serversKey = "poolbar.serverSources.v1"

    @Published var preferences: PoolPreferences {
        didSet { save(preferences, key: Self.prefsKey) }
    }
    @Published var directAccounts: [DirectAccountRecord] {
        didSet { save(directAccounts, key: Self.directKey) }
    }
    @Published var serverSources: [PoolServerSourceConfig] {
        didSet { save(serverSources, key: Self.serversKey) }
    }

    @Published private(set) var accounts: [PoolAccount] = []
    @Published private(set) var quotas: [String: AccountQuota] = [:]
    @Published private(set) var quotaErrors: Set<String> = []
    @Published private(set) var accountUsage: [String: AccountUsage] = [:]
    @Published private(set) var overview: UsageOverview?
    @Published private(set) var sourceHealth: [String: SourceHealth] = [:]
    @Published private(set) var fetchedAt = Date()
    @Published private(set) var refreshing = false
    @Published private(set) var mutatingAccounts: [String: AccountMutationKind] = [:]
    @Published var statusBanner: String?

    let directService = DirectProviderService()
    private var cpaClients: [String: EasyCLIProxyAPIClient] = [:]
    private var codexLBClients: [String: CodexLBClient] = [:]
    private var lastDirectQuotaFetch: Date?
    private var lastCPAQuotaFetch: Date?
    private var refreshTask: Task<Void, Never>?

    init() {
        self.preferences = Self.load(PoolPreferences.self, key: Self.prefsKey) ?? PoolPreferences()
        self.directAccounts = Self.load([DirectAccountRecord].self, key: Self.directKey) ?? []
        self.serverSources = Self.load([PoolServerSourceConfig].self, key: Self.serversKey) ?? []
        rebuildDirectAccountsSnapshot()
    }

    var hasAnyConfiguredSource: Bool {
        !directAccounts.isEmpty || serverSources.contains(where: \.enabled)
    }

    var allSourcesOffline: Bool {
        guard hasAnyConfiguredSource, !sourceHealth.isEmpty else { return false }
        return sourceHealth.values.allSatisfy { !$0.ok }
    }

    var footerSummaryText: String {
        let summaries = sourceHealth.values.filter(\.ok).map(\.summary).filter { !$0.isEmpty }
        if !summaries.isEmpty { return summaries.joined(separator: " · ") }
        if !hasAnyConfiguredSource { return "No sources configured" }
        return "\(accounts.count) accounts"
    }

    // MARK: - Persistence

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: - Source Management

    func upsertDirectAccount(_ record: DirectAccountRecord, tokens: DirectOAuthTokens) {
        if let idx = directAccounts.firstIndex(where: { $0.provider == record.provider && $0.email.lowercased() == record.email.lowercased() }) {
            let existingID = directAccounts[idx].id
            var updated = record
            updated = DirectAccountRecord(
                id: existingID,
                provider: record.provider,
                email: record.email,
                accountID: record.accountID ?? directAccounts[idx].accountID,
                organizationID: record.organizationID ?? directAccounts[idx].organizationID,
                note: directAccounts[idx].note ?? record.note,
                disabled: false,
                cachedPlan: record.cachedPlan ?? directAccounts[idx].cachedPlan
            )
            directAccounts[idx] = updated
            directService.saveTokens(tokens, for: existingID)
        } else {
            directAccounts.append(record)
            directService.saveTokens(tokens, for: record.id)
        }
        Task { await refresh(forceQuotas: true) }
    }

    func removeDirectAccount(id: String) {
        directService.deleteTokens(for: id)
        directAccounts.removeAll { $0.id == id }
        quotas.removeValue(forKey: "direct:\(id)")
        quotaErrors.remove("direct:\(id)")
        rebuildDirectAccountsSnapshot()
        Task { await refresh(forceQuotas: false) }
    }

    func importLocalCLIAccounts() -> Int {
        let found = directService.importLocalCLIAccounts()
        for (record, tokens) in found {
            upsertDirectAccount(record, tokens: tokens)
        }
        return found.count
    }

    func addServerSource(kind: PoolSourceKind, name: String, rawURL: String, password: String?, loginRole: String = "admin") throws {
        guard let normalized = normalizeServerURL(rawURL) else { throw SourceError.invalidURL }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = PoolServerSourceConfig(
            kind: kind,
            name: trimmedName.isEmpty ? kind.displayName : trimmedName,
            baseURL: normalized,
            enabled: true,
            loginRole: loginRole
        )
        if let password, !password.isEmpty {
            let key = kind == .easyCLIProxyAPI ? EasyCLIProxyAPIClient.passwordKey(for: config.id) : CodexLBClient.passwordKey(for: config.id)
            PoolBarKeychain.save(password, account: key)
        }
        serverSources.append(config)
        Task { await refresh(forceQuotas: true) }
    }

    func updateServerSource(_ updated: PoolServerSourceConfig, newPassword: String?) {
        guard let idx = serverSources.firstIndex(where: { $0.id == updated.id }) else { return }
        serverSources[idx] = updated
        cpaClients.removeValue(forKey: updated.id)?.invalidate()
        codexLBClients.removeValue(forKey: updated.id)?.invalidate()
        if let newPassword, !newPassword.isEmpty {
            let key = updated.kind == .easyCLIProxyAPI ? EasyCLIProxyAPIClient.passwordKey(for: updated.id) : CodexLBClient.passwordKey(for: updated.id)
            PoolBarKeychain.save(newPassword, account: key)
        }
        Task { await refresh(forceQuotas: true) }
    }

    func removeServerSource(id: String) {
        cpaClients.removeValue(forKey: id)?.invalidate()
        codexLBClients.removeValue(forKey: id)?.invalidate()
        PoolBarKeychain.delete(account: EasyCLIProxyAPIClient.passwordKey(for: id))
        PoolBarKeychain.delete(account: CodexLBClient.passwordKey(for: id))
        serverSources.removeAll { $0.id == id }
        sourceHealth.removeValue(forKey: id)
        Task { await refresh(forceQuotas: false) }
    }

    // MARK: - Refresh Pipeline

    func refresh(forceQuotas: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }

        let now = Date()
        let needDirectQuotas = forceQuotas || lastDirectQuotaFetch == nil || now.timeIntervalSince(lastDirectQuotaFetch!) >= 300
        let needCPAQuotas = forceQuotas || lastCPAQuotaFetch == nil || now.timeIntervalSince(lastCPAQuotaFetch!) >= 300
        let period = preferences.period

        var mergedAccounts: [PoolAccount] = []
        var mergedQuotas = quotas
        var mergedErrors = quotaErrors
        var mergedUsage: [String: AccountUsage] = [:]
        var overviews: [UsageOverview] = []
        var healthMap: [String: SourceHealth] = [:]

        // 1. Direct Accounts
        if !directAccounts.isEmpty {
            let directSnapshot = directAccounts
            var directOKCount = 0
            var directLastErr: String? = nil

            if needDirectQuotas {
                let service = self.directService
                var fetchedDirect: [(String, Result<(AccountQuota, String?, String?), Error>)] = []
                await withTaskGroup(of: (String, Result<(AccountQuota, String?, String?), Error>).self) { group in
                    for record in directSnapshot where !record.disabled {
                        group.addTask {
                            do {
                                let res = try await service.fetchQuota(for: record)
                                return (record.id, .success(res))
                            } catch {
                                return (record.id, .failure(error))
                            }
                        }
                    }
                    for await item in group { fetchedDirect.append(item) }
                }
                for (recID, result) in fetchedDirect {
                    let fullID = "direct:\(recID)"
                    switch result {
                    case .success(let (quota, orgID, updatedEmail)):
                        mergedQuotas[fullID] = quota
                        mergedErrors.remove(fullID)
                        directOKCount += 1
                        if let idx = directAccounts.firstIndex(where: { $0.id == recID }) {
                            var changed = false
                            var copy = directAccounts[idx]
                            if let orgID, copy.organizationID != orgID { copy.organizationID = orgID; changed = true }
                            if let updatedEmail, copy.email != updatedEmail { copy.email = updatedEmail; changed = true }
                            if let p = quota.plan, copy.cachedPlan != p { copy.cachedPlan = p; changed = true }
                            if changed { directAccounts[idx] = copy }
                        }
                    case .failure(let err):
                        mergedErrors.insert(fullID)
                        directLastErr = err.localizedDescription
                    }
                }
                lastDirectQuotaFetch = Date()
            } else {
                directOKCount = directSnapshot.filter { !$0.disabled }.count
            }

            for record in directAccounts {
                mergedAccounts.append(makeDirectPoolAccount(record, quotaError: mergedErrors.contains("direct:\(record.id)")))
            }
            let activeDirect = directAccounts.filter { !$0.disabled }.count
            healthMap["direct"] = SourceHealth(
                sourceID: "direct",
                name: "Direct",
                kind: .direct,
                ok: activeDirect == 0 || directOKCount > 0 || directLastErr == nil,
                summary: "Direct (\(directAccounts.count))",
                error: directLastErr
            )
        }

        // 2. Server Sources (EasyCLIProxyAPI & codex-lb) in parallel
        let enabledServers = serverSources.filter(\.enabled)
        if !enabledServers.isEmpty {
            enum ServerResult {
                case success(PoolServerSourceConfig, ServerSourceSnapshot)
                case failure(PoolServerSourceConfig, String)
            }
            var serverResults: [ServerResult] = []
            for server in enabledServers {
                do {
                    switch server.kind {
                    case .easyCLIProxyAPI:
                        let client = try cpaClient(for: server)
                        let snap = try await client.fetchSnapshot(period: period, includeQuotas: needCPAQuotas)
                        serverResults.append(.success(server, snap))
                    case .codexLB:
                        let client = try codexLBClient(for: server)
                        let snap = try await client.fetchSnapshot(period: period)
                        serverResults.append(.success(server, snap))
                    case .direct:
                        break
                    }
                } catch {
                    serverResults.append(.failure(server, error.localizedDescription))
                }
            }
            if needCPAQuotas && enabledServers.contains(where: { $0.kind == .easyCLIProxyAPI }) {
                lastCPAQuotaFetch = Date()
            }
            for result in serverResults {
                switch result {
                case .success(let server, let snap):
                    mergedAccounts.append(contentsOf: snap.accounts)
                    for (id, q) in snap.quotas {
                        mergedQuotas[id] = q
                        mergedErrors.remove(id)
                    }
                    for (id, u) in snap.usageByAccount { mergedUsage[id] = u }
                    if let ov = snap.overview { overviews.append(ov) }
                    healthMap[server.id] = SourceHealth(
                        sourceID: server.id, name: server.name, kind: server.kind,
                        ok: true, summary: snap.statusSummary, error: nil
                    )
                case .failure(let server, let msg):
                    // Keep last known accounts for this server dimmed instead of vanishing
                    let existing = accounts.filter { $0.sourceID == server.id }
                    mergedAccounts.append(contentsOf: existing)
                    healthMap[server.id] = SourceHealth(
                        sourceID: server.id, name: server.name, kind: server.kind,
                        ok: false, summary: server.name, error: msg
                    )
                }
            }
        }

        accounts = mergedAccounts
        quotas = mergedQuotas
        quotaErrors = mergedErrors
        accountUsage = mergedUsage
        overview = UsageOverview.merge(overviews)
        sourceHealth = healthMap
        fetchedAt = Date()
    }

    private func rebuildDirectAccountsSnapshot() {
        let nonDirect = accounts.filter { $0.sourceKind != .direct }
        let direct = directAccounts.map { makeDirectPoolAccount($0, quotaError: quotaErrors.contains("direct:\($0.id)")) }
        accounts = direct + nonDirect
    }

    private func makeDirectPoolAccount(_ record: DirectAccountRecord, quotaError: Bool) -> PoolAccount {
        let fullID = "direct:\(record.id)"
        let hasTokens = directService.loadTokens(for: record.id) != nil
        let state: PoolAccountState = record.disabled ? .paused
            : !hasTokens ? .reauthRequired
            : .available
        let caps = PoolAccountCapabilities(
            canPauseResume: true,
            canCycleRouting: false,
            canEditPriority: false,
            canEditNote: true,
            canResetCooldown: false,
            canRefreshToken: record.provider == .claude || record.provider == .codex,
            canReauth: true,
            canRemove: true,
            canToggleWarmup: false,
            dashboardURL: nil
        )
        return PoolAccount(
            id: fullID,
            sourceID: "direct",
            sourceKind: .direct,
            sourceName: "Direct",
            rawAccountID: record.id,
            authIndex: nil,
            accountID: record.accountID,
            providerKind: record.provider,
            displayName: record.email,
            detailSubtitle: (record.note?.isEmpty == false ? record.note! : "Direct OAuth"),
            note: record.note,
            disabled: record.disabled,
            requiresLogin: !hasTokens,
            inCooldown: false,
            cooldownCount: 0,
            state: state,
            plan: quotas[fullID]?.plan ?? record.cachedPlan,
            priority: nil,
            routingPolicy: nil,
            securityWorkAuthorized: false,
            limitWarmupEnabled: nil,
            quotaPlugin: nil,
            runtimeRequests: nil,
            capabilities: caps
        )
    }

    // MARK: - Unified Account Mutations

    func togglePause(_ account: PoolAccount) async throws {
        guard mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .status
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        switch account.sourceKind {
        case .direct:
            if let idx = directAccounts.firstIndex(where: { $0.id == account.rawAccountID }) {
                directAccounts[idx].disabled.toggle()
                rebuildDirectAccountsSnapshot()
                if !directAccounts[idx].disabled { await refresh(forceQuotas: true) }
            }
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: account.sourceID)
            try await client.modifyCredential(for: account, path: "/credentials/status", fields: ["disabled": !account.disabled])
            await refresh(forceQuotas: account.disabled)
        case .codexLB:
            let client = try codexLBClient(forID: account.sourceID)
            try await client.pauseOrReactivate(account, pause: !account.disabled)
            await refresh(forceQuotas: false)
        }
    }

    func cycleRouting(_ account: PoolAccount) async throws {
        guard mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .routing
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        switch account.sourceKind {
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: account.sourceID)
            let next = nextRoutingPriority(after: account.priority)
            try await client.modifyCredential(for: account, path: "/credentials/fields", fields: ["priority": next])
            await refresh(forceQuotas: false)
        case .codexLB:
            let client = try codexLBClient(forID: account.sourceID)
            let next = nextCodexLBRoutingPolicy(after: account.routingPolicy)
            try await client.updateRoutingPolicy(account, policy: next)
            await refresh(forceQuotas: false)
        case .direct:
            break
        }
    }

    func setPriority(_ account: PoolAccount, priority: Int) async throws {
        guard account.sourceKind == .easyCLIProxyAPI, mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .routing
        defer { mutatingAccounts.removeValue(forKey: account.id) }
        let client = try cpaClient(forID: account.sourceID)
        try await client.modifyCredential(for: account, path: "/credentials/fields", fields: ["priority": priority])
        await refresh(forceQuotas: false)
    }

    func editNote(_ account: PoolAccount, value: String) async throws {
        guard mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .note
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch account.sourceKind {
        case .direct:
            if let idx = directAccounts.firstIndex(where: { $0.id == account.rawAccountID }) {
                directAccounts[idx].note = trimmed.isEmpty ? nil : trimmed
                rebuildDirectAccountsSnapshot()
            }
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: account.sourceID)
            try await client.modifyCredential(for: account, path: "/credentials/fields", fields: ["note": trimmed])
            await refresh(forceQuotas: false)
        case .codexLB:
            let client = try codexLBClient(forID: account.sourceID)
            try await client.updateAlias(account, alias: trimmed)
            await refresh(forceQuotas: false)
        }
    }

    func resetCooldown(_ account: PoolAccount) async throws {
        guard account.sourceKind == .easyCLIProxyAPI, mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .cooldown
        defer { mutatingAccounts.removeValue(forKey: account.id) }
        let client = try cpaClient(forID: account.sourceID)
        try await client.resetCooldown(for: account)
        await refresh(forceQuotas: false)
    }

    func refreshToken(_ account: PoolAccount) async throws {
        guard mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .refresh
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        switch account.sourceKind {
        case .direct:
            guard let rec = directAccounts.first(where: { $0.id == account.rawAccountID }) else { return }
            _ = try await directService.validTokens(for: rec, forceRefresh: true)
            await refresh(forceQuotas: true)
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: account.sourceID)
            try await client.refreshToken(for: account)
            await refresh(forceQuotas: true)
        case .codexLB:
            break
        }
    }

    func toggleWarmup(_ account: PoolAccount) async throws {
        guard account.sourceKind == .codexLB, mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .status
        defer { mutatingAccounts.removeValue(forKey: account.id) }
        let client = try codexLBClient(forID: account.sourceID)
        try await client.setLimitWarmup(account, enabled: !(account.limitWarmupEnabled ?? false))
        await refresh(forceQuotas: false)
    }

    func consumeQuotaReset(_ account: PoolAccount, option: QuotaResetOption, requestID: String) async throws -> String {
        guard mutatingAccounts[account.id] == nil else {
            throw SourceError.invalidResponse("Another action is already in progress.")
        }
        mutatingAccounts[account.id] = .resetCredit
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        let result: String
        switch account.sourceKind {
        case .direct:
            guard let rec = directAccounts.first(where: { $0.id == account.rawAccountID }) else {
                throw DirectAuthError.missingTokens
            }
            result = try await directService.consumeResetCredit(for: rec, option: option, requestID: requestID)
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: account.sourceID)
            result = try await client.consumeQuotaReset(for: account, option: option, requestID: requestID)
        case .codexLB:
            let client = try codexLBClient(forID: account.sourceID)
            result = try await client.consumeResetCredit(account, redeemRequestID: requestID)
        }
        await refresh(forceQuotas: true)
        return result
    }

    // MARK: - Client Cache

    private func cpaClient(for config: PoolServerSourceConfig) throws -> EasyCLIProxyAPIClient {
        if let existing = cpaClients[config.id] { return existing }
        let created = try EasyCLIProxyAPIClient(config: config)
        cpaClients[config.id] = created
        return created
    }

    private func cpaClient(forID id: String) throws -> EasyCLIProxyAPIClient {
        guard let config = serverSources.first(where: { $0.id == id && $0.kind == .easyCLIProxyAPI }) else {
            throw SourceError.invalidResponse("EasyCLIProxyAPI source not found.")
        }
        return try cpaClient(for: config)
    }

    private func codexLBClient(for config: PoolServerSourceConfig) throws -> CodexLBClient {
        if let existing = codexLBClients[config.id] { return existing }
        let created = try CodexLBClient(config: config)
        codexLBClients[config.id] = created
        return created
    }

    private func codexLBClient(forID id: String) throws -> CodexLBClient {
        guard let config = serverSources.first(where: { $0.id == id && $0.kind == .codexLB }) else {
            throw SourceError.invalidResponse("codex-lb source not found.")
        }
        return try codexLBClient(for: config)
    }
}
