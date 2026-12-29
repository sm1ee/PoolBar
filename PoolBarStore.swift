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
    case compact = "Compact (per provider)"
    case combined = "Combined"
    case percent = "Combined + percent"
    case accounts = "Per account"
    case named = "Per account + name"
    var id: Self { self }
}

enum PoolDisplayPreset: String, CaseIterable, Identifiable {
    case minimal = "Minimal"
    case balanced = "Balanced"
    case power = "Power User"
    var id: Self { self }
}

struct AutoDetectSummary: Equatable {
    let cliImported: Int
    let legacyServersAdded: [LegacyServerCandidate]
    let liveLocalServersAdded: [DetectedServerInfo]

    var totalAdded: Int { cliImported + legacyServersAdded.count + liveLocalServersAdded.count }
}

enum MeterColors: String, CaseIterable, Identifiable, Codable {
    case warnings = "Warnings Only", full = "Full Color", usage = "Usage Only", mono = "Monochrome"
    var id: Self { self }
}

enum CardDensity: String, CaseIterable, Identifiable, Codable {
    case comfortable = "Comfortable", compact = "Compact"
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
    var cardDensityRaw = CardDensity.comfortable.rawValue
    var showUsage = true
    var showMeter = true
    var showSparkline = false
    var showFiveHours = true
    var showWeekly = true
    var showFable = true
    var attentionOnly = false
    var shortcut = false
    var alerts = true
    var deduplicateAccounts = true
    var localUsageScan = true
    var providerStatusAlerts = true
    var hiddenMenuBarAccountIDs: Set<String> = []
    var hiddenMenuBarProviders: Set<String> = []

    var theme: PoolTheme { PoolTheme(rawValue: themeRaw) ?? .system }
    var chart: UsageChartStyle { UsageChartStyle(rawValue: chartRaw) ?? .area }
    var sort: AccountSort { AccountSort(rawValue: sortRaw) ?? .lowest }
    var period: UsagePeriod { UsagePeriod(rawValue: periodRaw) ?? .week }
    var meter: MeterStyle { MeterStyle(rawValue: meterRaw) ?? .named }
    var colors: MeterColors { MeterColors(rawValue: colorsRaw) ?? .full }
    var cardDensity: CardDensity { CardDensity(rawValue: cardDensityRaw) ?? .comfortable }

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
        cardDensityRaw = try c.decodeIfPresent(String.self, forKey: .cardDensityRaw) ?? CardDensity.comfortable.rawValue
        showUsage = try c.decodeIfPresent(Bool.self, forKey: .showUsage) ?? true
        showMeter = try c.decodeIfPresent(Bool.self, forKey: .showMeter) ?? true
        showSparkline = try c.decodeIfPresent(Bool.self, forKey: .showSparkline) ?? false
        showFiveHours = try c.decodeIfPresent(Bool.self, forKey: .showFiveHours) ?? true
        showWeekly = try c.decodeIfPresent(Bool.self, forKey: .showWeekly) ?? true
        showFable = try c.decodeIfPresent(Bool.self, forKey: .showFable) ?? true
        attentionOnly = try c.decodeIfPresent(Bool.self, forKey: .attentionOnly) ?? false
        shortcut = try c.decodeIfPresent(Bool.self, forKey: .shortcut) ?? false
        alerts = try c.decodeIfPresent(Bool.self, forKey: .alerts) ?? true
        deduplicateAccounts = try c.decodeIfPresent(Bool.self, forKey: .deduplicateAccounts) ?? true
        localUsageScan = try c.decodeIfPresent(Bool.self, forKey: .localUsageScan) ?? true
        providerStatusAlerts = try c.decodeIfPresent(Bool.self, forKey: .providerStatusAlerts) ?? true
        hiddenMenuBarAccountIDs = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenMenuBarAccountIDs) ?? []
        hiddenMenuBarProviders = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenMenuBarProviders) ?? []
    }
}

@MainActor
final class PoolBarStore: ObservableObject {
    private static let prefsKey = "poolbar.preferences.v1"
    private static let directKey = "poolbar.directAccounts.v1"
    private static let serversKey = "poolbar.serverSources.v1"
    enum Mode { case app, cli, cliUsage, watch }
    private let mode: Mode
    private let initialSettings: [String: Data]

    private static func settingsSnapshot() -> [String: Data] {
        var settings: [String: Data] = [:]
        for key in [prefsKey, directKey, serversKey] {
            settings[key] = UserDefaults.standard.data(forKey: key)
        }
        return settings
    }

    var watchSettingsChanged: Bool {
        mode == .watch && initialSettings != Self.settingsSnapshot()
    }

    @Published var preferences: PoolPreferences {
        didSet {
            save(preferences, key: Self.prefsKey)
            if preferences.period != oldValue.period {
                Task { await refresh() }
            }
        }
    }
    @Published var directAccounts: [DirectAccountRecord] {
        didSet { save(directAccounts, key: Self.directKey) }
    }
    @Published var serverSources: [PoolServerSourceConfig] {
        didSet {
            save(serverSources, key: Self.serversKey)
            for source in oldValue where source.enabled && !serverSources.contains(source) {
                discardServerSnapshot(id: source.id)
            }
        }
    }

    @Published private(set) var accounts: [PoolAccount] = []
    @Published private(set) var quotas: [String: AccountQuota] = [:]
    @Published private(set) var quotaErrors: Set<String> = []
    @Published private(set) var accountUsage: [String: AccountUsage] = [:]
    @Published private(set) var overview: UsageOverview?
    @Published private(set) var overviewIsLocalCLI = false
    @Published private(set) var providerIncidents: [ProviderKind: ProviderIncident] = [:]
    @Published private(set) var sourceHealth: [String: SourceHealth] = [:]
    var gatewayReports: [GatewayUsageReport] {
        serverSources.compactMap { server in
            guard server.enabled, let health = sourceHealth[server.id], health.ok,
                  let report = health.gatewayUsage, report.period == runtimeUsagePeriod.shortLabel else { return nil }
            return report
        }
    }
    @Published private(set) var fetchedAt = Date.distantPast
    /// The time of the usage totals, which can be from an earlier refresh than the rest.
    private(set) var usageFetchedAt = Date.distantPast
    @Published private(set) var refreshing = false
    private(set) var runtimeUsagePeriod: UsagePeriod
    @Published private(set) var mutatingAccounts: [String: AccountMutationKind] = [:]
    @Published var statusBanner: String?
    @Published var pendingTotpSource: PoolServerSourceConfig?

    let directService: DirectProviderService
    private let serverSession: () -> URLSessionConfiguration
    private let statusMonitor = ProviderStatusMonitor()
    private var cpaClients: [String: EasyCLIProxyAPIClient] = [:]
    private var codexLBClients: [String: CodexLBClient] = [:]
    private var sub2apiClients: [String: Sub2APIClient] = [:]
    /// Direct accounts whose own session the provider rejected. Only a new sign-in brings them back.
    private var expiredDirectIDs: Set<String> = []
    private var lastDirectQuotaFetch: Date?
    private var lastCPAQuotaFetch: Date?
    private var lastExpiredResetRefresh: Date?
    private var lastStatusFetch: Date?
    private var lastStatusProviders: Set<ProviderKind> = []
    private var lastLocalUsageScan: (period: UsagePeriod, date: Date)?
    private var cachedLocalOverview: UsageOverview?
    private var cachedLocalOverviewPeriod: UsagePeriod?
    private var refreshTask: Task<Void, Never>?
    private var pendingRefreshForceQuotas: Bool?
    private var pendingRefreshUsagePeriod: UsagePeriod?
    private var activeRefreshUsagePeriod: UsagePeriod?
    private var retriedLaunchLocalNetwork = false
    private var localUsageScanTask: Task<Void, Never>?
    private var statusMonitorTask: Task<Void, Never>?

    init(mode: Mode = .app, directService: DirectProviderService = DirectProviderService(),
         serverSession: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        self.mode = mode
        self.directService = directService
        self.serverSession = serverSession
        let settings = Self.settingsSnapshot()
        self.initialSettings = mode == .watch ? settings : [:]
        func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
            guard let data = settings[key] else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
        let loadedPreferences = load(PoolPreferences.self, key: Self.prefsKey) ?? PoolPreferences()
        self.preferences = loadedPreferences
        let storedDirect = load([DirectAccountRecord].self, key: Self.directKey) ?? []
        self.directAccounts = storedDirect.map { record in
            var migrated = record
            if migrated.importSource == nil { migrated.importSource = legacyImportSource(note: record.note) }
            return migrated
        }
        let storedServers = load([PoolServerSourceConfig].self, key: Self.serversKey) ?? []
        let normalizedServers = storedServers.map { config -> PoolServerSourceConfig in
            var normalizedConfig = config
            if let normalized = config.kind.normalizedEndpoint(config.baseURL) { normalizedConfig.baseURL = normalized }
            return normalizedConfig
        }
        self.serverSources = normalizedServers
        let serverURLsWereNormalized = normalizedServers != storedServers
        let runtimeCache = Self.loadRuntimeCache()
        self.accounts = runtimeCache?.accounts ?? []
        let now = Date()
        self.quotas = (runtimeCache?.quotas ?? Self.loadQuotaCache()).mapValues { $0.currentCredits(at: now) }
        self.quotaErrors = Set(runtimeCache?.quotaErrors ?? [])
        let cachedUsagePeriod = runtimeCache?.usagePeriod
        // The CLI selects its own period. Only the app is bound to the Settings picker.
        let restoreUsage = cachedUsagePeriod != nil && (mode != .app || cachedUsagePeriod == loadedPreferences.period)
        self.accountUsage = restoreUsage ? runtimeCache?.accountUsage ?? [:] : [:]
        self.overview = restoreUsage ? runtimeCache?.overview : nil
        self.overviewIsLocalCLI = restoreUsage && (runtimeCache?.overviewIsLocalCLI ?? false)
        var cachedHealth = runtimeCache?.sourceHealth ?? [:]
        if !restoreUsage {
            for id in cachedHealth.keys { cachedHealth[id]?.gatewayUsage = nil }
        }
        self.sourceHealth = cachedHealth
        var cachedIncidents: [ProviderKind: ProviderIncident] = [:]
        for (rawProvider, incident) in runtimeCache?.providerIncidents ?? [:] {
            cachedIncidents[ProviderKind(rawProvider: rawProvider)] = incident
        }
        self.providerIncidents = cachedIncidents
        self.fetchedAt = runtimeCache?.fetchedAt ?? .distantPast
        self.usageFetchedAt = runtimeCache?.usageFetchedAt ?? .distantPast
        self.runtimeUsagePeriod = cachedUsagePeriod ?? loadedPreferences.period
        self.cachedLocalOverview = self.overviewIsLocalCLI ? self.overview : nil
        self.cachedLocalOverviewPeriod = cachedLocalOverview == nil ? nil : cachedUsagePeriod
        if directAccounts != storedDirect { save(directAccounts, key: Self.directKey) }
        if serverURLsWereNormalized { save(serverSources, key: Self.serversKey) }
        expiredDirectIDs = Set(accounts.filter { $0.sourceKind == .direct && $0.state == .reauthRequired }.map(\.rawAccountID))
        rebuildDirectAccountsSnapshot()
        // Settings can change in another process, or the app can quit before the next
        // refresh. Never restore accounts for a disabled, removed or repointed server.
        let enabled = normalizedServers.filter(\.enabled)
        var obsolete = Set(sourceHealth.values.filter { health in
            health.kind != .direct && !enabled.contains {
                $0.id == health.sourceID && $0.kind == health.kind &&
                (health.gatewayEndpoint == nil || $0.baseURL == health.gatewayEndpoint)
            }
        }.map(\.sourceID))
        for account in accounts where account.sourceKind != .direct {
            let endpoint = account.capabilities.dashboardURL.flatMap { normalizeServerURL($0.absoluteString) }
            if !enabled.contains(where: {
                $0.id == account.sourceID && $0.kind == account.sourceKind && (endpoint == nil || $0.baseURL == endpoint)
            }) {
                obsolete.insert(account.sourceID)
            }
        }
        for id in obsolete { discardServerSnapshot(id: id) }
        if directAccounts.isEmpty { sourceHealth.removeValue(forKey: "direct") }
        let providers = Set(accounts.map(\.providerKind))
        providerIncidents = providerIncidents.filter { providers.contains($0.key) }
    }

    private static var quotaCacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PoolBar", isDirectory: true).appendingPathComponent("quota-cache.json")
    }

    private static var runtimeCacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PoolBar", isDirectory: true).appendingPathComponent("runtime-cache.json")
    }

    private static func loadRuntimeCache() -> PoolBarRuntimeCache? {
        guard let data = try? Data(contentsOf: runtimeCacheURL),
              let decoded = try? JSONDecoder().decode(PoolBarRuntimeCache.self, from: data),
              decoded.version == PoolBarRuntimeCache.currentVersion else { return nil }
        return decoded
    }

    private static func loadQuotaCache() -> [String: AccountQuota] {
        guard let data = try? Data(contentsOf: quotaCacheURL),
              let decoded = try? JSONDecoder().decode([String: AccountQuota].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func saveQuotaCache(_ map: [String: AccountQuota]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        writeUserOnlyAtomically(data, to: quotaCacheURL)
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

    var visibleAccounts: [PoolAccount] {
        deduplicatePoolAccounts(accounts, quotas: quotas, sourceHealth: sourceHealth, enabled: preferences.deduplicateAccounts)
    }

    func needsAttention(_ account: PoolAccount) -> Bool {
        !account.isActive(sourceHealth: sourceHealth) || quotaErrors.contains(account.id)
            || quotas[account.id]?.windows.contains(where: { $0.label != "Extra usage" && ($0.remaining ?? 100) < 30 }) == true
    }

    func isHiddenFromMenuBar(_ account: PoolAccount) -> Bool {
        preferences.hiddenMenuBarAccountIDs.contains(account.id)
            || preferences.hiddenMenuBarProviders.contains(account.providerKind.rawIdentifier)
    }

    func toggleMenuBarVisibility(accountID: String) {
        if preferences.hiddenMenuBarAccountIDs.contains(accountID) {
            preferences.hiddenMenuBarAccountIDs.remove(accountID)
        } else {
            preferences.hiddenMenuBarAccountIDs.insert(accountID)
        }
    }

    func toggleMenuBarProviderVisibility(_ provider: ProviderKind) {
        let key = provider.rawIdentifier
        if preferences.hiddenMenuBarProviders.contains(key) {
            preferences.hiddenMenuBarProviders.remove(key)
        } else {
            preferences.hiddenMenuBarProviders.insert(key)
        }
    }

    func resetHiddenMenuBarAccounts() {
        preferences.hiddenMenuBarAccountIDs.removeAll()
        preferences.hiddenMenuBarProviders.removeAll()
    }

    func applyPreset(_ preset: PoolDisplayPreset) {
        switch preset {
        case .minimal:
            preferences.meterRaw = MeterStyle.compact.rawValue
            preferences.colorsRaw = MeterColors.warnings.rawValue
            preferences.cardDensityRaw = CardDensity.compact.rawValue
            preferences.showMeter = true
            preferences.showSparkline = false
            preferences.showUsage = true
        case .balanced:
            preferences.meterRaw = MeterStyle.named.rawValue
            preferences.colorsRaw = MeterColors.full.rawValue
            preferences.cardDensityRaw = CardDensity.comfortable.rawValue
            preferences.showMeter = true
            preferences.showSparkline = false
            preferences.showUsage = true
            preferences.showFiveHours = true
            preferences.showWeekly = true
            preferences.showFable = true
        case .power:
            preferences.meterRaw = MeterStyle.named.rawValue
            preferences.colorsRaw = MeterColors.full.rawValue
            preferences.showMeter = true
            preferences.showSparkline = true
            preferences.showUsage = true
            preferences.shortcut = true
            preferences.alerts = true
        }
    }

    func cycleUsagePeriod() {
        preferences.periodRaw = preferences.period.next.rawValue
    }

    /// Sub2API cannot be detected, so a server above its address is another one. It must not get the key.
    func probeServer(rawURL: String, kind: PoolSourceKind) async -> DetectedServerInfo? {
        await directService.probeServerURL(rawURL, includingParents: kind != .sub2api)
    }

    /// Zero-typing 1-click onboarding: imports local CLI accounts, migrates legacy statusbar configs,
    /// and discovers the CC Switch database and local EasyCLIProxyAPI / codex-lb servers.
    func autoDetectEverything() async -> AutoDetectSummary {
        let service = self.directService
        async let cliTask = Task.detached(priority: .userInitiated) {
            service.importLocalCLIAccounts()
        }.value
        async let legacyTask = Task.detached(priority: .userInitiated) {
            service.discoverLegacyStatusBarServers()
        }.value
        async let liveLocalTask = service.scanLocalLoopbackServers()
        async let ccSwitch = Task.detached(priority: .userInitiated) {
            CCSwitchUsage.detect()
        }.value

        let foundCLI = await cliTask
        let legacyCandidates = await legacyTask
        var liveLocal = await liveLocalTask
        if let database = await ccSwitch { liveLocal.append(database) }

        applyImportedCLIAccounts(foundCLI, triggerRefresh: false)
        let legacy = applyLegacyServerCandidates(legacyCandidates, triggerRefresh: false)

        var addedLocal: [DetectedServerInfo] = []
        for info in liveLocal {
            let exists = serverSources.contains { $0.kind == info.kind && info.kind.isSameServer($0.baseURL, info.baseURL) }
            guard !exists else { continue }
            let role = (info.kind == .codexLB && info.guestAvailable && info.authRequired) ? "guest" : "admin"
            let config = PoolServerSourceConfig(
                kind: info.kind,
                name: info.suggestedName,
                baseURL: info.baseURL,
                enabled: true,
                loginRole: role
            )
            serverSources.append(config)
            addedLocal.append(info)
        }
        await refresh(forceQuotas: true)
        return AutoDetectSummary(
            cliImported: foundCLI.count,
            legacyServersAdded: legacy,
            liveLocalServersAdded: addedLocal
        )
    }

    // MARK: - Persistence

    private func save<T: Encodable>(_ value: T, key: String) {
        // A long-running CLI watch must never write its settings over later edits in the app.
        guard mode == .app else { return }
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: - Source Management

    func upsertDirectAccount(_ record: DirectAccountRecord, tokens: DirectOAuthTokens, triggerRefresh: Bool = true) {
        if let idx = directAccounts.firstIndex(where: { directAccountMatches(existing: $0, incoming: record) }) {
            let existing = directAccounts[idx]
            let keepOwnSession = record.importSource != nil
                && existing.importSource == nil
                && !expiredDirectIDs.contains(existing.id)
                && directService.loadTokens(for: existing.id) != nil
            // The next launch reads the import source back from an "Imported from" note.
            let staleNote = record.importSource == nil && isAutoGeneratedAccountNote(existing.note)
            directAccounts[idx] = DirectAccountRecord(
                id: existing.id,
                provider: record.provider,
                email: keepOwnSession ? existing.email : record.email,
                accountID: stableAccountID(record) ?? stableAccountID(existing) ?? record.accountID ?? existing.accountID,
                organizationID: record.organizationID ?? existing.organizationID,
                note: keepOwnSession ? existing.note : (staleNote ? nil : existing.note) ?? record.note,
                disabled: record.importSource == nil ? false : existing.disabled,
                cachedPlan: record.cachedPlan ?? existing.cachedPlan,
                importSource: keepOwnSession ? nil : record.importSource
            )
            if !keepOwnSession {
                directService.saveTokens(tokens, for: existing.id)
                expiredDirectIDs.remove(existing.id)
            }
        } else {
            directAccounts.append(record)
            directService.saveTokens(tokens, for: record.id)
        }
        if triggerRefresh {
            Task { await refresh(forceQuotas: true) }
        }
    }

    private func applyImportedCLIAccounts(_ found: [(DirectAccountRecord, DirectOAuthTokens)], triggerRefresh: Bool) {
        guard !found.isEmpty else { return }
        for (record, tokens) in found {
            upsertDirectAccount(record, tokens: tokens, triggerRefresh: false)
        }
        rebuildDirectAccountsSnapshot()
        if triggerRefresh {
            Task { await refresh(forceQuotas: true) }
        }
    }

    func removeDirectAccount(id: String) {
        directService.deleteTokens(for: id)
        directAccounts.removeAll { $0.id == id }
        let fullID = "direct:\(id)"
        quotas.removeValue(forKey: fullID)
        quotaErrors.remove(fullID)
        preferences.hiddenMenuBarAccountIDs.remove(fullID)
        rebuildDirectAccountsSnapshot()
        Task { await refresh(forceQuotas: false) }
    }

    func importLocalCLIAccounts() -> Int {
        let found = directService.importLocalCLIAccounts()
        applyImportedCLIAccounts(found, triggerRefresh: true)
        return found.count
    }

    func addServerSource(kind: PoolSourceKind, name: String, rawURL: String, password: String?, loginRole: String = "admin") throws {
        guard let normalized = kind.normalizedEndpoint(rawURL) else { throw SourceError.invalidURL }
        if kind.requiresGatewayKey && (password ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw SourceError.authFailed("Enter a \(kind.displayName) API key.")
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = PoolServerSourceConfig(
            kind: kind,
            name: trimmedName.isEmpty ? kind.displayName : trimmedName,
            baseURL: normalized,
            enabled: true,
            loginRole: loginRole
        )
        try saveServerCredential(password, for: config)
        serverSources.append(config)
        Task { await refresh(forceQuotas: true) }
    }

    private func saveServerCredential(_ value: String?, for config: PoolServerSourceConfig) throws {
        guard !config.kind.isReadOnlyGateway || config.kind.requiresGatewayKey, let value, !value.isEmpty else { return }
        let key = serverPasswordKey(kind: config.kind, id: config.id)
        guard PoolBarKeychain.save(value, account: key) else {
            throw SourceError.invalidResponse("Could not save the credential. The source was not changed.")
        }
    }

    func setServerEnabled(id: String, enabled: Bool) {
        guard var config = serverSources.first(where: { $0.id == id }) else { return }
        config.enabled = enabled
        updateServerSource(config)
    }

    private func updateServerSource(_ updated: PoolServerSourceConfig) {
        guard let idx = serverSources.firstIndex(where: { $0.id == updated.id }) else { return }
        serverSources[idx] = updated
        cpaClients.removeValue(forKey: updated.id)?.invalidate()
        codexLBClients.removeValue(forKey: updated.id)?.invalidate()
        sub2apiClients.removeValue(forKey: updated.id)?.invalidate()
        Task { await refresh(forceQuotas: true) }
    }

    func saveAndVerifyServerSource(_ updated: PoolServerSourceConfig, newPassword: String?) async throws -> ServerConnectionTestResult {
        guard serverSources.contains(where: { $0.id == updated.id }) else {
            throw SourceError.invalidResponse("Server not found.")
        }
        guard let normalized = updated.kind.normalizedEndpoint(updated.baseURL) else {
            throw SourceError.invalidURL
        }
        var normalizedConfig = updated
        normalizedConfig.baseURL = normalized
        var result: ServerConnectionTestResult?
        do {
            result = try await testServerConnection(
                kind: normalizedConfig.kind,
                rawURL: normalized,
                password: newPassword,
                loginRole: normalizedConfig.loginRole ?? "admin",
                existingSourceID: normalizedConfig.id
            )
        } catch SourceError.totpRequired {
            // The server accepted the password, so keep the edit and ask for the code afterwards.
        }
        guard serverSources.contains(where: { $0.id == normalizedConfig.id }) else {
            throw SourceError.invalidResponse("Server was removed.")
        }
        try saveServerCredential(newPassword, for: normalizedConfig)
        updateServerSource(normalizedConfig)
        guard let result else { throw SourceError.totpRequired }
        return result
    }

    func removeServerSource(id: String) {
        cpaClients.removeValue(forKey: id)?.invalidate()
        codexLBClients.removeValue(forKey: id)?.invalidate()
        sub2apiClients.removeValue(forKey: id)?.invalidate()
        if let source = serverSources.first(where: { $0.id == id }), source.kind.requiresGatewayKey {
            PoolBarKeychain.delete(account: serverPasswordKey(kind: source.kind, id: id))
        }
        PoolBarKeychain.delete(account: EasyCLIProxyAPIClient.passwordKey(for: id))
        PoolBarKeychain.delete(account: EasyCLIProxyAPIClient.sessionCookieKey(for: id))
        PoolBarKeychain.delete(account: CodexLBClient.passwordKey(for: id))
        PoolBarKeychain.delete(account: Sub2APIClient.passwordKey(for: id))
        let removedAccountIDs = Set(accounts.filter { $0.sourceID == id }.map(\.id))
        serverSources.removeAll { $0.id == id }
        preferences.hiddenMenuBarAccountIDs.subtract(removedAccountIDs)
        Task { await refresh(forceQuotas: false) }
    }

    private func discardServerSnapshot(id: String) {
        let removedAccountIDs = Set(accounts.filter { $0.sourceID == id }.map(\.id))
        accounts.removeAll { $0.sourceID == id }
        for acctID in removedAccountIDs {
            quotas.removeValue(forKey: acctID)
            quotaErrors.remove(acctID)
            accountUsage.removeValue(forKey: acctID)
        }
        sourceHealth.removeValue(forKey: id)
        if pendingTotpSource?.id == id { pendingTotpSource = nil }
        // The combined server total cannot be split back into per-server amounts.
        if !overviewIsLocalCLI { overview = nil }
        fetchedAt = .distantPast
        usageFetchedAt = .distantPast
    }

    func testServerConnection(
        kind: PoolSourceKind,
        rawURL: String,
        password: String?,
        loginRole: String = "admin",
        existingSourceID: String? = nil
    ) async throws -> ServerConnectionTestResult {
        guard let normalized = kind.normalizedEndpoint(rawURL) else { throw SourceError.invalidURL }
        let tempConfig = PoolServerSourceConfig(
            id: existingSourceID ?? UUID().uuidString,
            kind: kind,
            name: kind.displayName,
            baseURL: normalized,
            enabled: true,
            loginRole: loginRole
        )
        if kind.requiresGatewayKey, let existingSourceID,
           let saved = serverSources.first(where: { $0.id == existingSourceID }),
           saved.baseURL != normalized, (password ?? "").isEmpty {
            throw SourceError.authFailed("Enter the API key again for the new address.")
        }
        let effectivePassword: String? = {
            if kind.isReadOnlyGateway && !kind.requiresGatewayKey { return nil }
            if let password, !password.isEmpty { return password }
            if let existingSourceID {
                let key = serverPasswordKey(kind: kind, id: existingSourceID)
                return kind.requiresGatewayKey ? PoolBarKeychain.readActiveOnly(account: key) : PoolBarKeychain.read(account: key)
            }
            return nil
        }()
        switch kind {
        case .easyCLIProxyAPI:
            let client = try EasyCLIProxyAPIClient(config: tempConfig)
            defer { client.invalidate() }
            return try await client.testConnection(password: effectivePassword)
        case .codexLB:
            let client = try CodexLBClient(config: tempConfig)
            defer { client.invalidate() }
            return try await client.testConnection(password: effectivePassword)
        case .sub2api:
            let client = try Sub2APIClient(config: tempConfig)
            defer { client.invalidate() }
            return try await client.testConnection(password: effectivePassword)
        case .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
            let report = try await GatewaySourceClient(config: tempConfig, key: effectivePassword)
                .fetchSnapshot(period: preferences.period)
            return ServerConnectionTestResult(version: nil, accountCount: report.accounts.count, summary: report.statusSummary)
        case .direct:
            throw SourceError.invalidURL
        }
    }

    func importLegacyServerConfigs() -> [LegacyServerCandidate] {
        let candidates = directService.discoverLegacyStatusBarServers()
        return applyLegacyServerCandidates(candidates, triggerRefresh: true)
    }

    private func applyLegacyServerCandidates(_ candidates: [LegacyServerCandidate], triggerRefresh: Bool) -> [LegacyServerCandidate] {
        var added: [LegacyServerCandidate] = []
        for c in candidates {
            let exists = serverSources.contains { $0.kind == c.kind && c.kind.isSameServer($0.baseURL, c.baseURL) }
            guard !exists else { continue }
            let config = PoolServerSourceConfig(
                kind: c.kind,
                name: c.name,
                baseURL: c.baseURL,
                enabled: true,
                loginRole: c.loginRole
            )
            serverSources.append(config)
            added.append(c)
        }
        if triggerRefresh && !added.isEmpty {
            Task { await refresh(forceQuotas: true) }
        }
        return added
    }

    func verifyCodexLBTotp(sourceID: String, code: String) async throws {
        let client = try codexLBClient(forID: sourceID)
        do {
            try await client.ensureAuthenticated()
        } catch SourceError.totpRequired {
            try await client.verifyTotp(code)
        }
        if pendingTotpSource?.id == sourceID { pendingTotpSource = nil }
        await refresh(forceQuotas: true)
    }

    func startServerOAuth(for account: PoolAccount) async throws -> ServerOAuthSession {
        switch account.sourceKind {
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: account.sourceID)
            return try await client.startOAuth(provider: account.providerKind.rawIdentifier)
        case .codexLB:
            let client = try codexLBClient(forID: account.sourceID)
            return try await client.startOAuth(account: account)
        case .sub2api, .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
            throw SourceError.invalidResponse("Re-authenticate this account in the source dashboard.")
        case .direct:
            throw SourceError.invalidResponse("Use direct sign-in for direct accounts.")
        }
    }

    func finishServerOAuth(_ session: ServerOAuthSession, callback: String) async throws {
        switch session.sourceKind {
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: session.sourceID)
            try await client.finishOAuth(session, callback: callback)
        case .codexLB:
            let client = try codexLBClient(forID: session.sourceID)
            try await client.finishOAuth(session, callback: callback)
        case .sub2api, .direct, .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
            break
        }
        await refresh(forceQuotas: true)
    }

    // MARK: - Refresh Pipeline

    private func hasExpiredQuotaWindow(for sourceKind: PoolSourceKind, now: Date) -> Bool {
        if let last = lastExpiredResetRefresh, now.timeIntervalSince(last) < 120 { return false }
        return accounts.contains { acct in
            guard acct.sourceKind == sourceKind, !acct.disabled, !acct.requiresLogin,
                  let q = quotas[acct.id] else { return false }
            return q.windows.contains { w in
                guard let reset = w.reset, let rem = w.remaining else { return false }
                return reset <= now && rem < 99.9
            }
        }
    }

    /// Coalesces refresh requests into one drain task. Callers that arrive while a refresh runs queue
    /// their request and wait for the same task, which keeps looping until nothing is pending.
    /// The previous design re-awaited an already finished task and recursed into itself on the main
    /// actor without ever yielding, which pinned the CPU and grew memory without bound (100+ GB).
    func refresh(forceQuotas: Bool = false, usagePeriod: UsagePeriod? = nil) async {
        pendingRefreshForceQuotas = (pendingRefreshForceQuotas ?? false) || forceQuotas
        if let usagePeriod { pendingRefreshUsagePeriod = usagePeriod }
        if refreshTask == nil {
            refreshTask = Task { @MainActor in
                while let force = self.pendingRefreshForceQuotas {
                    self.pendingRefreshForceQuotas = nil
                    if let explicitPeriod = self.pendingRefreshUsagePeriod {
                        self.activeRefreshUsagePeriod = explicitPeriod
                        self.pendingRefreshUsagePeriod = nil
                    }
                    let period = self.activeRefreshUsagePeriod ?? self.preferences.period
                    await self.performRefresh(forceQuotas: force, usagePeriod: period)
                }
                self.activeRefreshUsagePeriod = nil
                // Cleared on the main actor right after the last pending check, so a new caller
                // never sees a finished task here.
                self.refreshTask = nil
            }
        }
        if let task = refreshTask { await task.value }
    }

    /// Timer ticks are disposable. Queuing one during every slow refresh would keep the
    /// drain running forever, including all callers awaiting a manual refresh.
    func refreshIfIdle() async {
        guard refreshTask == nil else { return }
        await refresh()
    }

    private func performRefresh(forceQuotas: Bool, usagePeriod period: UsagePeriod) async {
        guard !watchSettingsChanged else { return }
        refreshing = true
        defer { refreshing = false }

        let now = Date()
        let directResetExpired = hasExpiredQuotaWindow(for: .direct, now: now)
        let cpaResetExpired = hasExpiredQuotaWindow(for: .easyCLIProxyAPI, now: now)
        if directResetExpired || cpaResetExpired {
            lastExpiredResetRefresh = now
        }
        let needDirectQuotas = forceQuotas || directResetExpired || lastDirectQuotaFetch == nil || now.timeIntervalSince(lastDirectQuotaFetch!) >= 300
        let needCPAQuotas = forceQuotas || cpaResetExpired || lastCPAQuotaFetch == nil || now.timeIntervalSince(lastCPAQuotaFetch!) >= 300

        var mergedAccounts: [PoolAccount] = []
        var mergedQuotas = quotas
        var mergedErrors = quotaErrors
        var mergedUsage: [String: AccountUsage] = [:]
        var overviews: [UsageOverview] = []
        var usagePending = false
        var healthMap: [String: SourceHealth] = [:]
        func keepUsage(of accounts: [PoolAccount]) {
            for account in accounts where runtimeUsagePeriod == period {
                if let usage = accountUsage[account.id] { mergedUsage[account.id] = usage }
            }
        }

        // 1. Direct Accounts & 2. Server Sources in parallel
        let directSnapshot = directAccounts
        let enabledServers = serverSources.filter(\.enabled)
        let waitForUsage = mode == .cliUsage
        let readAt = quotas.compactMapValues(\.readAt)

        enum ServerResult: Sendable {
            case success(PoolServerSourceConfig, ServerSourceSnapshot)
            case totp(PoolServerSourceConfig)
            case failure(PoolServerSourceConfig, String, Bool)
        }

        // Launch Direct quota fetch concurrently with Server fetches
        let service = self.directService
        let directTask: Task<[(String, Result<(AccountQuota, String?, String?), Error>)], Never> = Task {
            guard !directSnapshot.isEmpty, needDirectQuotas else { return [] }
            var fetched: [(String, Result<(AccountQuota, String?, String?), Error>)] = []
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
                for await item in group { fetched.append(item) }
            }
            return fetched
        }

        // Prepare server clients on MainActor, then fetch all servers concurrently
        enum ServerJob {
            case cpa(PoolServerSourceConfig, EasyCLIProxyAPIClient)
            case codexLB(PoolServerSourceConfig, CodexLBClient)
            case sub2api(PoolServerSourceConfig, Sub2APIClient)
            case gateway(PoolServerSourceConfig)
            case failed(PoolServerSourceConfig, String)
        }
        let serverJobs: [ServerJob] = enabledServers.compactMap { server in
            do {
                switch server.kind {
                case .easyCLIProxyAPI:
                    return .cpa(server, try cpaClient(for: server))
                case .codexLB:
                    return .codexLB(server, try codexLBClient(for: server))
                case .sub2api:
                    return .sub2api(server, try sub2apiClient(for: server))
                case .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
                    return .gateway(server)
                case .direct:
                    return nil
                }
            } catch {
                return .failed(server, error.localizedDescription)
            }
        }

        let serverResults: [ServerResult] = await withTaskGroup(of: ServerResult.self) { group in
            for job in serverJobs {
                group.addTask {
                    switch job {
                    case .cpa(let server, let client):
                        do {
                            let snap = try await client.fetchSnapshot(period: period, includeQuotas: needCPAQuotas, waitForUsage: waitForUsage, since: readAt)
                            return .success(server, snap)
                        } catch {
                            return .failure(server, error.localizedDescription, isLocalNetworkBlockedError(error))
                        }
                    case .codexLB(let server, let client):
                        do {
                            let snap = try await client.fetchSnapshot(period: period)
                            return .success(server, snap)
                        } catch SourceError.totpRequired {
                            return .totp(server)
                        } catch {
                            return .failure(server, error.localizedDescription, isLocalNetworkBlockedError(error))
                        }
                    case .sub2api(let server, let client):
                        do {
                            let snap = try await client.fetchSnapshot(period: period)
                            return .success(server, snap)
                        } catch {
                            return .failure(server, error.localizedDescription, isLocalNetworkBlockedError(error))
                        }
                    case .gateway(let server):
                        do {
                            let key = server.kind.requiresGatewayKey
                                ? PoolBarKeychain.readActiveOnly(account: serverPasswordKey(kind: server.kind, id: server.id)) : nil
                            let snap = try await GatewaySourceClient(config: server, key: key).fetchSnapshot(period: period)
                            return .success(server, snap)
                        } catch {
                            return .failure(server, error.localizedDescription, isLocalNetworkBlockedError(error))
                        }
                    case .failed(let server, let msg):
                        return .failure(server, msg, false)
                    }
                }
            }
            var out: [ServerResult] = []
            for await r in group { out.append(r) }
            return out
        }

        let fetchedDirect = await directTask.value
        guard !watchSettingsChanged else { return }

        // The app and each command write the same file. An answer that another process asked for later stays.
        // A time in the future comes from a wrong clock and says nothing.
        func askedLater(_ quota: AccountQuota?, than time: Date) -> Bool {
            quota?.readAt.map { $0 > time && $0 <= Date() } ?? false
        }
        if let shared = Self.loadRuntimeCache() {
            for (id, quota) in shared.quotas {
                guard let known = mergedQuotas[id]?.readAt, askedLater(quota, than: known) else { continue }
                mergedQuotas[id] = quota
                if shared.quotaErrors.contains(id) {
                    mergedErrors.insert(id)
                } else {
                    mergedErrors.remove(id)
                    expiredDirectIDs.remove(String(id.dropFirst("direct:".count)))
                }
            }
        }

        // Re-read live directAccounts & enabled serverSources so concurrent deletes/edits are never resurrected.
        let liveDirectIDs = Set(directAccounts.map(\.id))

        if !directAccounts.isEmpty {
            var directOKCount = 0
            var directAnswered = false
            var directLastErr: String? = nil

            if needDirectQuotas {
                for (recID, result) in fetchedDirect {
                    guard liveDirectIDs.contains(recID) else { continue }
                    let fullID = "direct:\(recID)"
                    if askedLater(mergedQuotas[fullID], than: now) {
                        directAnswered = true
                        continue
                    }
                    switch result {
                    case .success(let (quota, orgID, updatedEmail)):
                        mergedQuotas[fullID] = quota
                        mergedQuotas[fullID]?.readAt = now
                        mergedErrors.remove(fullID)
                        expiredDirectIDs.remove(recID)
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
                        switch err {
                        // A rate limit or a rejected session is still an answer, so the source stays online.
                        case DirectAuthError.http(429, _):
                            directAnswered = true
                        case DirectAuthError.authExpired, DirectAuthError.http(401, _):
                            directAnswered = true
                            expiredDirectIDs.insert(recID)
                            fallthrough
                        default:
                            directLastErr = err.localizedDescription
                        }
                    }
                }
                let activeDirectCount = directAccounts.filter { !$0.disabled }.count
                // Without any answer, the poll is retried on the next tick.
                if activeDirectCount == 0 || directOKCount > 0 || directAnswered {
                    lastDirectQuotaFetch = Date()
                }
            } else {
                let prevDirectHealth = sourceHealth["direct"]
                directOKCount = directAccounts.filter { !$0.disabled && !mergedErrors.contains("direct:\($0.id)") }.count
                directLastErr = prevDirectHealth?.error
                directAnswered = prevDirectHealth?.ok == true
            }

            for record in directAccounts {
                mergedAccounts.append(makeDirectPoolAccount(record, quotas: mergedQuotas))
            }
            let activeDirect = directAccounts.filter { !$0.disabled }.count
            healthMap["direct"] = SourceHealth(
                sourceID: "direct",
                name: "Direct",
                kind: .direct,
                ok: activeDirect == 0 || directOKCount > 0 || directAnswered || directLastErr == nil,
                summary: "Direct (\(directAccounts.count))",
                error: directLastErr
            )
        }

        let liveEnabledServers = serverSources.filter(\.enabled)
        if !liveEnabledServers.isEmpty {
            var cpaLiveFetched = false
            // Preserve configured server order and skip any servers deleted/disabled mid-refresh
            let orderedResults = liveEnabledServers.compactMap { srv in
                serverResults.first {
                    switch $0 {
                    case .success(let s, _), .totp(let s), .failure(let s, _, _):
                        return s == srv
                    }
                }
            }
            for result in orderedResults {
                switch result {
                case .success(let server, let snap):
                    if server.kind == .easyCLIProxyAPI && snap.liveQuotasFetched {
                        cpaLiveFetched = true
                    }
                    if server.kind == .codexLB && pendingTotpSource?.id == server.id {
                        pendingTotpSource = nil
                    }
                    mergedAccounts.append(contentsOf: snap.accounts)
                    for (id, q) in snap.quotas {
                        if askedLater(mergedQuotas[id], than: q.readAt ?? .distantPast) { continue }
                        if !server.kind.isReadOnlyGateway, q.leavesOldLimits(of: mergedQuotas[id]) {
                            mergedErrors.insert(id)
                        } else {
                            mergedErrors.remove(id)
                        }
                        mergedQuotas[id] = server.kind.isReadOnlyGateway ? q
                            : q.mergingMetadata(from: mergedQuotas[id], partial: snap.partialQuotaIDs.contains(id))
                    }
                    for failedID in snap.failedQuotaIDs {
                        mergedErrors.insert(failedID)
                    }
                    if snap.usagePending {
                        usagePending = true
                        keepUsage(of: snap.accounts)
                    }
                    for (id, u) in snap.usageByAccount { mergedUsage[id] = u }
                    if let ov = snap.overview { overviews.append(ov) }
                    healthMap[server.id] = SourceHealth(
                        sourceID: server.id, name: server.name, kind: server.kind,
                        ok: true, summary: snap.statusSummary, error: nil,
                        gatewayEndpoint: server.kind.isReadOnlyGateway ? server.baseURL : nil,
                        gatewayUsage: snap.gatewayUsage
                    )
                case .totp(let server):
                    pendingTotpSource = server
                    let existing = accounts.filter { $0.sourceID == server.id }
                    mergedAccounts.append(contentsOf: existing)
                    keepUsage(of: existing)
                    healthMap[server.id] = SourceHealth(
                        sourceID: server.id, name: server.name, kind: server.kind,
                        ok: false, summary: server.name, error: "2FA TOTP code required"
                    )
                case .failure(let server, let msg, let localNetworkBlocked):
                    if localNetworkBlocked && !retriedLaunchLocalNetwork {
                        // The first LAN request after launch can be refused while macOS evaluates the
                        // Local Network grant; retry shortly instead of showing an error for 30 s.
                        retriedLaunchLocalNetwork = true
                        Task { try? await Task.sleep(for: .seconds(2)); await self.refresh(forceQuotas: true) }
                    }
                    if localNetworkBlocked { let urls = serverSources.map(\.baseURL); DispatchQueue.main.async { triggerLocalNetworkPermissionPrompt(servers: urls) } }
                    let existing = accounts.filter { $0.sourceID == server.id }
                    mergedAccounts.append(contentsOf: existing)
                    keepUsage(of: existing)
                    healthMap[server.id] = SourceHealth(
                        sourceID: server.id, name: server.name, kind: server.kind,
                        ok: false, summary: server.name, error: msg, localNetworkBlocked: localNetworkBlocked
                    )
                }
            }
            if needCPAQuotas && cpaLiveFetched {
                lastCPAQuotaFetch = Date()
            }
        }

        // Prune stale quotas & errors for removed accounts/sources
        let activeAccountIDs = Set(mergedAccounts.map(\.id))
        let completedAt = Date()
        mergedQuotas = mergedQuotas.filter { activeAccountIDs.contains($0.key) }
            .mapValues { $0.currentCredits(at: completedAt) }
        mergedErrors = mergedErrors.intersection(activeAccountIDs)

        accounts = mergedAccounts
        if quotas != mergedQuotas {
            quotas = mergedQuotas
            Self.saveQuotaCache(mergedQuotas)
        }
        quotaErrors = mergedErrors
        // Publish the period with its data, after the last suspension point. Background
        // incident/scan completions can persist the previous snapshot while we wait.
        let keepsUsage = usagePending && runtimeUsagePeriod == period && !overviewIsLocalCLI && (overview != nil || !accountUsage.isEmpty)
        runtimeUsagePeriod = period
        accountUsage = mergedUsage
        if keepsUsage {
            // Until the server has counted, the totals of the last refresh say more than none, or than those of this Mac alone.
        } else if let serverOverview = UsageOverview.merge(overviews) {
            overview = serverOverview
            overviewIsLocalCLI = false
        } else if preferences.localUsageScan {
            let localOverview = cachedLocalOverviewPeriod == period ? cachedLocalOverview : nil
            overview = localOverview
            overviewIsLocalCLI = localOverview != nil
            scheduleLocalUsageScan(period: period, force: forceQuotas)
        } else {
            overview = nil
            overviewIsLocalCLI = false
        }

        if preferences.providerStatusAlerts {
            let activeProviders = Set(mergedAccounts.map(\.providerKind))
            if activeProviders.isEmpty {
                providerIncidents = [:]
            } else {
                scheduleStatusCheck(for: activeProviders, force: forceQuotas)
            }
        } else {
            providerIncidents = [:]
        }

        sourceHealth = healthMap
        fetchedAt = Date()
        if !keepsUsage { usageFetchedAt = fetchedAt }
        persistRuntimeCache(supplement: false)
    }

    private func persistRuntimeCache(supplement: Bool) {
        guard !watchSettingsChanged else { return }
        let cache = PoolBarRuntimeCache(
            fetchedAt: fetchedAt,
            usagePeriodRaw: runtimeUsagePeriod.rawValue,
            accounts: accounts,
            quotas: quotas,
            quotaErrors: quotaErrors,
            accountUsage: accountUsage,
            overview: overview,
            overviewIsLocalCLI: overviewIsLocalCLI,
            sourceHealth: sourceHealth,
            providerIncidents: Dictionary(uniqueKeysWithValues: providerIncidents.map { ($0.key.rawIdentifier, $0.value) }),
            usageFetchedAt: usageFetchedAt
        )
        cache.save(to: Self.runtimeCacheURL, supplement: supplement)
    }

    private func scheduleStatusCheck(for activeProviders: Set<ProviderKind>, force: Bool) {
        guard statusMonitorTask == nil else { return }
        let providersChanged = !activeProviders.isSubset(of: lastStatusProviders)
        let needsStatusCheck = force
            || providersChanged
            || lastStatusFetch == nil
            || Date().timeIntervalSince(lastStatusFetch!) >= 300
        guard needsStatusCheck else { return }
        let monitor = self.statusMonitor
        statusMonitorTask = Task { [weak self] in
            let results = await monitor.fetchStatusResults(for: activeProviders)
            guard let self else { return }
            self.statusMonitorTask = nil
            guard self.preferences.providerStatusAlerts else { return }
            let liveProviders = Set(self.accounts.map(\.providerKind))
            self.providerIncidents = ProviderStatusMonitor.incidents(after: results, known: self.providerIncidents)
                .filter { liveProviders.contains($0.key) }
            self.persistRuntimeCache(supplement: true)
            self.lastStatusProviders = activeProviders
            if results.isEmpty || results.values.contains(where: { $0 != .failed }) {
                self.lastStatusFetch = Date()
            }
        }
    }

    /// Waits for an in-flight local usage scan so a short-lived CLI process records its result
    /// instead of exiting with an empty overview.
    func waitForLocalUsageScan() async {
        while let task = localUsageScanTask {
            await task.value
        }
    }

    private func scheduleLocalUsageScan(period: UsagePeriod, force: Bool) {
        guard localUsageScanTask == nil else { return }
        if !force, let last = lastLocalUsageScan, last.period == period, Date().timeIntervalSince(last.date) < 60 { return }
        localUsageScanTask = Task { [weak self] in
            let scanned = await LocalUsageScanner.scan(period: period)
            guard let self else { return }
            self.localUsageScanTask = nil
            self.cachedLocalOverview = scanned
            self.cachedLocalOverviewPeriod = period
            self.lastLocalUsageScan = (period, Date())
            guard self.preferences.localUsageScan else { return }
            guard self.runtimeUsagePeriod == period else {
                self.scheduleLocalUsageScan(period: self.runtimeUsagePeriod, force: true)
                return
            }
            if self.overview == nil || self.overviewIsLocalCLI {
                self.overview = scanned
                self.overviewIsLocalCLI = scanned != nil
                self.persistRuntimeCache(supplement: true)
            }
        }
    }

    private func rebuildDirectAccountsSnapshot() {
        let nonDirect = accounts.filter { $0.sourceKind != .direct }
        let direct = directAccounts.map { makeDirectPoolAccount($0) }
        accounts = direct + nonDirect
    }

    private func makeDirectPoolAccount(_ record: DirectAccountRecord, quotas: [String: AccountQuota]? = nil) -> PoolAccount {
        let fullID = "direct:\(record.id)"
        let requiresLogin = expiredDirectIDs.contains(record.id) || directService.loadTokens(for: record.id) == nil
        let state: PoolAccountState = record.disabled ? .paused
            : requiresLogin ? .reauthRequired
            : .available
        let canSignIn: Bool
        switch record.provider {
        case .gemini, .qwen, .other: canSignIn = false
        default: canSignIn = true
        }
        let caps = PoolAccountCapabilities(
            canPauseResume: true,
            canCycleRouting: false,
            canEditPriority: false,
            canEditNote: true,
            canResetCooldown: false,
            canRefreshToken: [.claude, .codex, .kimi, .grok].contains(record.provider),
            canReauth: canSignIn,
            canRemove: true,
            canToggleWarmup: false,
            dashboardURL: nil
        )
        let authMethod = inferDirectAuthMethod(for: record)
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
            detailSubtitle: (record.note?.isEmpty == false ? record.note! : "Direct \(authMethod)"),
            note: record.note,
            disabled: record.disabled,
            requiresLogin: requiresLogin,
            inCooldown: false,
            cooldownCount: 0,
            state: state,
            plan: (quotas ?? self.quotas)[fullID]?.plan ?? record.cachedPlan,
            priority: nil,
            routingPolicy: nil,
            securityWorkAuthorized: false,
            limitWarmupEnabled: nil,
            quotaPlugin: nil,
            runtimeRequests: nil,
            authMethod: authMethod,
            capabilities: caps
        )
    }

    // MARK: - Unified Account Mutations (with Optimistic UI)

    private func applyOptimisticUpdate(accountID: String, _ transform: (PoolAccount) -> PoolAccount) {
        if let idx = accounts.firstIndex(where: { $0.id == accountID }) {
            accounts[idx] = transform(accounts[idx])
        }
    }

    private func restoreAccount(_ previous: PoolAccount?) {
        guard let previous, let idx = accounts.firstIndex(where: { $0.id == previous.id }) else { return }
        accounts[idx] = previous
    }

    func togglePause(_ account: PoolAccount) async throws {
        guard mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .status
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        let nextDisabled = !account.disabled
        let previousAccount = accounts.first(where: { $0.id == account.id })
        applyOptimisticUpdate(accountID: account.id) { acct in
            acct.updating(disabled: nextDisabled, state: nextDisabled ? .paused : .available)
        }

        do {
            switch account.sourceKind {
            case .direct:
                if let idx = directAccounts.firstIndex(where: { $0.id == account.rawAccountID }) {
                    directAccounts[idx].disabled = nextDisabled
                    rebuildDirectAccountsSnapshot()
                    if !nextDisabled { await refresh(forceQuotas: true) }
                }
            case .easyCLIProxyAPI:
                let client = try cpaClient(forID: account.sourceID)
                try await client.modifyCredential(for: account, path: "/credentials/status", fields: ["disabled": nextDisabled])
                await refresh(forceQuotas: !nextDisabled)
            case .codexLB:
                let client = try codexLBClient(forID: account.sourceID)
                try await client.pauseOrReactivate(account, pause: nextDisabled)
                await refresh(forceQuotas: false)
            case .sub2api:
                let client = try sub2apiClient(forID: account.sourceID)
                try await client.setSchedulable(account, schedulable: !nextDisabled)
                await refresh(forceQuotas: !nextDisabled)
            case .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
                throw SourceError.invalidResponse("Read-only source.")
            }
        } catch {
            restoreAccount(previousAccount)
            throw error
        }
    }

    func cycleRouting(_ account: PoolAccount) async throws {
        switch account.sourceKind {
        case .easyCLIProxyAPI:
            try await setPriority(account, priority: nextRoutingPriority(after: account.priority))
        case .codexLB:
            try await setRoutingPolicy(account, policy: nextCodexLBRoutingPolicy(after: account.routingPolicy))
        case .direct, .sub2api, .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
            break
        }
    }

    func setRoutingPolicy(_ account: PoolAccount, policy: String) async throws {
        guard account.sourceKind == .codexLB, mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .routing
        defer { mutatingAccounts.removeValue(forKey: account.id) }
        let previousAccount = accounts.first(where: { $0.id == account.id })
        applyOptimisticUpdate(accountID: account.id) { $0.updating(routingPolicy: .some(policy)) }
        do {
            let client = try codexLBClient(forID: account.sourceID)
            try await client.updateRoutingPolicy(account, policy: policy)
            await refresh(forceQuotas: false)
        } catch {
            restoreAccount(previousAccount)
            throw error
        }
    }

    func setPriority(_ account: PoolAccount, priority: Int) async throws {
        guard account.sourceKind == .easyCLIProxyAPI, mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .routing
        defer { mutatingAccounts.removeValue(forKey: account.id) }
        let previousAccount = accounts.first(where: { $0.id == account.id })
        applyOptimisticUpdate(accountID: account.id) { $0.updating(priority: .some(priority)) }
        do {
            let client = try cpaClient(forID: account.sourceID)
            try await client.modifyCredential(for: account, path: "/credentials/fields", fields: ["priority": priority])
            await refresh(forceQuotas: false)
        } catch {
            restoreAccount(previousAccount)
            throw error
        }
    }

    func editNote(_ account: PoolAccount, value: String) async throws {
        guard !account.sourceKind.isReadOnlyGateway else { throw SourceError.invalidResponse("Read-only source.") }
        guard mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .note
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote: String? = trimmed.isEmpty ? nil : trimmed
        let previousAccount = accounts.first(where: { $0.id == account.id })
        applyOptimisticUpdate(accountID: account.id) { acct in
            let fallbackSub = acct.sourceKind == .direct
                ? "Direct \(acct.authMethod ?? "OAuth")"
                : acct.rawAccountID
            return acct.updating(note: .some(normalizedNote), detailSubtitle: normalizedNote ?? fallbackSub)
        }
        do {
            switch account.sourceKind {
            case .direct:
                if let idx = directAccounts.firstIndex(where: { $0.id == account.rawAccountID }) {
                    directAccounts[idx].note = normalizedNote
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
            case .sub2api, .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
                break
            }
        } catch {
            restoreAccount(previousAccount)
            throw error
        }
    }

    func resetCooldown(_ account: PoolAccount) async throws {
        guard account.sourceKind == .easyCLIProxyAPI || account.sourceKind == .sub2api, mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .cooldown
        defer { mutatingAccounts.removeValue(forKey: account.id) }
        let previousAccount = accounts.first(where: { $0.id == account.id })
        applyOptimisticUpdate(accountID: account.id) {
            $0.updating(inCooldown: false, cooldownCount: 0, state: $0.disabled ? .paused : .available)
        }
        do {
            if account.sourceKind == .sub2api {
                try await sub2apiClient(forID: account.sourceID).resetCooldown(for: account)
            } else {
                try await cpaClient(forID: account.sourceID).resetCooldown(for: account)
            }
            await refresh(forceQuotas: false)
        } catch {
            restoreAccount(previousAccount)
            throw error
        }
    }

    func refreshToken(_ account: PoolAccount) async throws {
        guard mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .refresh
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        switch account.sourceKind {
        case .direct:
            guard let rec = directAccounts.first(where: { $0.id == account.rawAccountID }) else { return }
            // The local tool renews an imported session, so a valid one is not an error.
            _ = try await directService.validTokens(for: rec, forceRefresh: rec.importSource == nil)
            await refresh(forceQuotas: true)
        case .easyCLIProxyAPI:
            let client = try cpaClient(forID: account.sourceID)
            try await client.refreshToken(for: account)
            await refresh(forceQuotas: true)
        case .codexLB, .sub2api, .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
            break
        }
    }

    func toggleWarmup(_ account: PoolAccount) async throws {
        guard account.sourceKind == .codexLB, mutatingAccounts[account.id] == nil else { return }
        mutatingAccounts[account.id] = .status
        defer { mutatingAccounts.removeValue(forKey: account.id) }
        let nextWarmup = !(account.limitWarmupEnabled ?? false)
        let previousAccount = accounts.first(where: { $0.id == account.id })
        applyOptimisticUpdate(accountID: account.id) { $0.updating(limitWarmupEnabled: .some(nextWarmup)) }
        do {
            let client = try codexLBClient(forID: account.sourceID)
            try await client.setLimitWarmup(account, enabled: nextWarmup)
            await refresh(forceQuotas: false)
        } catch {
            restoreAccount(previousAccount)
            throw error
        }
    }

    /// One codex-lb account as the server has it now, without the extra requests that limits and credits need.
    func liveCodexLBAccount(_ account: PoolAccount) async throws -> PoolAccount {
        guard account.sourceKind == .codexLB else {
            throw SourceError.invalidResponse("Only codex-lb accounts can be paused or resumed.")
        }
        let snapshot = try await codexLBClient(forID: account.sourceID).fetchSnapshot(period: runtimeUsagePeriod, probeResetCredits: false)
        guard let current = snapshot.accounts.first(where: { $0.id == account.id }) else {
            throw SourceError.invalidResponse("The account is no longer on \(account.sourceName).")
        }
        return current
    }

    /// Sets a codex-lb account to the state the caller names. Unlike `togglePause`, this never flips it.
    func setCodexLBPaused(_ account: PoolAccount, paused: Bool) async throws {
        guard account.sourceKind == .codexLB else {
            throw SourceError.invalidResponse("Only codex-lb accounts can be paused or resumed.")
        }
        guard account.capabilities.canPauseResume else {
            throw SourceError.invalidResponse("PoolBar is signed in to \(account.sourceName) as a guest, and only an admin can pause or resume accounts there.")
        }
        let client = try codexLBClient(forID: account.sourceID)
        try await client.pauseOrReactivate(account, pause: paused)
    }

    /// The account as its source has it now, with limits that were read for this call. The cached ones never come back from here.
    /// codex-lb is the exception: it only has the numbers that it read last.
    func liveQuota(for account: PoolAccount) async throws -> (account: PoolAccount, quota: AccountQuota) {
        switch account.sourceKind {
        case .direct:
            guard let record = directAccounts.first(where: { $0.id == account.rawAccountID }) else { throw DirectAuthError.missingTokens }
            let quota = try await directService.fetchQuota(for: record).quota
            expiredDirectIDs.remove(record.id)
            return (makeDirectPoolAccount(record), quota)
        case .easyCLIProxyAPI:
            return try await cpaClient(forID: account.sourceID).liveQuota(accountID: account.id)
        case .codexLB:
            let snapshot = try await codexLBClient(forID: account.sourceID).fetchSnapshot(period: runtimeUsagePeriod, creditsOnlyFor: account.id)
            guard let current = snapshot.accounts.first(where: { $0.id == account.id }), let quota = snapshot.quotas[account.id] else {
                throw SourceError.invalidResponse("The account is no longer on \(account.sourceName).")
            }
            return (current, quota)
        case .sub2api, .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
            throw SourceError.invalidResponse("This source does not support reset credits.")
        }
    }

    func consumeQuotaReset(_ account: PoolAccount, option: QuotaResetOption, requestID: String) async throws -> String {
        guard mutatingAccounts[account.id] == nil else {
            throw SourceError.invalidResponse("Another action is already in progress.")
        }
        mutatingAccounts[account.id] = .resetCredit
        defer { mutatingAccounts.removeValue(forKey: account.id) }

        do {
            let result = try await sendQuotaReset(account, option: option, requestID: requestID)
            await refresh(forceQuotas: true)
            return result
        } catch let error as ResetCreditNotUsed {
            // The credit was offered from old numbers.
            await refresh(forceQuotas: true)
            throw error
        }
    }

    /// Sends the request once and leaves the refresh to the caller. Throws `ResetCreditNotUsed` only when no credit was used for sure.
    func sendQuotaReset(_ account: PoolAccount, option: QuotaResetOption, requestID: String) async throws -> String {
        // With these answers a request was turned down. After 408 and 409 an earlier one can still be at work.
        func turnedDown(_ status: Int) -> Bool { (400..<500).contains(status) && status != 408 && status != 409 }
        do {
            switch account.sourceKind {
            case .direct:
                guard let rec = directAccounts.first(where: { $0.id == account.rawAccountID }) else {
                    throw DirectAuthError.missingTokens
                }
                return try await directService.consumeResetCredit(for: rec, option: option, requestID: requestID)
            case .easyCLIProxyAPI:
                let client = try cpaClient(forID: account.sourceID)
                return try await client.consumeQuotaReset(for: account, option: option, requestID: requestID)
            case .codexLB:
                let client = try codexLBClient(forID: account.sourceID)
                return try await client.consumeResetCredit(account, redeemRequestID: requestID)
            case .sub2api, .ccSwitch, .nineRouter, .omniRoute, .liteLLM, .openCodex:
                throw SourceError.invalidResponse("This source does not support reset credits.")
            }
        } catch DirectAuthError.http(let status, let message) where turnedDown(status), SourceError.server(let status, let message) where turnedDown(status) {
            throw ResetCreditNotUsed(errorDescription: "This request used no credit. HTTP \(status): \(message)")
        }
    }

    // MARK: - Client Cache

    private func cpaClient(for config: PoolServerSourceConfig) throws -> EasyCLIProxyAPIClient {
        if let existing = cpaClients[config.id] { return existing }
        let created = try EasyCLIProxyAPIClient(config: config, sessionConfiguration: serverSession())
        if mode != .cliUsage {
            created.setUsageStatsUpdatedHandler { [weak self] in
                Task { @MainActor in await self?.refresh(forceQuotas: false) }
            }
        }
        cpaClients[config.id] = created
        return created
    }

    private func cpaClient(forID id: String) throws -> EasyCLIProxyAPIClient {
        guard let config = serverSources.first(where: { $0.id == id && $0.kind == .easyCLIProxyAPI }) else {
            throw SourceError.invalidResponse("EasyCLIProxyAPI source not found.")
        }
        return try cpaClient(for: config)
    }

    private func sub2apiClient(for config: PoolServerSourceConfig) throws -> Sub2APIClient {
        if let existing = sub2apiClients[config.id] { return existing }
        let created = try Sub2APIClient(config: config)
        sub2apiClients[config.id] = created
        return created
    }

    private func sub2apiClient(forID id: String) throws -> Sub2APIClient {
        guard let config = serverSources.first(where: { $0.id == id && $0.kind == .sub2api }) else {
            throw SourceError.invalidResponse("Sub2API server not found.")
        }
        return try sub2apiClient(for: config)
    }

    private func codexLBClient(for config: PoolServerSourceConfig) throws -> CodexLBClient {
        if let existing = codexLBClients[config.id] { return existing }
        let created = try CodexLBClient(config: config, sessionConfiguration: serverSession())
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
