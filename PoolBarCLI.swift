import Darwin
import Foundation

// MARK: - Command Line Interface (quota/account access for users and agents; `pause`, `resume`, and `reset` change something)

private enum PoolBarCLICommand: String, CaseIterable {
    case status
    case accounts
    case usage
    case refresh
    case health
    case watch
    case reset
    case pause
    case resume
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
    var account: String?
    var credit: String?
    var yes = false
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
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message), .refused(let message): return message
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

    init(_ window: QuotaWindow, now: Date = Date()) {
        label = window.label
        remainingPercent = window.remaining
        resetAt = window.reset
        durationSeconds = window.duration
        paceText = window.pace(now: now)?.text
    }
}

private struct CLIResetOption: Codable {
    /// The name that `reset --credit` takes.
    let credit: String
    let buttonTitle: String
    let remainingCount: Int
    let expiresAt: Date?

    init(_ option: QuotaResetOption) {
        credit = option.shortTitle.replacingOccurrences(of: "Reset ", with: "").lowercased()
        buttonTitle = option.buttonTitle
        remainingCount = option.remainingCount
        expiresAt = option.expiresAt
    }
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

private enum CLIResetResult: String, Codable {
    case preview
    case used
    /// The provider answered that this request used no credit.
    case notUsed = "not_used"
    /// No request was sent.
    case refused
    /// The request was sent, and nobody knows what it did.
    case unknown
}

private struct CLIResetAccount: Codable {
    let id: String
    let name: String
    let provider: String
    let sourceName: String
}

private struct CLIResetPayload: Codable {
    let schemaVersion: Int
    let generatedAt: Date
    let result: CLIResetResult
    let message: String
    let account: CLIResetAccount?
    /// The credit, and the limit that decides whether it may be used. After a request these numbers are old, so they are left out.
    let resetOption: CLIResetOption?
    let limit: CLIQuotaWindow?
}

private enum CLIPauseResult: String, Codable {
    case preview
    case changed
    case unchanged
    /// No request was sent.
    case refused
    /// The request was sent, and it failed.
    case failed
    /// The request was sent, but the server did not show the wanted state when read again.
    case unverified
}

private struct CLIPausePayload: Codable {
    let schemaVersion: Int
    let generatedAt: Date
    let action: String
    let result: CLIPauseResult
    let message: String
    let account: CLIResetAccount?
    let wasPaused: Bool?
    let paused: Bool
    let verified: Bool?
}

/// `poolbar reset` asks for a credit of one account at most once an hour. A provider can show old numbers for a while, and an
/// answer can get lost, so a repeated command could use a second credit. The file holds the time of the last request.
private struct ResetRequestLog {
    private static let pause: TimeInterval = 3_600
    private let url: URL

    init(accountID: String) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        url = support.appendingPathComponent("PoolBar/reset-requests/\(shortSHA256Hex(accountID, length: 32))")
    }

    /// Throws while the last request is too recent.
    func check() throws {
        guard let text = try? String(contentsOf: url, encoding: .utf8), let last = TimeInterval(text) else { return }
        let age = Date().timeIntervalSince1970 - last
        // A negative age: the clock was set back.
        guard abs(age) < Self.pause else { return }
        throw PoolBarCLIError.refused("`poolbar reset` asks for a credit of the same account only once an hour, so that a repeated command cannot use a second one. The last request was \(shortDuration(max(0, age))) ago.")
    }

    /// Writes the time down before `send` runs. Meanwhile no other run can send a request for this account.
    @MainActor
    func once(_ send: @MainActor () async throws -> String) async throws -> String {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = open(url.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard file >= 0 else {
            throw PoolBarCLIError.refused(errno == EWOULDBLOCK ? "Another `poolbar reset` is waiting for its answer for this account."
                : "PoolBar cannot write \(url.path), so it cannot keep a repeated command from using a second credit.")
        }
        defer { close(file) }
        try check()
        let time = Data("\(Date().timeIntervalSince1970)".utf8)
        guard ftruncate(file, 0) == 0, time.withUnsafeBytes({ pwrite(file, $0.baseAddress, $0.count, 0) }) == time.count, fsync(file) == 0 else {
            throw PoolBarCLIError.refused("PoolBar cannot write \(url.path), so it cannot keep a repeated command from using a second credit.")
        }
        do {
            return try await send()
        } catch let error as ResetCreditNotUsed {
            ftruncate(file, 0)
            throw error
        }
    }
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
    static func run(arguments: [String], store: PoolBarStore? = nil) async -> Int32 {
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
            if options.cached && [.refresh, .watch, .reset, .pause, .resume].contains(options.command) {
                throw PoolBarCLIError.invalidArguments("\(options.command.rawValue) always contacts providers; --cached cannot be used with it.")
            }
            if ![1, 7, 30].contains(options.days) {
                throw PoolBarCLIError.invalidArguments("--days currently supports 1, 7, or 30.")
            }
            if !options.interval.isFinite || options.interval < 5 || options.interval >= Double(Int64.max) {
                throw PoolBarCLIError.invalidArguments("--interval must be a finite number of at least 5 seconds within the supported range.")
            }
            if options.command == .reset, options.account == nil {
                throw PoolBarCLIError.invalidArguments("reset needs --account with an id or a name from `poolbar status --json`.")
            }
            if options.command == .pause || options.command == .resume, options.account == nil {
                throw PoolBarCLIError.invalidArguments("\(options.command.rawValue) needs --account with an id or a name from `poolbar status --json`.")
            }
            if options.command != .reset, options.credit != nil {
                throw PoolBarCLIError.invalidArguments("--credit only works with reset.")
            }
            if ![.reset, .pause, .resume].contains(options.command), options.account != nil || options.yes {
                throw PoolBarCLIError.invalidArguments("--account and --yes only work with reset, pause, or resume.")
            }
            if options.command != .usage {
                options.days = 7
            }
            let controller = PoolBarCLIController(options: options, store: store)
            return await controller.run()
        } catch {
            writeStderr("poolbar: \(error.localizedDescription)\n\n\(helpText())\n")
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
            case "--account":
                options.account = try requiredValue(arg, index)
                index += 1
            case "--credit":
                options.credit = try requiredValue(arg, index).lowercased()
                index += 1
            case "--yes":
                options.yes = true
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
                // `--agent` asks for a link, so an edited or newer copy stays.
                let refresh = options.skillAgents.isEmpty || AgentSkillInstaller.report(home: home).universal != .installed
                try AgentSkillInstaller.install(targets: targets, home: home, refreshUniversal: refresh).forEach { print($0) }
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
        let command = AgentSkillInstaller.commandLink(home: home).map { "\(AgentSkillInstaller.displayPath($0, home: home))  installed" }
        print("Command      \(command ?? "~/.local/bin/poolbar  not installed (poolbar skill install --link-command)")")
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
        PoolBar CLI — AI quota and account-pool access (pause, resume, and reset change accounts)

        Usage:
          poolbar status [--json] [--provider codex] [--refresh|--cached]
          poolbar accounts [--json] [--provider claude] [--refresh|--cached]
          poolbar usage [--days 1|7|30] [--json] [--refresh|--cached]
          poolbar health [--json] [--cached]
          poolbar refresh [--json]
          poolbar watch [--interval 30] [--json] [--provider codex]
          poolbar reset --account <id or name> [--credit full|weekly|fable|5h|quota] [--json]
          poolbar reset --account <id> --credit <credit> --yes [--json]
          poolbar pause --account <id or name> [--provider codex] [--yes] [--json]
          poolbar resume --account <id or name> [--provider codex] [--yes] [--json]
          poolbar version

        `reset` uses one reset credit of an account, which cannot be undone. Without --yes it only shows
        what would happen, and the command for it. Each time it reads the limits of the account again. It
        refuses while the longest limit that the credit clears is less than \(Int(resetCreditMinimumUsed))% used, and it asks for a
        credit of the same account only once an hour. Nothing turns these checks off. Agents must have the
        user's clear yes for each credit before they add --yes.

        `pause` and `resume` set a codex-lb account to that state; they never toggle. Without --yes they
        only show what would change. A name that matches several accounts is refused; --provider helps.
        After a change they read the account from the server again and fail unless the server shows the
        wanted state. An account that already has that state succeeds without a request.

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

    init(options: PoolBarCLIOptions, store: PoolBarStore?) {
        switch options.command {
        case .usage, .refresh: self.store = store ?? PoolBarStore(mode: .cliUsage)
        case .watch: self.store = store ?? PoolBarStore(mode: .watch)
        default: self.store = store ?? PoolBarStore(mode: .cli)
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
        case .reset:
            return await runReset()
        case .pause:
            return await runPauseResume(paused: true)
        case .resume:
            return await runPauseResume(paused: false)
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
        var incidentsByProvider = store.providerIncidents.filter { activeProviders.contains($0.key) }
        if !options.cached {
            let results = await ProviderStatusMonitor().fetchStatusResults(for: activeProviders)
            incidentsByProvider = ProviderStatusMonitor.incidents(after: results, known: incidentsByProvider)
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

    private struct ResetPlan {
        var account: PoolAccount?
        var quota: AccountQuota?
        var option: QuotaResetOption?
        var limit: QuotaWindow?
    }

    private func runReset() async -> Int32 {
        var plan = ResetPlan()
        do {
            try await check(&plan)
        } catch {
            return finishReset(plan, .refused, error.localizedDescription)
        }
        guard let account = plan.account, let option = plan.option else { return 1 }
        guard options.yes else {
            let command = "poolbar reset --account \(shellWord(account.id)) --credit \(CLIResetOption(option).credit) --yes"
            return finishReset(plan, .preview, "Nothing was used. An agent must first show this to the user and get a clear yes.\nThis uses 1 credit, which cannot be undone:\n\(command)")
        }
        let code: Int32
        do {
            let message = try await ResetRequestLog(accountID: account.id).once {
                try await store.sendQuotaReset(account, option: option, requestID: UUID().uuidString)
            }
            code = finishReset(plan, .used, message)
        } catch let error as PoolBarCLIError {
            return finishReset(plan, .refused, error.localizedDescription)
        } catch let error as ResetCreditNotUsed {
            code = finishReset(plan, .notUsed, error.localizedDescription)
        } catch {
            code = finishReset(plan, .unknown, "\(error.localizedDescription)\nIt is not known whether the credit was used. Look at `poolbar status --refresh` before you try again.")
        }
        // The answer must not wait in the buffer for the new numbers.
        fflush(stdout)
        await store.refresh(forceQuotas: true, usagePeriod: store.runtimeUsagePeriod)
        return code
    }

    /// Fills in the plan step by step and throws the first reason against using a credit.
    private func check(_ plan: inout ResetPlan) async throws {
        let wanted = options.account ?? ""
        // Also the accounts that the lists hide as duplicates: a name must never pick one of two.
        let accounts = store.accounts.filter { options.provider == nil || $0.providerKind == options.provider }
        let named = accounts.filter { $0.displayName.lowercased() == wanted.lowercased() }
        let matches = accounts.first { $0.id == wanted }.map { [$0] } ?? named
        guard let found = matches.first else {
            throw PoolBarCLIError.refused("No account has the id or name \(wanted). `poolbar status --json` lists them.")
        }
        guard matches.count == 1 else {
            throw PoolBarCLIError.refused("Several accounts have the name \(wanted). Use one of these ids: \(matches.map(\.id).joined(separator: ", ")).")
        }
        plan.account = found
        guard !options.yes || (wanted == found.id && options.credit != nil) else {
            throw PoolBarCLIError.refused("--yes needs the id of the account and --credit. Run the command without --yes first: it shows what would happen, and the full command.")
        }
        try ResetRequestLog(accountID: found.id).check()
        let live: (account: PoolAccount, quota: AccountQuota)
        do {
            live = try await store.liveQuota(for: found)
        } catch {
            throw PoolBarCLIError.refused("PoolBar could not read the limits of \(found.displayName) now, and older numbers do not count here. \(error.localizedDescription)")
        }
        let account = live.account
        plan.account = account
        plan.quota = live.quota
        guard !account.disabled else { throw PoolBarCLIError.refused("\(account.displayName) is paused.") }
        guard !account.requiresLogin else { throw PoolBarCLIError.refused("\(account.displayName) needs a new sign-in first.") }
        guard account.sourceKind != .codexLB || account.capabilities.canPauseResume else {
            throw PoolBarCLIError.refused("PoolBar is signed in to \(account.sourceName) as a guest, and only an admin can use a credit there.")
        }
        let credits = live.quota.resetOptions
        guard !credits.isEmpty else {
            throw PoolBarCLIError.refused(live.quota.resetCredits == nil ? "The answer for \(account.displayName) says nothing about reset credits."
                : "\(account.displayName) has no reset credit that can be used now.")
        }
        let chosen = credits.filter { options.credit == nil || CLIResetOption($0).credit == options.credit }
        guard let option = chosen.first, chosen.count == 1 else {
            throw PoolBarCLIError.refused("Choose a credit of this account with --credit: \(credits.map { CLIResetOption($0).credit }.joined(separator: ", ")).")
        }
        plan.option = option
        plan.limit = resetCreditLimit(for: option, in: live.quota.windows)
        guard let limit = plan.limit, let left = limit.remaining, limit.assumed != true else {
            throw PoolBarCLIError.refused("The answer does not say how much is used of the longest limit that this credit clears.")
        }
        guard let reset = limit.reset else {
            throw PoolBarCLIError.refused("The answer does not say when \(limit.label) resets, so the numbers can be old.")
        }
        // codex-lb keeps its last numbers when it cannot ask Codex.
        guard reset > Date() else {
            throw PoolBarCLIError.refused("\(limit.label) has reset by itself since these numbers were read. Try again in a few minutes.")
        }
        guard 100 - left >= resetCreditMinimumUsed else {
            throw PoolBarCLIError.refused("\(limit.label) is \(usedText(left)) used, and it is the longest limit that this credit clears. `poolbar reset` works only from \(usedText(100 - resetCreditMinimumUsed)). Nothing turns this check off.")
        }
    }

    /// The text as one word of a shell command.
    private func shellWord(_ text: String) -> String {
        let plain = text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.:@/+".contains($0)) }
        return plain ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Rounded down, so that 98.99 % never reads as 99 %.
    private func usedText(_ remaining: Double) -> String {
        (100 - remaining).formatted(.number.precision(.fractionLength(0...2)).rounded(rule: .down).locale(Locale(identifier: "en_US"))) + "%"
    }

    private func finishReset(_ plan: ResetPlan, _ result: CLIResetResult, _ message: String) -> Int32 {
        let code: Int32 = result == .preview || result == .used ? 0 : 1
        let showNumbers = result == .preview || result == .refused
        let option = showNumbers ? plan.option : nil
        if options.json {
            printJSON(CLIResetPayload(
                schemaVersion: 1, generatedAt: Date(), result: result, message: message,
                account: plan.account.map { CLIResetAccount(id: $0.id, name: $0.displayName, provider: $0.providerKind.rawIdentifier, sourceName: $0.sourceName) },
                resetOption: option.map(CLIResetOption.init), limit: showNumbers ? plan.limit.map { CLIQuotaWindow($0) } : nil
            ), pretty: true)
            return code
        }
        if let account = plan.account {
            print([account.displayName, [account.providerKind.displayName, plan.quota?.plan ?? account.plan].compactMap { $0 }.joined(separator: " "), account.sourceName].joined(separator: " · "))
            for window in showNumbers ? plan.quota?.windows ?? [] : [] {
                let reset = window.reset.flatMap { $0 > Date() ? ", resets by itself in \(shortDuration($0.timeIntervalSinceNow))" : nil } ?? ""
                print("  \(window.label): \(window.remaining.map(usedText) ?? "unknown") used\(reset)")
            }
        }
        if let option {
            let expiry = option.expiresAt.map { ", the next one expires in \(shortDuration($0.timeIntervalSinceNow))" } ?? ""
            print("  Credit \(CLIResetOption(option).credit): \(option.remainingCount) available\(expiry). \(option.detailText).")
        }
        if code == 0 { print(message) } else { writeStderr("poolbar: \(message)\n") }
        return code
    }

    private struct PausePlan {
        var account: PoolAccount?
        var wasPaused: Bool?
    }

    private func runPauseResume(paused: Bool) async -> Int32 {
        let action = paused ? "pause" : "resume"
        var plan = PausePlan()
        do {
            let wanted = options.account ?? ""
            // Also the accounts that the lists hide as duplicates: a name must never pick one of two.
            let accounts = store.accounts.filter { options.provider == nil || $0.providerKind == options.provider }
            let named = accounts.filter { $0.displayName.lowercased() == wanted.lowercased() }
            let matches = accounts.first { $0.id == wanted }.map { [$0] } ?? named
            guard let found = matches.first else {
                let providerNote = options.provider.map { " for provider \($0.rawIdentifier)" } ?? ""
                throw PoolBarCLIError.refused("No account\(providerNote) has the id or name \(wanted). `poolbar status --json` lists them.")
            }
            guard matches.count == 1 else {
                throw PoolBarCLIError.refused("Several accounts have the name \(wanted). Use one of these ids: \(matches.map(\.id).joined(separator: ", ")).")
            }
            plan.account = found
            guard found.sourceKind == .codexLB else {
                throw PoolBarCLIError.refused("`poolbar pause` and `poolbar resume` change only codex-lb accounts. \(found.displayName) is on \(found.sourceName) (\(found.sourceKind.rawValue)).")
            }
            let live = try await livePauseAccount(found)
            plan.account = live
            plan.wasPaused = live.disabled
            // Set the wanted state, never toggle it. Already there is success without a request.
            if live.disabled == paused {
                let state = paused ? "paused" : "active"
                return finishPause(plan, action: action, paused: paused, result: .unchanged, verified: nil,
                                   message: "\(live.displayName) is already \(state). Nothing to change.")
            }
            guard live.capabilities.canPauseResume else {
                throw PoolBarCLIError.refused("PoolBar is signed in to \(live.sourceName) as a guest, and only an admin can pause or resume accounts there.")
            }
            guard options.yes else {
                let state = live.disabled ? "paused" : "active"
                let command = "poolbar \(action) --account \(shellWord(live.id)) --yes"
                return finishPause(plan, action: action, paused: paused, result: .preview, verified: nil,
                                   message: "Nothing was changed. \(live.displayName) is \(state); run this to \(action) it:\n\(command)")
            }
            do {
                try await store.setCodexLBPaused(live, paused: paused)
            } catch {
                return finishPause(plan, action: action, paused: paused, result: .failed, verified: nil,
                                   message: "PoolBar could not \(action) \(live.displayName): \(error.localizedDescription)")
            }
            // Read the state from the server again; the answer to the change is not proof of what it did.
            let verifiedAccount: PoolAccount
            do {
                verifiedAccount = try await store.liveCodexLBAccount(live)
            } catch {
                return finishPause(plan, action: action, paused: paused, result: .unverified, verified: false,
                                   message: "PoolBar sent a \(action) request for \(live.displayName), but could not read the account from \(live.sourceName) again: \(error.localizedDescription)")
            }
            guard verifiedAccount.disabled == paused else {
                let observed = verifiedAccount.disabled ? "paused" : "active"
                let target = paused ? "paused" : "active"
                return finishPause(plan, action: action, paused: paused, result: .unverified, verified: false,
                                   message: "PoolBar sent a \(action) request for \(live.displayName), but the server still shows it \(observed), not \(target).")
            }
            plan.account = verifiedAccount
            let done = paused ? "Paused" : "Resumed"
            let state = paused ? "paused" : "active"
            return finishPause(plan, action: action, paused: paused, result: .changed, verified: true,
                               message: "\(done) \(verifiedAccount.displayName). The server now shows it \(state).")
        } catch {
            return finishPause(plan, action: action, paused: paused, result: .refused, verified: nil, message: error.localizedDescription)
        }
    }

    private func livePauseAccount(_ found: PoolAccount) async throws -> PoolAccount {
        do {
            return try await store.liveCodexLBAccount(found)
        } catch {
            throw PoolBarCLIError.refused("PoolBar could not read \(found.displayName) from \(found.sourceName) now: \(error.localizedDescription)")
        }
    }

    private func finishPause(_ plan: PausePlan, action: String, paused: Bool, result: CLIPauseResult, verified: Bool?, message: String) -> Int32 {
        let code: Int32
        switch result {
        case .preview, .changed, .unchanged: code = 0
        case .refused, .failed, .unverified: code = 1
        }
        let account = plan.account.map {
            CLIResetAccount(id: $0.id, name: $0.displayName, provider: $0.providerKind.rawIdentifier, sourceName: $0.sourceName)
        }
        if options.json {
            printJSON(CLIPausePayload(
                schemaVersion: 1, generatedAt: Date(), action: action, result: result, message: message,
                account: account, wasPaused: plan.wasPaused, paused: paused, verified: verified
            ), pretty: true)
            return code
        }
        if let account = plan.account {
            let providerPlan = [account.providerKind.displayName, account.plan].compactMap { $0 }.joined(separator: " ")
            print([account.displayName, providerPlan, account.sourceName].joined(separator: " · "))
            if let was = plan.wasPaused, result == .preview || result == .changed || result == .unchanged {
                let current = was ? "paused" : "active"
                let target = paused ? "paused" : "active"
                if was == paused {
                    print("  already \(current) (\(action))")
                } else {
                    print("  \(current) → \(target) (\(action))")
                }
            }
        }
        if code == 0 { print(message) } else { writeStderr("poolbar: \(message)\n") }
        return code
    }

    private func filteredAccounts() -> [CLIAccount] {
        let now = Date()
        return store.visibleAccounts
            .filter { options.provider == nil || $0.providerKind == options.provider }
            .map { account in
                let quota = store.quotas[account.id]
                let windows = (quota?.windows ?? []).map { CLIQuotaWindow($0, now: now) }
                let resetOptions = (quota?.resetOptions ?? []).map(CLIResetOption.init)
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
        let fetchedAt = options.command == .usage ? store.usageFetchedAt : store.fetchedAt
        let hasCache = fetchedAt != .distantPast
        let age = hasCache ? max(0, Date().timeIntervalSince(fetchedAt)) : nil
        return CLICacheInfo(
            fetchedAt: hasCache ? fetchedAt : nil,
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
                : account.windows.map(formatWindow).joined(separator: "  ")
            lines.append("\(padded(providerPlan, 20)) \(padded(account.name, 30)) \(padded(account.sourceName, 16)) \(padded(account.state, 16)) \(quotas)\(account.quotaError ? "  (not updated)" : "")")
        }
        let sum = summary(for: accounts)
        lines.append("")
        let accountWord = sum.filteredAccounts == 1 ? "account" : "accounts"
        let providerWord = sum.providers == 1 ? "provider" : "providers"
        lines.append("\(sum.filteredAccounts) \(accountWord) · \(sum.providers) \(providerWord) · \(sum.lowQuotaAccounts) low quota\(ageText(cacheInfo(refreshed: refreshed)))")
        return lines.joined(separator: "\n")
    }

    private func ageText(_ cache: CLICacheInfo) -> String {
        cache.ageSeconds.map { " · cache \(shortDuration($0)) old" } ?? " · no cache"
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
        lines[0] += ageText(payload.cache)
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
