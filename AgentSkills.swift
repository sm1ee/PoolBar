import Foundation

// MARK: - Agent Skill installer (shared by Settings → Agents and `poolbar skill`)
//
// Layout matches the `npx skills` convention: the canonical copy lives in the universal
// ~/.agents/skills/poolbar (read directly by Codex, Cursor, OpenCode, Gemini CLI, GitHub Copilot,
// Amp, Cline, Warp, and OMP). Agents with their own skills folder get a relative symlink to it.

struct AgentSkillTarget: Identifiable, Hashable {
    /// Stable identifier used by `poolbar skill install --agent <id>`.
    let id: String
    let name: String
    /// Skills folder, relative to the home directory.
    let skillsPath: String
    /// Folder whose presence means the agent is installed, relative to the home directory.
    let detectPath: String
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

    /// Agents that read ~/.agents/skills directly, listed for the UI and help text.
    static let universalAgentNames = ["Codex", "Cursor", "OpenCode", "Gemini CLI", "GitHub Copilot", "Amp", "Cline", "Warp", "OMP"]

    /// Agents that only read their own skills folder, so they get a symlink.
    static let linkTargets: [AgentSkillTarget] = [
        AgentSkillTarget(id: "claude-code", name: "Claude Code", skillsPath: ".claude/skills", detectPath: ".claude"),
        AgentSkillTarget(id: "hermes", name: "Hermes", skillsPath: ".hermes/skills", detectPath: ".hermes"),
        AgentSkillTarget(id: "pi", name: "Pi", skillsPath: ".pi/agent/skills", detectPath: ".pi"),
        AgentSkillTarget(id: "devin", name: "Devin", skillsPath: ".config/devin/skills", detectPath: ".config/devin"),
        AgentSkillTarget(id: "droid", name: "Factory Droid", skillsPath: ".factory/skills", detectPath: ".factory"),
        AgentSkillTarget(id: "goose", name: "Goose", skillsPath: ".config/goose/skills", detectPath: ".config/goose"),
        AgentSkillTarget(id: "qwen-code", name: "Qwen Code", skillsPath: ".qwen/skills", detectPath: ".qwen"),
        AgentSkillTarget(id: "kiro-cli", name: "Kiro", skillsPath: ".kiro/skills", detectPath: ".kiro"),
        AgentSkillTarget(id: "kilo", name: "Kilo Code", skillsPath: ".kilocode/skills", detectPath: ".kilocode"),
        AgentSkillTarget(id: "zcode", name: "ZCode", skillsPath: ".zcode/skills", detectPath: ".zcode"),
    ]

    static func target(id: String) -> AgentSkillTarget? {
        let key = id.lowercased()
        let aliases = ["claude": "claude-code", "factory": "droid", "qwen": "qwen-code", "kiro": "kiro-cli", "kilocode": "kilo"]
        let resolved = aliases[key] ?? key
        return linkTargets.first { $0.id == resolved }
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
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: home.appendingPathComponent(target.detectPath).path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: Status

    static func report(home: URL = defaultHome, bundled: URL? = bundledSkillDirectory) -> AgentSkillReport {
        let canonical = canonicalDirectory(home: home)
        let universal = canonicalState(canonical, bundled: bundled)
        let targets = linkTargets.map { target in
            AgentSkillTargetStatus(
                target: target,
                detected: isDetected(target, home: home),
                state: linkState(at: linkLocation(for: target, home: home), canonical: canonical, universal: universal)
            )
        }
        return AgentSkillReport(universal: universal, targets: targets)
    }

    private static func canonicalState(_ canonical: URL, bundled: URL?) -> AgentSkillState {
        guard itemExists(at: canonical) else { return .notInstalled }
        let skillFile = canonical.appendingPathComponent("SKILL.md")
        guard let installed = try? String(contentsOf: skillFile, encoding: .utf8), isPoolBarSkill(installed) else { return .foreign }
        guard let bundled, let shipped = try? String(contentsOf: bundled.appendingPathComponent("SKILL.md"), encoding: .utf8) else {
            return .installed
        }
        return installed == shipped ? .installed : .outdated
    }

    private static func linkState(at location: URL, canonical: URL, universal: AgentSkillState) -> AgentSkillState {
        guard itemExists(at: location) else { return .notInstalled }
        if let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: location.path) {
            let resolved = URL(fileURLWithPath: destination, relativeTo: location.deletingLastPathComponent()).standardizedFileURL
            guard resolved.path == canonical.standardizedFileURL.path else {
                return isManagedSkillDirectory(location) ? .outdated : .foreign
            }
            return universal == .outdated ? .outdated : (universal == .installed ? .installed : .notInstalled)
        }
        return isManagedSkillDirectory(location) ? .outdated : .foreign
    }

    // MARK: Install / uninstall

    /// Installs or updates the universal copy, then links each requested agent folder to it.
    @discardableResult
    static func install(targets: [AgentSkillTarget], home: URL = defaultHome, bundled: URL? = bundledSkillDirectory) throws -> [String] {
        guard let bundled else { throw AgentSkillError.bundledSkillMissing }
        let fm = FileManager.default
        let canonical = canonicalDirectory(home: home)
        if itemExists(at: canonical), !isManagedSkillDirectory(canonical), !isSymlink(canonical) {
            throw AgentSkillError.foreignItem(displayPath(canonical, home: home))
        }
        // Preflight every link so a foreign folder stops the install before anything changes.
        for target in targets {
            let location = linkLocation(for: target, home: home)
            if itemExists(at: location), !isSymlink(location), !isManagedSkillDirectory(location) {
                throw AgentSkillError.foreignItem(displayPath(location, home: home))
            }
        }

        var messages: [String] = []
        try fm.createDirectory(at: canonical.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = canonical.deletingLastPathComponent()
            .appendingPathComponent(".\(skillName).staging-\(UUID().uuidString)", isDirectory: true)
        defer { if itemExists(at: staging) { try? fm.removeItem(at: staging) } }
        try fm.copyItem(at: bundled, to: staging)
        if isSymlink(canonical) { try fm.removeItem(at: canonical) }
        if itemExists(at: canonical) {
            _ = try fm.replaceItemAt(canonical, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: canonical)
        }
        messages.append("Installed \(displayPath(canonical, home: home))")

        for target in targets {
            let location = linkLocation(for: target, home: home)
            let folder = location.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if itemExists(at: location) { try fm.removeItem(at: location) }
            try fm.createSymbolicLink(atPath: location.path, withDestinationPath: relativePath(from: folder, to: canonical))
            messages.append("Linked \(target.name): \(displayPath(location, home: home))")
        }
        return messages
    }

    /// Removes one agent's link (or a PoolBar-managed copy) without touching the universal copy.
    @discardableResult
    static func removeLink(for target: AgentSkillTarget, home: URL = defaultHome) -> Bool {
        let fm = FileManager.default
        let location = linkLocation(for: target, home: home)
        guard itemExists(at: location) else { return false }
        let canonical = canonicalDirectory(home: home)
        let ours: Bool
        if let destination = try? fm.destinationOfSymbolicLink(atPath: location.path) {
            let resolved = URL(fileURLWithPath: destination, relativeTo: location.deletingLastPathComponent()).standardizedFileURL
            ours = resolved.path == canonical.standardizedFileURL.path || isManagedSkillDirectory(location)
        } else {
            ours = isManagedSkillDirectory(location)
        }
        guard ours else { return false }
        return (try? fm.removeItem(at: location)) != nil
    }

    /// Removes PoolBar's links and the universal copy. Anything PoolBar did not create is left alone.
    @discardableResult
    static func uninstall(home: URL = defaultHome) -> [String] {
        let fm = FileManager.default
        let canonical = canonicalDirectory(home: home)
        var messages: [String] = []
        for target in linkTargets {
            let location = linkLocation(for: target, home: home)
            guard itemExists(at: location) else { continue }
            let pointsHome: Bool = {
                guard let destination = try? fm.destinationOfSymbolicLink(atPath: location.path) else { return false }
                let resolved = URL(fileURLWithPath: destination, relativeTo: location.deletingLastPathComponent()).standardizedFileURL
                return resolved.path == canonical.standardizedFileURL.path
            }()
            if pointsHome || (!isSymlink(location) && isManagedSkillDirectory(location)) {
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

    static func commandLinkInstalled(home: URL = defaultHome, launcher: URL? = bundledLauncher) -> Bool {
        let location = commandLinkLocation(home: home)
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: location.path) else { return false }
        guard let launcher else { return true }
        return URL(fileURLWithPath: destination).standardizedFileURL.path == launcher.standardizedFileURL.path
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

    static func isPoolBarSkill(_ text: String) -> Bool {
        guard text.hasPrefix("---") else { return false }
        let header = text.dropFirst(3).components(separatedBy: "\n---").first ?? ""
        return header.split(separator: "\n").contains { line in
            line.trimmingCharacters(in: .whitespaces) == "name: \(skillName)"
        }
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
