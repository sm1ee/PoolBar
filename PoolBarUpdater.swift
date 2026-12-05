import AppKit
import CryptoKit
import Foundation

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: String
        let size: Int64?
        let digest: String?
        enum CodingKeys: String, CodingKey {
            case name, size, digest
            case browserDownloadUrl = "browser_download_url"
        }
    }
    let tagName: String
    let htmlUrl: String
    let prerelease: Bool
    let draft: Bool
    let assets: [Asset]
    enum CodingKeys: String, CodingKey {
        case prerelease, draft, assets
        case tagName = "tag_name"
        case htmlUrl = "html_url"
    }
}

struct AvailableAppUpdate {
    let version: String
    let releaseURL: URL
    let assetName: String
    let downloadURL: URL
    let size: Int64?
    let sha256: String?
}

enum AppUpdateError: LocalizedError {
    case http(Int)
    case downloadFailed
    case checksumMismatch
    case mountFailed(String)
    case missingAppInImage
    case invalidSignature
    case replacementFailed(String)

    var errorDescription: String? {
        switch self {
        case .http(let code): return "GitHub returned HTTP \(code)."
        case .downloadFailed: return "The update download did not complete."
        case .checksumMismatch: return "Downloaded update failed SHA-256 verification."
        case .mountFailed(let msg): return "Could not open downloaded disk image: \(msg)"
        case .missingAppInImage: return "PoolBar.app was not found inside the downloaded DMG."
        case .invalidSignature: return "Downloaded app failed code signature verification."
        case .replacementFailed(let msg): return "Could not install update: \(msg)"
        }
    }
}

@MainActor
final class AppUpdater {
    static let repoSlug = "sm1ee/PoolBar"
    private let session: URLSession
    private var isChecking = false
    private var isInstalling = false
    private var progressWindow: UpdateProgressWindow?

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"
    }

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: cfg)
    }

    func checkForUpdates(interactive: Bool) {
        guard !isChecking, !isInstalling else { return }
        isChecking = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }
            do {
                if let update = try await self.fetchLatestUpdate() {
                    self.presentUpdatePrompt(update)
                } else if interactive {
                    self.showAlert(title: "You're up to date", detail: "PoolBar \(self.currentVersion) is the latest version.")
                }
            } catch {
                if interactive {
                    self.showAlert(title: "Update check failed", detail: error.localizedDescription)
                }
            }
        }
    }

    private func fetchLatestUpdate() async throws -> AvailableAppUpdate? {
        guard let url = URL(string: "https://api.github.com/repos/\(Self.repoSlug)/releases/latest") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("PoolBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw AppUpdateError.http(code) }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard !release.draft, !release.prerelease else { return nil }
        let candidate = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNewerVersion(candidate, than: currentVersion),
              let asset = release.assets.first(where: { isAppUpdateAsset($0.name) }),
              let dlURL = URL(string: asset.browserDownloadUrl),
              let relURL = URL(string: release.htmlUrl) else { return nil }
        let sha = sha256FromDigest(asset.digest)
        return AvailableAppUpdate(version: candidate, releaseURL: relURL, assetName: asset.name, downloadURL: dlURL, size: asset.size, sha256: sha)
    }

    private func presentUpdatePrompt(_ update: AvailableAppUpdate) {
        let canAuto = canSelfUpdate(bundlePath: Bundle.main.bundlePath)
        let alert = NSAlert()
        alert.messageText = "PoolBar \(update.version) is available"
        alert.informativeText = canAuto
            ? "You are currently running \(currentVersion). Download and install \(update.assetName)?"
            : "You are currently running \(currentVersion). Open the GitHub release page to download \(update.assetName)."
        alert.addButton(withTitle: canAuto ? "Install Update" : "Open Release Page")
        if canAuto { alert.addButton(withTitle: "Release Notes") }
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        let res = alert.runModal()
        if res == .alertFirstButtonReturn {
            if canAuto { startInstall(update) } else { NSWorkspace.shared.open(update.releaseURL) }
        } else if canAuto && res == .alertSecondButtonReturn {
            NSWorkspace.shared.open(update.releaseURL)
        }
    }

    private func startInstall(_ update: AvailableAppUpdate) {
        guard !isInstalling else { return }
        isInstalling = true
        let pw = UpdateProgressWindow(title: "Updating PoolBar to \(update.version)")
        pw.show()
        self.progressWindow = pw

        Task { [weak self] in
            guard let self else { return }
            do {
                pw.setStatus("Downloading \(update.assetName)…", fraction: nil)
                let (tempURL, resp) = try await self.session.download(from: update.downloadURL)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else { throw AppUpdateError.http(code) }
                if let expected = update.sha256 {
                    pw.setStatus("Verifying SHA-256 checksum…", fraction: 0.7)
                    let data = try Data(contentsOf: tempURL)
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard digest == expected else { throw AppUpdateError.checksumMismatch }
                }
                pw.setStatus("Installing PoolBar…", fraction: 0.85)
                try await Task.detached(priority: .userInitiated) {
                    try Self.installFromDMG(tempURL, targetAppURL: Bundle.main.bundleURL)
                }.value
                pw.close()
                self.progressWindow = nil
                self.isInstalling = false
                NSApp.terminate(nil)
            } catch {
                pw.close()
                self.progressWindow = nil
                self.isInstalling = false
                self.showAlert(title: "Update failed", detail: error.localizedDescription)
            }
        }
    }

    nonisolated private static func installFromDMG(_ dmgURL: URL, targetAppURL: URL) throws {
        let mountDir = FileManager.default.temporaryDirectory.appendingPathComponent("poolbar-mnt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        defer {
            _ = run("/usr/bin/hdiutil", ["detach", mountDir.path, "-quiet", "-force"])
            try? FileManager.default.removeItem(at: mountDir)
            try? FileManager.default.removeItem(at: dmgURL)
        }
        let mountRes = run("/usr/bin/hdiutil", ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path])
        guard mountRes.status == 0 else { throw AppUpdateError.mountFailed(mountRes.output) }
        let appInDMG = mountDir.appendingPathComponent("PoolBar.app")
        guard FileManager.default.fileExists(atPath: appInDMG.path) else { throw AppUpdateError.missingAppInImage }
        let signRes = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", appInDMG.path])
        guard signRes.status == 0 else { throw AppUpdateError.invalidSignature }

        let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("poolbar-stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let stagedApp = stageDir.appendingPathComponent("PoolBar.app")
        let cpRes = run("/usr/bin/ditto", [appInDMG.path, stagedApp.path])
        guard cpRes.status == 0 else { throw AppUpdateError.replacementFailed(cpRes.output) }

        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "$1.old"
        mv "$1" "$1.old" && mv "$2" "$1" && rm -rf "$1.old"
        open "$1"
        rm -rf "$3"
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "poolbar-updater", targetAppURL.path, stagedApp.path, stageDir.path]
        try proc.run()
    }

    nonisolated private static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    private func showAlert(title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

@MainActor
private final class UpdateProgressWindow {
    private let window: NSWindow
    private let label: NSTextField
    private let bar: NSProgressIndicator

    init(title: String) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 100),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.center()
        label = NSTextField(labelWithString: "Preparing update…")
        label.font = .systemFont(ofSize: 12)
        bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = true
        bar.startAnimation(nil)
        let stack = NSStackView(views: [label, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        window.contentView = stack
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func setStatus(_ text: String, fraction: Double?) {
        label.stringValue = text
        if let fraction {
            bar.isIndeterminate = false
            bar.doubleValue = fraction * 100
        } else {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }
    }

    func close() { window.close() }
}
