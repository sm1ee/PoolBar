import Foundation

// MARK: - Agent Skill installer (shared by Settings → Agents and `poolbar skill`)
//
// Layout matches `npx skills add -g` (vercel-labs/skills 1.10): the canonical copy lives in the
// universal ~/.agents/skills/poolbar. Agents that npx treats as reading it directly get no link;
// the others get a relative symlink in the same folder npx uses, so either tool can manage an
// install made by the other.
//
// Updates: SKILL.md carries `metadata.version` (an integer). Bump it whenever the skill text
// changes; an installed copy with a lower version is refreshed on app launch (unless turned off in
// Settings → Agents) or by `poolbar skill update`. Updates only touch copies that already exist —
// nothing is ever installed without an explicit install action.

struct AgentSkillTarget: Identifiable, Hashable {
    /// Stable identifier used by `poolbar skill install --agent <id>`.
    let id: String
    let name: String
    /// Skills folder, relative to the home directory.
    let skillsPath: String
    /// Folders whose presence means the agent is installed, relative to the home directory.
    let detectPaths: [String]

    init(id: String, name: String, skillsPath: String, detectPaths: [String]) {
        self.id = id
        self.name = name
        self.skillsPath = skillsPath
        self.detectPaths = detectPaths
    }

    init(id: String, name: String, skillsPath: String, detectPath: String) {
        self.init(id: id, name: name, skillsPath: skillsPath, detectPaths: [detectPath])
    }
}

enum AgentSkillState: Equatable {
    case notInstalled
    case installed
    case outdated
    /// Something named `poolbar` exists there but PoolBar did not put it there.
    case foreign
}

struct AgentSkillTargetStatus: Identifiable {
    let target: AgentSkillTarget
    let detected: Bool
    let state: AgentSkillState
    var id: String { target.id }
}

struct AgentSkillReport {
    let universal: AgentSkillState
    let targets: [AgentSkillTargetStatus]
    /// `metadata.version` of the universal copy, when it is installed and is PoolBar's skill.
    var installedVersion: Int? = nil
    /// `metadata.version` of the skill shipped in this PoolBar build.
    var bundledVersion: Int? = nil
}

enum AgentSkillError: LocalizedError {
    case bundledSkillMissing
    case foreignItem(String)

    var errorDescription: String? {
        switch self {
        case .bundledSkillMissing:
            return "The PoolBar skill is missing from the app bundle. Reinstall PoolBar."
        case .foreignItem(let path):
            return "\(path) already exists and was not installed by PoolBar. Remove it first."
        }
    }
}

enum AgentSkillInstaller {
    static let skillName = "poolbar"
    static let universalSkillsPath = ".agents/skills"
    static let skillsRepoSource = "sm1ee/PoolBar"
    /// `-g` installs for the user; without it `npx skills` installs into the current project folder.
    static let npxInstallCommand = "npx skills add \(skillsRepoSource) -g"
    static let autoUpdateDefaultsKey = "poolbar.skill.autoUpdate"

    /// Refresh an installed skill when PoolBar ships a newer one. On by default; it never installs.
    static var autoUpdateEnabled: Bool {
        get { UserDefaults.standard.object(forKey: autoUpdateDefaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoUpdateDefaultsKey) }
    }

    /// Agents that read ~/.agents/skills directly (npx skills `readsCanonicalGlobally`), for the UI and help.
    static let universalAgentNames = [
        "Codex", "Cursor", "OpenCode", "Gemini CLI", "GitHub Copilot", "Amp", "Cline", "Warp",
        "Pi", "Factory Droid", "Kilo Code", "Kimi Code CLI", "Zed", "OMP",
    ]
    /// `--agent` ids that need no link because the agent already reads ~/.agents/skills.
    static let universalAgentIDs: Set<String> = [
        "universal", "codex", "cursor", "opencode", "gemini-cli", "gemini", "github-copilot", "copilot", "amp",
        "cline", "warp", "pi", "droid", "factory", "kilo", "kilocode", "kimi-code-cli", "kimi", "zed", "omp",
    ]

    /// Agents with their own skills folder, so they get a symlink. Same folders as `npx skills add -g`
    /// (Hermes is not in npx skills and keeps its own folder).
    static let linkTargets: [AgentSkillTarget] = [
        AgentSkillTarget(id: "claude-code", name: "Claude Code", skillsPath: ".claude/skills", detectPath: ".claude"),
        AgentSkillTarget(id: "hermes", name: "Hermes", skillsPath: ".hermes/skills", detectPath: ".hermes"),
        AgentSkillTarget(id: "devin", name: "Devin", skillsPath: ".config/devin/skills", detectPath: ".config/devin"),
        AgentSkillTarget(id: "goose", name: "Goose", skillsPath: ".config/goose/skills", detectPath: ".config/goose"),
        AgentSkillTarget(id: "qwen-code", name: "Qwen Code", skillsPath: ".qwen/skills", detectPath: ".qwen"),
        AgentSkillTarget(id: "kiro-cli", name: "Kiro", skillsPath: ".kiro/skills", detectPath: ".kiro"),
        AgentSkillTarget(id: "zcode", name: "ZCode", skillsPath: ".zcode/skills", detectPath: ".zcode"),
    ]

    /// Folders PoolBar 0.7.0–0.7.2 linked into for agents that read ~/.agents/skills themselves
    /// (Pi, Factory Droid, Kilo Code). A second link there can show the skill twice, so they are removed.
    static let legacyLinkPaths = [".pi/agent/skills", ".factory/skills", ".kilocode/skills"]

    static func target(id: String) -> AgentSkillTarget? {
        let key = id.lowercased()
        let aliases = ["claude": "claude-code", "qwen": "qwen-code", "kiro": "kiro-cli"]
        let resolved = aliases[key] ?? key
        return linkTargets.first { $0.id == resolved }
    }

    static func isUniversalAgent(id: String) -> Bool {
        universalAgentIDs.contains(id.lowercased())
    }

    static var defaultHome: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// The skill folder shipped inside PoolBar.app (Contents/Resources/skills/poolbar).
    static var bundledSkillDirectory: URL? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let dir = resources.appendingPathComponent("skills/\(skillName)", isDirectory: true)
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("SKILL.md").path) ? dir : nil
    }

    static func canonicalDirectory(home: URL) -> URL {
        home.appendingPathComponent(universalSkillsPath, isDirectory: true).appendingPathComponent(skillName, isDirectory: true)
    }

    static func linkLocation(for target: AgentSkillTarget, home: URL) -> URL {
        home.appendingPathComponent(target.skillsPath, isDirectory: true).appendingPathComponent(skillName, isDirectory: true)
    }

    static func isDetected(_ target: AgentSkillTarget, home: URL) -> Bool {
        target.detectPaths.contains { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    private static func legacyLocation(_ skillsPath: String, home: URL) -> URL {
        home.appendingPathComponent(skillsPath, isDirectory: true).appendingPathComponent(skillName, isDirectory: true)
    }

    /// `url` with symlinked parent folders resolved: ~/.claude or ~/.claude/skills can be a symlink.
    private static func realLocation(_ url: URL) -> URL {
        url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent, isDirectory: true)
    }

    /// True when `location` is a symlink that resolves to the universal copy.
    private static func linksToCanonical(_ location: URL, home: URL) -> Bool {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: location.path) else { return false }
        let resolved = URL(fileURLWithPath: destination, relativeTo: realLocation(location).deletingLastPathComponent()).standardizedFileURL
        return realLocation(resolved).path == realLocation(canonicalDirectory(home: home)).path
    }

    /// Removes the links PoolBar made in folders it no longer uses (see `legacyLinkPaths`).
    /// Only symlinks that point at the universal copy are touched.
    @discardableResult
    static func migrateLegacyLinks(home: URL = defaultHome) -> [String] {
        legacyLinkPaths.compactMap { path in
            let location = legacyLocation(path, home: home)
            guard linksToCanonical(location, home: home), (try? FileManager.default.removeItem(at: location)) != nil else { return nil }
            return "Removed old link \(displayPath(location, home: home))"
        }
    }

    // MARK: Status

    static func report(home: URL = defaultHome, bundled: URL? = bundledSkillDirectory) -> AgentSkillReport {
        let canonical = canonicalDirectory(home: home)
        let shipped = bundled.flatMap(skillText(in:))
        let universal = copyState(at: canonical, shipped: shipped)
        let targets = linkTargets.map { target in
            AgentSkillTargetStatus(
                target: target,
                detected: isDetected(target, home: home),
                state: linkState(at: linkLocation(for: target, home: home), home: home, universal: universal, shipped: shipped)
            )
        }
        let installedText = skillText(in: canonical).flatMap { isPoolBarSkill($0) ? $0 : nil }
        return AgentSkillReport(
            universal: universal,
            targets: targets,
            installedVersion: installedText.flatMap(skillVersion),
            bundledVersion: shipped.flatMap(skillVersion)
        )
    }

    /// State of a real skill folder (the universal copy, or an agent folder holding a copy).
    private static func copyState(at directory: URL, shipped: String?) -> AgentSkillState {
        guard itemExists(at: directory) else { return .notInstalled }
        guard let installed = skillText(in: directory), isPoolBarSkill(installed) else { return .foreign }
        guard let shipped else { return .installed }
        return freshness(installed: installed, shipped: shipped)
    }

    /// Outdated only when the shipped skill has a higher `metadata.version`. A copy with the same or
    /// a newer version (local edits, or a newer skill from `npx skills`) is left as it is.
    static func freshness(installed: String, shipped: String) -> AgentSkillState {
        if installed == shipped { return .installed }
        return (skillVersion(installed) ?? 0) < (skillVersion(shipped) ?? 0) ? .outdated : .installed
    }

    private static func linkState(at location: URL, home: URL, universal: AgentSkillState, shipped: String?) -> AgentSkillState {
        guard itemExists(at: location) else { return .notInstalled }
        if isSymlink(location) {
            guard linksToCanonical(location, home: home) else {
                return isManagedSkillDirectory(location) ? copyState(at: location, shipped: shipped) : .foreign
            }
            return universal == .foreign ? .notInstalled : universal
        }
        return copyState(at: location, shipped: shipped)
    }

    // MARK: Install / uninstall

    /// Installs or updates the universal copy, then links each requested agent folder to it.
    @discardableResult
    static func install(
        targets: [AgentSkillTarget],
        home: URL = defaultHome,
        bundled: URL? = bundledSkillDirectory,
        refreshUniversal: Bool = true
    ) throws -> [String] {
        guard let bundled else { throw AgentSkillError.bundledSkillMissing }
        let fm = FileManager.default
        let canonical = canonicalDirectory(home: home)
        if fm.fileExists(atPath: canonical.path), !isManagedSkillDirectory(canonical) {
            throw AgentSkillError.foreignItem(displayPath(canonical, home: home))
        }
        // Preflight every link so a foreign folder stops the install before anything changes.
        for target in targets {
            let location = linkLocation(for: target, home: home)
            if fm.fileExists(atPath: location.path), !isManagedSkillDirectory(location) {
                throw AgentSkillError.foreignItem(displayPath(location, home: home))
            }
        }

        var messages = migrateLegacyLinks(home: home)
        if refreshUniversal || !isManagedSkillDirectory(canonical) {
            try copyBundledSkill(bundled, to: canonical)
            messages.append("Installed \(displayPath(canonical, home: home))")
        }

        for target in targets {
            let location = linkLocation(for: target, home: home)
            let folder = location.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let realFolder = folder.resolvingSymlinksInPath(), realCanonical = realLocation(canonical)
            if realFolder.path == realCanonical.deletingLastPathComponent().path {
                messages.append("\(target.name) reads ~/\(universalSkillsPath) directly; no link needed.")
                continue
            }
            if itemExists(at: location) { try fm.removeItem(at: location) }
            try fm.createSymbolicLink(atPath: location.path, withDestinationPath: relativePath(from: realFolder, to: realCanonical))
            messages.append("Linked \(target.name): \(displayPath(location, home: home))")
        }
        return messages
    }

    /// Refreshes skill copies that already exist and are older than the bundled skill: the universal
    /// copy (agent symlinks follow it) and any agent folder holding a real PoolBar copy. A skill that
    /// is not installed stays not installed, and symlinked or foreign folders are never touched.
    @discardableResult
    static func updateInstalled(home: URL = defaultHome, bundled: URL? = bundledSkillDirectory) throws -> [String] {
        guard let bundled, let shipped = skillText(in: bundled) else { throw AgentSkillError.bundledSkillMissing }
        let version = skillVersion(shipped).map { " (v\($0))" } ?? ""
        var candidates = [canonicalDirectory(home: home)]
        candidates += linkTargets.map { linkLocation(for: $0, home: home) }
        var messages = migrateLegacyLinks(home: home)
        for directory in candidates where itemExists(at: directory) && !isSymlink(directory) {
            guard let installed = skillText(in: directory), isPoolBarSkill(installed),
                  freshness(installed: installed, shipped: shipped) == .outdated else { continue }
            try copyBundledSkill(bundled, to: directory)
            messages.append("Updated \(displayPath(directory, home: home))\(version)")
        }
        return messages
    }

    /// Copies the bundled skill into `destination`, replacing what is there in one step.
    private static func copyBundledSkill(_ bundled: URL, to destination: URL) throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(skillName).staging-\(UUID().uuidString)", isDirectory: true)
        defer { if itemExists(at: staging) { try? fm.removeItem(at: staging) } }
        try fm.copyItem(at: bundled, to: staging)
        if isSymlink(destination) { try fm.removeItem(at: destination) }
        if itemExists(at: destination) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    /// Removes one agent's link (or a PoolBar-managed copy) without touching the universal copy.
    @discardableResult
    static func removeLink(for target: AgentSkillTarget, home: URL = defaultHome) -> Bool {
        let fm = FileManager.default
        let location = linkLocation(for: target, home: home)
        guard itemExists(at: location), realLocation(location).path != realLocation(canonicalDirectory(home: home)).path,
              linksToCanonical(location, home: home) || isManagedSkillDirectory(location) else { return false }
        return (try? fm.removeItem(at: location)) != nil
    }

    /// Removes PoolBar's links and the universal copy. Anything PoolBar did not create is left alone.
    @discardableResult
    static func uninstall(home: URL = defaultHome) -> [String] {
        let fm = FileManager.default
        let canonical = canonicalDirectory(home: home)
        var messages: [String] = []
        let locations = linkTargets.map { linkLocation(for: $0, home: home) }
            + legacyLinkPaths.map { legacyLocation($0, home: home) }
        for location in locations {
            guard itemExists(at: location) else { continue }
            if linksToCanonical(location, home: home) || (!isSymlink(location) && isManagedSkillDirectory(location)) {
                if (try? fm.removeItem(at: location)) != nil { messages.append("Removed \(displayPath(location, home: home))") }
            }
        }
        if itemExists(at: canonical), isManagedSkillDirectory(canonical) {
            if (try? fm.removeItem(at: canonical)) != nil { messages.append("Removed \(displayPath(canonical, home: home))") }
        }
        if messages.isEmpty { messages.append("The PoolBar skill was not installed.") }
        return messages
    }

    // MARK: Command link

    static func commandLinkLocation(home: URL = defaultHome) -> URL {
        home.appendingPathComponent(".local/bin/poolbar")
    }

    /// The launcher inside the app bundle (Contents/Resources/poolbar).
    static var bundledLauncher: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("poolbar"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// The link that makes this app the `poolbar` command: the one that PoolBar makes, or the one from Homebrew.
    static func commandLink(home: URL = defaultHome, homebrew: [String] = ["/opt/homebrew/bin/poolbar", "/usr/local/bin/poolbar"], launcher: URL? = bundledLauncher) -> URL? {
        ([commandLinkLocation(home: home)] + homebrew.map(URL.init(fileURLWithPath:))).first { location in
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: location.path) else { return false }
            guard let launcher else { return true }
            return URL(fileURLWithPath: destination).standardizedFileURL.path == launcher.standardizedFileURL.path
        }
    }

    /// Points ~/.local/bin/poolbar at the bundle launcher. Refuses to replace a real file.
    @discardableResult
    static func installCommandLink(home: URL = defaultHome, launcher: URL? = bundledLauncher) throws -> URL {
        guard let launcher else { throw AgentSkillError.bundledSkillMissing }
        let fm = FileManager.default
        let location = commandLinkLocation(home: home)
        try fm.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        if itemExists(at: location) {
            guard isSymlink(location) else { throw AgentSkillError.foreignItem(displayPath(location, home: home)) }
            try fm.removeItem(at: location)
        }
        try fm.createSymbolicLink(atPath: location.path, withDestinationPath: launcher.path)
        return location
    }

    // MARK: Helpers

    /// Another author can use the name too. Each PoolBar skill says `author: PoolBar` under `metadata:`.
    static func isPoolBarSkill(_ text: String) -> Bool {
        guard text.hasPrefix("---") else { return false }
        let header = text.dropFirst(3).components(separatedBy: "\n---").first ?? ""
        let lines = header.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.contains("name: \(skillName)") && lines.contains("author: PoolBar")
    }

    /// Integer `version:` from the SKILL.md front matter (under `metadata:`), or nil.
    static func skillVersion(_ text: String) -> Int? {
        guard text.hasPrefix("---") else { return nil }
        let header = text.dropFirst(3).components(separatedBy: "\n---").first ?? ""
        for line in header.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("version:") else { continue }
            let value = trimmed.dropFirst("version:".count)
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
            return Int(value)
        }
        return nil
    }

    static func skillText(in directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent("SKILL.md"), encoding: .utf8)
    }

    private static func isManagedSkillDirectory(_ url: URL) -> Bool {
        guard let text = try? String(contentsOf: url.appendingPathComponent("SKILL.md"), encoding: .utf8) else { return false }
        return isPoolBarSkill(text)
    }

    /// True for files, folders, and symlinks (including dangling ones).
    private static func itemExists(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    static func relativePath(from folder: URL, to destination: URL) -> String {
        let from = folder.standardizedFileURL.pathComponents
        let to = destination.standardizedFileURL.pathComponents
        var common = 0
        while common < min(from.count, to.count), from[common] == to[common] { common += 1 }
        let ups = Array(repeating: "..", count: from.count - common)
        return (ups + to[common...]).joined(separator: "/")
    }

    static func displayPath(_ url: URL, home: URL) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        return path.hasPrefix(homePath + "/") ? "~" + path.dropFirst(homePath.count) : path
    }
}
