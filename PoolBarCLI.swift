import Darwin
import Foundation

// MARK: - Command Line Interface (read-only quota/account access for users and agents)

private enum PoolBarCLICommand: String, CaseIterable {
    case status
    case accounts
    case usage
    case refresh
    case health
    case watch
    case skill
    case help
    case version
}

private enum PoolBarSkillAction: String {
    case list
    case install
    case update
    case uninstall
    case show
}

private struct PoolBarCLIOptions {
    var command: PoolBarCLICommand = .help
    var json = false
    var provider: ProviderKind?
    var refresh = false
    var cached = false
    var days = 7
    var interval: TimeInterval = 30
    var skillAction: PoolBarSkillAction = .list
    var skillAgents: [String] = []
    var skillAllAgents = false
    var skillNoAgents = false
    var linkCommand = false

    var usagePeriod: UsagePeriod {
        switch days {
        case 1: return .day
        case 7: return .week
        case 30: return .month
        default: return .week
        }
    }
}

private enum PoolBarCLIError: LocalizedError {
    case invalidArguments(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message): return message
        }
    }
}

private struct CLICacheInfo: Codable {
    let fetchedAt: Date?
    let ageSeconds: TimeInterval?
    let stale: Bool
    let usagePeriod: String?
    let refreshed: Bool
}

private struct CLIQuotaWindow: Codable {
    let label: String
    let remainingPercent: Double?
    let resetAt: Date?
    let durationSeconds: TimeInterval?
    let paceText: String?
}

private struct CLIResetOption: Codable {
    let buttonTitle: String
    let remainingCount: Int
    let expiresAt: Date?
}

private struct CLIAccountUsage: Codable {
    let requests: Int
    let failures: Int
    let tokens: Int
}

private struct CLIAccount: Codable {
    let id: String
    let provider: String
    let providerName: String
    let sourceID: String
    let sourceKind: String
    let sourceName: String
    let name: String
    let subtitle: String
    let note: String?
    let plan: String?
    let state: String
    let authMethod: String?
    let disabled: Bool
    let requiresLogin: Bool
    let inCooldown: Bool
    let cooldownCount: Int
    let quotaError: Bool
    let routingPolicy: String?
    let routingLabel: String?
    let priority: Int?
    let windows: [CLIQuotaWindow]
    let balance: String?
    let resetCredits: Int?
    let creditExpiry: Date?
    let resetOptions: [CLIResetOption]
    let usage: CLIAccountUsage?
}

private struct CLISummary: Codable {
    let totalAccounts: Int
    let filteredAccounts: Int
    let activeAccounts: Int
    let providers: Int
    let lowQuotaAccounts: Int
    let attentionAccounts: Int
    let onlineSources: Int
    let totalSources: Int
}

private struct CLIStatusPayload: Codable {
    let schemaVersion: Int
    let generatedAt: Date
    let cache: CLICacheInfo
    let summary: CLISummary
    let accounts: [CLIAccount]
}

private struct CLISourceHealth: Codable {
    let id: String
    let name: String
    let kind: String
    let ok: Bool
    let summary: String
    let error: String?
    let localNetworkBlocked: Bool
}

private struct CLIIncident: Codable {
    let provider: String
    let providerName: String
    let severity: String
    let description: String
    let pageURL: URL
}

private struct CLIHealthPayload: Codable {
    let schemaVersion: Int
    let generatedAt: Date
    let cache: CLICacheInfo
    let sources: [CLISourceHealth]
    let incidents: [CLIIncident]
}

private struct CLIUsagePoint: Codable {
    let date: Date
    let tokens: Double
}

private struct CLIUsageOverview: Codable {
    let totalRequests: Int
    let successCount: Int?
    let failureCount: Int?
    let canceledCount: Int?
    let totalTokens: Int
    let estimatedCost: Double?
    let pricedRequests: Int?
    let errorRatePercent: Double?
    let timeline: [CLIUsagePoint]
}

private struct CLIAccountUsageEntry: Codable {
    let accountID: String
    let provider: String
    let name: String
    let requests: Int
    let failures: Int
    let tokens: Int
}

private struct CLIUsagePayload: Codable {
    let schemaVersion: Int
    let generatedAt: Date
    let cache: CLICacheInfo
    let period: String
    let periodMismatch: Bool
    let overview: CLIUsageOverview?
    let overviewIsLocalCLI: Bool?
    let accountUsage: [CLIAccountUsageEntry]
    let gatewayReports: [GatewayUsageReport]
}

enum PoolBarCLI {
    static func shouldHandle(arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        // The bundle launcher (Contents/Resources/poolbar) always means CLI, so a bare `poolbar`
        // or a typo prints help instead of starting a second menu bar instance.
        if environment["POOLBAR_CLI"] == "1" { return true }
        let args = Array(arguments.dropFirst())
        // Case-sensitive on purpose: the app binary is "PoolBar" (GUI launch with no arguments),
        // while the CLI symlink is "poolbar". Lowercasing would turn every GUI launch into the CLI help.
        let executableName = (arguments.first as NSString?)?.lastPathComponent ?? ""
        if args.isEmpty { return executableName == "poolbar" }
        let first = args[0].lowercased()
        if PoolBarCLICommand(rawValue: first) != nil { return true }
        return ["--help", "-h", "--version", "-v"].contains(first)
    }

    @MainActor
    static func run(arguments: [String]) async -> Int32 {
        // Keep the launcher marker from leaking into anything the CLI might spawn.
        unsetenv("POOLBAR_CLI")
        do {
            var options = try parse(arguments: Array(arguments.dropFirst()))
            if options.command == .help {
                print(helpText())
                return 0
            }
            if options.command == .version {
                print("PoolBar \(appVersion())")
                return 0
            }
            if options.command == .skill {
                return runSkill(options)
            }
            if options.cached && options.refresh {
                throw PoolBarCLIError.invalidArguments("--cached and --refresh cannot be used together.")
            }
            if options.cached && (options.command == .refresh || options.command == .watch) {
                throw PoolBarCLIError.invalidArguments("\(options.command.rawValue) always contacts providers; --cached cannot be used with it.")
            }
            if ![1, 7, 30].contains(options.days) {
                throw PoolBarCLIError.invalidArguments("--days currently supports 1, 7, or 30.")
            }
            if !options.interval.isFinite || options.interval < 5 || options.interval >= Double(Int64.max) {
                throw PoolBarCLIError.invalidArguments("--interval must be a finite number of at least 5 seconds within the supported range.")
            }
            if options.command != .usage {
                options.days = 7
            }
            let controller = PoolBarCLIController(options: options)
            return await controller.run()
        } catch {
            writeStderr("poolbar: \(error.localizedDescription)\n\n\(helpText())")
            return 2
        }
    }

    private static func parse(arguments: [String]) throws -> PoolBarCLIOptions {
        var options = PoolBarCLIOptions()
        var sawCommand = false
        var index = 0
        func requiredValue(_ flag: String, _ i: Int) throws -> String {
            guard i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") else {
                throw PoolBarCLIError.invalidArguments("\(flag) requires a value.")
            }
            return arguments[i + 1]
        }

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--help", "-h":
                options.command = .help
                sawCommand = true
            case "--version", "-v":
                options.command = .version
                sawCommand = true
            case "--json":
                options.json = true
            case "--cached":
                options.cached = true
            case "--refresh":
                options.refresh = true
            case "--provider":
                let value = try requiredValue(arg, index)
                options.provider = ProviderKind(rawProvider: value)
                index += 1
            case "--days":
                let value = try requiredValue(arg, index)
                guard let days = Int(value) else { throw PoolBarCLIError.invalidArguments("--days must be an integer.") }
                options.days = days
                index += 1
            case "--interval":
                let value = try requiredValue(arg, index)
                guard let interval = TimeInterval(value) else { throw PoolBarCLIError.invalidArguments("--interval must be a number of seconds.") }
                options.interval = interval
                index += 1
            case "--agent", "--agents":
                let value = try requiredValue(arg, index)
                options.skillAgents += value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                index += 1
            case "--all":
                options.skillAllAgents = true
            case "--universal-only":
                options.skillNoAgents = true
            case "--link-command":
                options.linkCommand = true
            default:
                if arg.hasPrefix("-") {
                    throw PoolBarCLIError.invalidArguments("Unknown option: \(arg)")
                }
                if sawCommand, options.command == .skill, let action = PoolBarSkillAction(rawValue: arg.lowercased()) {
                    options.skillAction = action
                    index += 1
                    continue
                }
                guard !sawCommand, let command = PoolBarCLICommand(rawValue: arg.lowercased()) else {
                    throw PoolBarCLIError.invalidArguments("Unknown or duplicate command: \(arg)")
                }
                options.command = command
                sawCommand = true
            }
            index += 1
        }
        return options
    }

    private static func runSkill(_ options: PoolBarCLIOptions) -> Int32 {
        let home = AgentSkillInstaller.defaultHome
        switch options.skillAction {
        case .show:
            guard let dir = AgentSkillInstaller.bundledSkillDirectory,
                  let text = try? String(contentsOf: dir.appendingPathComponent("SKILL.md"), encoding: .utf8) else {
                writeStderr("poolbar: \(AgentSkillError.bundledSkillMissing.localizedDescription)\n")
                return 1
            }
            print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
            return 0
        case .list:
            printSkillReport(home: home)
            return 0
        case .uninstall:
            guard !options.skillAgents.isEmpty else {
                AgentSkillInstaller.uninstall(home: home).forEach { print($0) }
                return 0
            }
            guard let targets = skillTargets(options.skillAgents) else { return 2 }
            for target in targets {
                let removed = AgentSkillInstaller.removeLink(for: target, home: home)
                print(removed ? "Unlinked \(target.name)" : "\(target.name) has no link to the PoolBar skill.")
            }
            return 0
        case .update:
            let report = AgentSkillInstaller.report(home: home)
            guard report.universal != .notInstalled || report.targets.contains(where: { $0.state == .installed || $0.state == .outdated }) else {
                print("The PoolBar skill is not installed. Install it with: poolbar skill install")
                return 0
            }
            do {
                let lines = try AgentSkillInstaller.updateInstalled(home: home)
                if lines.isEmpty {
                    let version = report.bundledVersion.map { " (v\($0))" } ?? ""
                    print("The PoolBar skill is up to date\(version).")
                } else {
                    lines.forEach { print($0) }
                }
                return 0
            } catch {
                writeStderr("poolbar: \(error.localizedDescription)\n")
                return 1
            }
        case .install:
            var targets: [AgentSkillTarget] = []
            if options.skillAllAgents {
                targets = AgentSkillInstaller.linkTargets
            } else if !options.skillAgents.isEmpty {
                guard let named = skillTargets(options.skillAgents) else { return 2 }
                targets = named
            } else if !options.skillNoAgents {
                targets = AgentSkillInstaller.linkTargets.filter { AgentSkillInstaller.isDetected($0, home: home) }
            }
            do {
                try AgentSkillInstaller.install(targets: targets, home: home).forEach { print($0) }
                if options.linkCommand {
                    let link = try AgentSkillInstaller.installCommandLink(home: home)
                    print("Linked command: \(AgentSkillInstaller.displayPath(link, home: home))")
                }
                return 0
            } catch {
                writeStderr("poolbar: \(error.localizedDescription)\n")
                return 1
            }
        }
    }

    /// The agents named with `--agent`, or nil after an unknown name.
    private static func skillTargets(_ ids: [String]) -> [AgentSkillTarget]? {
        var targets: [AgentSkillTarget] = []
        for id in ids {
            if AgentSkillInstaller.target(id: id) == nil, AgentSkillInstaller.isUniversalAgent(id: id) {
                print("\(id) reads ~/.agents/skills directly; no link needed.")
                continue
            }
            guard let target = AgentSkillInstaller.target(id: id) else {
                let known = AgentSkillInstaller.linkTargets.map(\.id).joined(separator: ", ")
                writeStderr("poolbar: unknown agent \"\(id)\". Known agents: \(known). Agents that read ~/.agents/skills need no flag.\n")
                return nil
            }
            if !targets.contains(target) { targets.append(target) }
        }
        return targets
    }

    private static func printSkillReport(home: URL) {
        func label(_ state: AgentSkillState) -> String {
            switch state {
            case .notInstalled: return "not installed"
            case .installed: return "installed"
            case .outdated: return "outdated (run: poolbar skill update)"
            case .foreign: return "blocked (a different \"poolbar\" folder is there)"
            }
        }
        let report = AgentSkillInstaller.report(home: home)
        let canonical = AgentSkillInstaller.displayPath(AgentSkillInstaller.canonicalDirectory(home: home), home: home)
        let installedVersion = report.installedVersion.map { " v\($0)" } ?? ""
        print("Universal    \(canonical)  \(label(report.universal))\(report.universal == .notInstalled ? "" : installedVersion)")
        print("             read by \(AgentSkillInstaller.universalAgentNames.joined(separator: ", "))")
        for status in report.targets {
            let path = AgentSkillInstaller.displayPath(AgentSkillInstaller.linkLocation(for: status.target, home: home), home: home)
            let id = status.target.id.padding(toLength: 12, withPad: " ", startingAt: 0)
            let found = status.detected ? "" : "  (agent not found)"
            print("\(id) \(path)  \(label(status.state))\(found)")
        }
        let command = AgentSkillInstaller.commandLinkInstalled(home: home) ? "installed" : "not installed (poolbar skill install --link-command)"
        print("Command      ~/.local/bin/poolbar  \(command)")
        let bundled = report.bundledVersion.map { "v\($0)" } ?? "unknown"
        let auto = AgentSkillInstaller.autoUpdateEnabled ? "on" : "off"
        print("This PoolBar ships skill \(bundled); automatic updates of an installed skill: \(auto)")
    }

    private static func appVersion() -> String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "dev"
    }

    private static func helpText() -> String {
        let appPath = Bundle.main.bundlePath
        return """
        PoolBar CLI — read-only AI quota and account-pool access

        Usage:
          poolbar status [--json] [--provider codex] [--refresh|--cached]
          poolbar accounts [--json] [--provider claude] [--refresh|--cached]
          poolbar usage [--days 1|7|30] [--json] [--refresh|--cached]
          poolbar health [--json] [--cached]
          poolbar refresh [--json]
          poolbar watch [--interval 30] [--json] [--provider codex]
          poolbar version

        Agent skill (teaches coding agents to read these commands):
          poolbar skill list
          poolbar skill install [--agent claude-code,hermes] [--all|--universal-only] [--link-command]
          poolbar skill update
          poolbar skill uninstall [--agent claude-code]
          poolbar skill show

        `skill install` writes ~/.agents/skills/poolbar (read by \(AgentSkillInstaller.universalAgentNames.joined(separator: ", ")))
        and links it into the agents you pick (\(AgentSkillInstaller.linkTargets.map(\.id).joined(separator: ", ")));
        without --agent it links every agent found on this Mac. --link-command also adds ~/.local/bin/poolbar.
        Folders match `npx skills add -g`, so either tool can manage the other's install.
        Nothing is installed until you run `skill install`. `skill update` refreshes an installed
        skill to the version in this PoolBar build without adding new agents; PoolBar also does
        this at launch unless it is turned off in Settings → Agents.

        Commands return cached PoolBar data quickly when available. Use --refresh to fetch
        live quotas before printing. JSON output never includes OAuth tokens, API keys,
        passwords, cookies, or other credential material.

        Install the poolbar command as a user-local symlink:
          mkdir -p ~/.local/bin
          ln -sf "\(appPath)/Contents/Resources/poolbar" ~/.local/bin/poolbar

        Make sure ~/.local/bin is on PATH.
        """
    }
}

@MainActor
private final class PoolBarCLIController {
    private var store: PoolBarStore
    private let options: PoolBarCLIOptions

    init(options: PoolBarCLIOptions) {
        switch options.command {
        case .usage, .refresh: store = PoolBarStore(mode: .cliUsage)
        case .watch: store = PoolBarStore(mode: .watch)
        default: store = PoolBarStore(mode: .cli)
        }
        self.options = options
    }

    func run() async -> Int32 {
        switch options.command {
        case .refresh:
            await store.refresh(forceQuotas: true, usagePeriod: store.runtimeUsagePeriod)
            await store.waitForLocalUsageScan()
            return outputStatus(refreshed: true)
        case .status:
            let refreshed = await prepareForRead()
            return outputStatus(refreshed: refreshed)
        case .accounts:
            let refreshed = await prepareForRead()
            return outputAccounts(refreshed: refreshed)
        case .usage:
            let refreshed = await prepareForRead(usagePeriod: options.usagePeriod)
            return outputUsage(refreshed: refreshed)
        case .health:
            let refreshed = await prepareForRead()
            return await outputHealth(refreshed: refreshed)
        case .watch:
            return await runWatch()
        case .help, .version, .skill:
            return 0
        }
    }

    private func prepareForRead(usagePeriod: UsagePeriod? = nil) async -> Bool {
        guard !options.cached else { return false }
        let noRuntimeCache = store.fetchedAt == .distantPast
        let missingUsage = usagePeriod != nil && (store.runtimeUsagePeriod != usagePeriod
            || (store.overview == nil && store.accountUsage.isEmpty && store.gatewayReports.isEmpty))
        let oldHealth = options.command == .health && cacheInfo(refreshed: false).stale
        guard options.refresh || noRuntimeCache || missingUsage || oldHealth else { return false }
        await store.refresh(forceQuotas: options.refresh, usagePeriod: usagePeriod ?? store.runtimeUsagePeriod)
        await store.waitForLocalUsageScan()
        return true
    }

    private func outputStatus(refreshed: Bool) -> Int32 {
        let accounts = filteredAccounts()
        let payload = CLIStatusPayload(
            schemaVersion: 1,
            generatedAt: Date(),
            cache: cacheInfo(refreshed: refreshed),
            summary: summary(for: accounts),
            accounts: accounts
        )
        if options.json {
            printJSON(payload, pretty: true)
        } else {
            print(renderStatus(accounts: accounts, refreshed: refreshed))
        }
        return 0
    }

    private func outputAccounts(refreshed: Bool) -> Int32 {
        // The account inventory intentionally uses the same schema as status; quota windows
        // are included because agent callers otherwise need a second command for routing decisions.
        outputStatus(refreshed: refreshed)
    }

    private func outputUsage(refreshed: Bool) -> Int32 {
        let accounts = filteredAccounts()
        var entries: [CLIAccountUsageEntry] = []
        for account in accounts {
            guard let usage = store.accountUsage[account.id] else { continue }
            entries.append(CLIAccountUsageEntry(
                accountID: account.id,
                provider: account.provider,
                name: account.name,
                requests: usage.requests,
                failures: usage.failures,
                tokens: usage.tokens
            ))
        }
        let periodMismatch = store.runtimeUsagePeriod != options.usagePeriod
        if periodMismatch { entries.removeAll() }
        // The overview and the gateway reports cover every provider.
        let hideTotals = periodMismatch || options.provider != nil
        let bucket = options.usagePeriod.bucketSeconds
        let overview = hideTotals ? nil : store.overview.map {
            CLIUsageOverview(
                totalRequests: $0.totalRequests,
                successCount: $0.reportsOutcomes ? $0.successCount : nil,
                failureCount: $0.reportsOutcomes ? $0.failureCount : nil,
                canceledCount: $0.reportsOutcomes ? $0.canceledCount : nil,
                totalTokens: $0.totalTokens,
                estimatedCost: $0.estimatedCost,
                pricedRequests: $0.pricedRequests,
                errorRatePercent: $0.reportsOutcomes ? $0.errorRate : nil,
                timeline: Dictionary($0.timeline.map { (($0.date.timeIntervalSince1970 / bucket).rounded(.down) * bucket, $0.tokens) }, uniquingKeysWith: +)
                    .sorted { $0.key < $1.key }
                    .map { CLIUsagePoint(date: Date(timeIntervalSince1970: $0.key), tokens: $0.value) }
            )
        }
        let payload = CLIUsagePayload(
            schemaVersion: 1,
            generatedAt: Date(),
            cache: cacheInfo(refreshed: refreshed),
            period: periodKey(options.usagePeriod),
            periodMismatch: periodMismatch,
            overview: overview,
            overviewIsLocalCLI: overview == nil ? nil : store.overviewIsLocalCLI,
            accountUsage: entries,
            gatewayReports: hideTotals ? [] : store.gatewayReports
        )
        if options.json {
            printJSON(payload, pretty: true)
        } else {
            print(renderUsage(payload))
        }
        return 0
    }

    private func outputHealth(refreshed: Bool) async -> Int32 {
        let accounts = filteredAccounts()
        let health = store.sourceHealth.values.sorted { lhs, rhs in
            if lhs.kind == .direct && rhs.kind != .direct { return true }
            if rhs.kind == .direct && lhs.kind != .direct { return false }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }.map {
            CLISourceHealth(
                id: $0.sourceID,
                name: $0.name,
                kind: $0.kind.rawValue,
                ok: $0.ok,
                summary: $0.summary,
                error: $0.error,
                localNetworkBlocked: $0.localNetworkBlocked
            )
        }

        let activeProviders = Set(accounts.map { ProviderKind(rawProvider: $0.provider) })
        let incidentsByProvider: [ProviderKind: ProviderIncident]
        if options.cached {
            incidentsByProvider = store.providerIncidents
        } else {
            incidentsByProvider = await ProviderStatusMonitor().fetchIncidents(for: activeProviders)
        }
        let incidents = incidentsByProvider.values.sorted { $0.provider.rawIdentifier < $1.provider.rawIdentifier }.map {
            CLIIncident(
                provider: $0.provider.rawIdentifier,
                providerName: $0.provider.displayName,
                severity: $0.severity.rawValue,
                description: $0.description,
                pageURL: $0.pageURL
            )
        }
        let payload = CLIHealthPayload(
            schemaVersion: 1,
            generatedAt: Date(),
            cache: cacheInfo(refreshed: refreshed),
            sources: health,
            incidents: incidents
        )
        if options.json {
            printJSON(payload, pretty: true)
        } else {
            print(renderHealth(payload))
        }
        return 0
    }

    private func runWatch() async -> Int32 {
        let tty = isatty(STDOUT_FILENO) == 1
        var first = true
        while !Task.isCancelled {
            // Keep the clients and their rate limits across ticks until Settings change.
            if store.watchSettingsChanged { store = PoolBarStore(mode: .watch) }
            await store.refresh()
            if store.watchSettingsChanged { continue }
            let accounts = filteredAccounts()
            if options.json {
                let payload = CLIStatusPayload(
                    schemaVersion: 1,
                    generatedAt: Date(),
                    cache: cacheInfo(refreshed: true),
                    summary: summary(for: accounts),
                    accounts: accounts
                )
                printJSON(payload, pretty: false)
            } else {
                if tty && !first { print("\u{1B}[2J\u{1B}[H", terminator: "") }
                print(renderStatus(accounts: accounts, refreshed: true))
            }
            fflush(stdout)
            first = false
            do { try await Task.sleep(for: .seconds(options.interval)) } catch { break }
        }
        return 0
    }

    private func filteredAccounts() -> [CLIAccount] {
        let now = Date()
        return store.visibleAccounts
            .filter { options.provider == nil || $0.providerKind == options.provider }
            .map { account in
                let quota = store.quotas[account.id]
                let windows = (quota?.windows ?? []).map { window in
                    CLIQuotaWindow(
                        label: window.label,
                        remainingPercent: window.remaining,
                        resetAt: window.reset,
                        durationSeconds: window.duration,
                        paceText: window.pace(now: now)?.text
                    )
                }
                let resetOptions = (quota?.resetOptions ?? []).map {
                    CLIResetOption(buttonTitle: $0.buttonTitle, remainingCount: $0.remainingCount, expiresAt: $0.expiresAt)
                }
                let usage = store.accountUsage[account.id].map {
                    CLIAccountUsage(requests: $0.requests, failures: $0.failures, tokens: $0.tokens)
                }
                return CLIAccount(
                    id: account.id,
                    provider: account.providerKind.rawIdentifier,
                    providerName: account.providerKind.displayName,
                    sourceID: account.sourceID,
                    sourceKind: account.sourceKind.rawValue,
                    sourceName: account.sourceName,
                    name: account.displayName,
                    subtitle: account.detailSubtitle,
                    note: account.note,
                    plan: quota?.plan ?? account.plan,
                    state: stateName(account.state),
                    authMethod: account.authMethod,
                    disabled: account.disabled,
                    requiresLogin: account.requiresLogin,
                    inCooldown: account.inCooldown,
                    cooldownCount: account.cooldownCount,
                    quotaError: store.quotaErrors.contains(account.id) || store.sourceHealth[account.sourceID]?.ok == false,
                    routingPolicy: account.routingPolicy,
                    routingLabel: account.routingPresentation?.label,
                    priority: account.priority,
                    windows: windows,
                    balance: quota?.balance,
                    resetCredits: quota?.resetCredits,
                    creditExpiry: quota?.creditExpiry,
                    resetOptions: resetOptions,
                    usage: usage
                )
            }
    }

    private func summary(for accounts: [CLIAccount]) -> CLISummary {
        let visible = store.visibleAccounts
        let selected = visible.filter { options.provider == nil || $0.providerKind == options.provider }
        let active = selected.filter { $0.isActive(sourceHealth: store.sourceHealth) }.count
        let low = accounts.filter { account in
            account.windows.contains { $0.label != "Extra usage" && ($0.remainingPercent ?? 100) < 30 } || account.state == "quota_exceeded"
        }.count
        let attention = selected.filter { store.needsAttention($0) }.count
        return CLISummary(
            totalAccounts: visible.count,
            filteredAccounts: accounts.count,
            activeAccounts: active,
            providers: Set(accounts.map(\.provider)).count,
            lowQuotaAccounts: low,
            attentionAccounts: attention,
            onlineSources: store.sourceHealth.values.filter(\.ok).count,
            totalSources: store.sourceHealth.count
        )
    }

    private func cacheInfo(refreshed: Bool) -> CLICacheInfo {
        let hasCache = store.fetchedAt != .distantPast
        let age = hasCache ? max(0, Date().timeIntervalSince(store.fetchedAt)) : nil
        return CLICacheInfo(
            fetchedAt: hasCache ? store.fetchedAt : nil,
            ageSeconds: age,
            stale: age.map { $0 > 300 } ?? true,
            usagePeriod: periodKey(store.runtimeUsagePeriod),
            refreshed: refreshed
        )
    }

    private func stateName(_ state: PoolAccountState) -> String {
        switch state {
        case .available: return "available"
        case .cooling: return "cooling"
        case .quotaExceeded: return "quota_exceeded"
        case .paused: return "paused"
        case .reauthRequired: return "reauth_required"
        case .unavailable: return "unavailable"
        case .unknown: return "unknown"
        }
    }

    private func periodKey(_ period: UsagePeriod) -> String {
        switch period {
        case .day: return "24h"
        case .week: return "7d"
        case .month: return "30d"
        }
    }

    private func shortWindowLabel(_ label: String) -> String {
        let lower = label.lowercased()
        if lower == "weekly" { return "7d" }
        if lower == "monthly" { return "30d" }
        if lower == "fable / mythos" { return "F" }
        return label
    }

    private func formatWindow(_ window: CLIQuotaWindow) -> String {
        let percent = window.remainingPercent.map { "\(Int($0.rounded()))%" } ?? "-"
        return "\(shortWindowLabel(window.label)) \(percent)"
    }

    private func padded(_ value: String, _ width: Int) -> String {
        if value.count >= width {
            return String(value.prefix(max(1, width - 1))) + "…"
        }
        return value + String(repeating: " ", count: width - value.count)
    }

    private func renderStatus(accounts: [CLIAccount], refreshed: Bool) -> String {
        guard !accounts.isEmpty else {
            return options.provider == nil
                ? "No PoolBar accounts configured."
                : "No PoolBar accounts match provider \(options.provider!.rawIdentifier)."
        }
        var lines = [
            "\(padded("PROVIDER / PLAN", 20)) \(padded("ACCOUNT", 30)) \(padded("SOURCE", 16)) \(padded("STATE", 16)) QUOTAS"
        ]
        for account in accounts {
            let providerPlan = [account.providerName, account.plan].compactMap { $0 }.joined(separator: " ")
            let quotas = account.windows.isEmpty
                ? (account.balance ?? "-")
                : account.windows.prefix(4).map(formatWindow).joined(separator: "  ")
            lines.append("\(padded(providerPlan, 20)) \(padded(account.name, 30)) \(padded(account.sourceName, 16)) \(padded(account.state, 16)) \(quotas)\(account.quotaError ? "  (not updated)" : "")")
        }
        let sum = summary(for: accounts)
        let age = cacheInfo(refreshed: refreshed).ageSeconds.map { " · cache \(shortDuration($0)) old" } ?? " · no cache"
        lines.append("")
        let accountWord = sum.filteredAccounts == 1 ? "account" : "accounts"
        let providerWord = sum.providers == 1 ? "provider" : "providers"
        lines.append("\(sum.filteredAccounts) \(accountWord) · \(sum.providers) \(providerWord) · \(sum.lowQuotaAccounts) low quota\(age)")
        return lines.joined(separator: "\n")
    }

    private func renderUsage(_ payload: CLIUsagePayload) -> String {
        if payload.periodMismatch {
            return "No cached usage data for \(payload.period). The current cache covers \(periodKey(store.runtimeUsagePeriod)). Run without --cached or pass --refresh."
        }
        var lines: [String] = []
        if let overview = payload.overview {
            let origin = payload.overviewIsLocalCLI == true ? " (Local CLI)" : ""
            lines.append("Usage \(payload.period)\(origin): \(overview.totalRequests.formatted()) requests · \(overview.totalTokens.formatted()) tokens")
            if let rate = overview.errorRatePercent {
                lines[0] += " · \(String(format: "%.1f", rate))% errors"
            }
            if let cost = overview.estimatedCost {
                lines[0] += " · $\(String(format: "%.2f", cost))"
            }
        } else if !payload.gatewayReports.isEmpty {
            lines.append("Gateway reports")
        } else if !payload.accountUsage.isEmpty {
            lines.append("Usage \(payload.period) · account totals only")
        } else {
            if let provider = options.provider { return "No account usage for \(provider.displayName) in \(payload.period)." }
            return "No usage data available for \(payload.period). Connect a server or enable local usage scanning."
        }
        if !payload.accountUsage.isEmpty {
            lines.append("")
            lines.append("\(padded("ACCOUNT", 30)) \(padded("PROVIDER", 12)) REQUESTS  TOKENS  FAILURES")
            for entry in payload.accountUsage.sorted(by: { $0.tokens > $1.tokens }).prefix(12) {
                lines.append("\(padded(entry.name, 30)) \(padded(entry.provider, 12)) \(entry.requests.formatted())  \(entry.tokens.formatted())  \(entry.failures.formatted())")
            }
        }
        func metrics(_ value: GatewayUsageReport.Metrics) -> String {
            var fields: [String] = []
            if let count = value.requests { fields.append("\(count.formatted()) requests") }
            fields.append("\(value.tokens.formatted()) tokens")
            if let failures = value.failures { fields.append("\(failures.formatted()) failures") }
            if let cost = value.costUSD { fields.append(String(format: "$%.4f", cost)) }
            return fields.joined(separator: " · ")
        }
        for report in payload.gatewayReports {
            lines.append("\n\(report.name) [\(report.kind.displayName)] · \(report.scope)")
            lines.append("  Total · \(metrics(report.total))")
            for group in GatewayUsageReport.Dimension.allCases {
                let rows = report.rows.filter { $0.dimension == group }
                for row in rows.prefix(12) {
                    lines.append("  \(group.rawValue) · \(row.label) · \(metrics(row.metrics))")
                }
                if rows.count > 12 { lines.append("  … \(rows.count - 12) more · see --json") }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func renderHealth(_ payload: CLIHealthPayload) -> String {
        var lines: [String] = []
        if payload.sources.isEmpty {
            lines.append("No cached source health. Run poolbar health without --cached to collect live source status.")
        } else {
            for source in payload.sources {
                let status = source.ok ? "ok" : "error"
                let detail = source.error.map { " — \($0)" } ?? ""
                lines.append("\(status)  \(source.name) [\(source.kind)]  \(source.summary)\(detail)")
            }
        }
        if !payload.incidents.isEmpty {
            if !lines.isEmpty { lines.append("") }
            for incident in payload.incidents {
                lines.append("incident  \(incident.providerName) [\(incident.severity)] \(incident.description)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func printJSON<T: Encodable>(_ value: T, pretty: Bool) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(value) else {
            writeStderr("poolbar: failed to encode JSON output")
            return
        }
        print(String(decoding: data, as: UTF8.self))
    }
}

private func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
}
