import AppKit
import CryptoKit
import Foundation
import Security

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
    let checksumURL: URL?
    let size: Int64?
    let sha256: String?
}

enum AppUpdateError: LocalizedError {
    case http(Int)
    case downloadFailed
    case checksumUnavailable
    case checksumMismatch
    case untrustedSignature(String)
    case mountFailed(String)
    case missingAppInImage
    case invalidSignature
    case invalidBundleIdentifier
    case replacementFailed(String)
    case localSigningFailed(String)

    var errorDescription: String? {
        switch self {
        case .http(let code): return "GitHub returned HTTP \(code)."
        case .downloadFailed: return "The update download did not complete."
        case .checksumUnavailable: return "No trusted SHA-256 checksum was published for this update, so installation was blocked."
        case .checksumMismatch: return "Downloaded update failed SHA-256 verification."
        case .untrustedSignature(let msg): return "Downloaded app has an untrusted code signature: \(msg)"
        case .mountFailed(let msg): return "Could not open downloaded disk image: \(msg)"
        case .missingAppInImage: return "PoolBar.app was not found inside the downloaded DMG."
        case .invalidSignature: return "Downloaded app failed code signature verification."
        case .invalidBundleIdentifier: return "Downloaded app bundle identifier did not match PoolBar."
        case .replacementFailed(let msg): return "Could not install update: \(msg)"
        case .localSigningFailed(let msg):
            return "PoolBar was not changed. The update could not be signed with your “\(CodeSignatureSummary.localSigningName)” certificate. You can run ./build.sh from the new release’s source instead.\n\n\(msg)"
        }
    }
}

@MainActor
final class AppUpdater {
    static let repoSlug = "sm1ee/PoolBar"
    nonisolated static let expectedBundleIdentifier = "io.smlee.poolbar"
    private let session: URLSession
    private var isChecking = false
    private var isInstalling = false
    private var installTask: Task<Void, Never>?
    private var progressWindow: UpdateProgressWindow?

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"
    }

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 120
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func checkForUpdates(interactive: Bool) {
        guard !isChecking, !isInstalling else { return }
        isChecking = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }
            do {
                if let update = try await self.fetchLatestUpdate() {
                    let mode = await Task.detached(priority: .utility) {
                        Self.installMode(for: Bundle.main.bundleURL)
                    }.value
                    // A dialog opened inside this task would hold back every refresh and alert until it closes.
                    await withCheckedContinuation { done in
                        RunLoop.main.perform {
                            MainActor.assumeIsolated { self.presentUpdatePrompt(update, mode: mode) }
                            done.resume()
                        }
                    }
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
              dlURL.scheme?.lowercased() == "https",
              let relURL = URL(string: release.htmlUrl),
              relURL.scheme?.lowercased() == "https" else { return nil }
        let sha = sha256FromDigest(asset.digest)
        let checksumURL: URL? = release.assets
            .first(where: { $0.name.uppercased() == "SHA256SUMS" })
            .flatMap { URL(string: $0.browserDownloadUrl) }
            .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        return AvailableAppUpdate(
            version: candidate,
            releaseURL: relURL,
            assetName: asset.name,
            downloadURL: dlURL,
            checksumURL: checksumURL,
            size: asset.size,
            sha256: sha
        )
    }

    nonisolated static func installMode(for appURL: URL) -> UpdateInstallMode {
        UpdateInstallMode(
            current: signatureSummary(for: appURL),
            bundlePath: appURL.path,
            parentWritable: FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path)
        )
    }

    private func presentUpdatePrompt(_ update: AvailableAppUpdate, mode: UpdateInstallMode) {
        let alert = NSAlert()
        alert.messageText = "PoolBar \(update.version) is available"
        switch mode {
        case .releasePage:
            alert.informativeText = "You are currently running \(currentVersion). Open the GitHub release page to download \(update.assetName)."
            alert.addButton(withTitle: "Open Release Page")
        case .inApp, .localBuild:
            alert.informativeText = "You are currently running \(currentVersion). Download and install \(update.assetName)?"
            if mode == .localBuild {
                alert.informativeText += "\n\nPoolBar signs it with your “\(CodeSignatureSummary.localSigningName)” certificate to keep its macOS permissions. macOS may ask you to allow codesign to use the certificate."
            }
            alert.addButton(withTitle: "Install Update")
            alert.addButton(withTitle: "Release Notes")
        }
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        let res = alert.runModal()
        if res == .alertFirstButtonReturn {
            if mode == .releasePage { NSWorkspace.shared.open(update.releaseURL) } else { startInstall(update) }
        } else if mode != .releasePage && res == .alertSecondButtonReturn {
            NSWorkspace.shared.open(update.releaseURL)
        }
    }

    private func fetchExpectedSHA256(for update: AvailableAppUpdate) async -> String? {
        if let sha = update.sha256 { return sha }
        guard let checksumURL = update.checksumURL else { return nil }
        var req = URLRequest(url: checksumURL)
        req.setValue("PoolBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return sha256Checksum(forAsset: update.assetName, inChecksums: text)
    }

    private func startInstall(_ update: AvailableAppUpdate) {
        guard !isInstalling else { return }
        isInstalling = true
        let pw = UpdateProgressWindow(title: "Updating PoolBar to \(update.version)") { [weak self] in
            self?.installTask?.cancel()
        }
        pw.show()
        self.progressWindow = pw

        installTask = Task { [weak self] in
            guard let self else { return }
            var downloadedTempURL: URL?
            defer {
                if let tempURL = downloadedTempURL {
                    try? FileManager.default.removeItem(at: tempURL)
                }
                self.installTask = nil
            }
            do {
                pw.setStatus("Downloading \(update.assetName)…", fraction: nil)
                let (tempURL, resp) = try await self.session.download(from: update.downloadURL)
                downloadedTempURL = tempURL
                try Task.checkCancellation()
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else { throw AppUpdateError.http(code) }
                guard let expected = await self.fetchExpectedSHA256(for: update) else {
                    throw AppUpdateError.checksumUnavailable
                }
                pw.setStatus("Verifying SHA-256 checksum…", fraction: 0.7)
                let data = try Data(contentsOf: tempURL)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard digest == expected else { throw AppUpdateError.checksumMismatch }
                try Task.checkCancellation()
                pw.setStatus("Installing PoolBar…", fraction: 0.85)
                pw.setCancelEnabled(false)
                downloadedTempURL = nil // Ownership transfers to installFromDMG
                try await Task.detached(priority: .userInitiated) {
                    try Self.installFromDMG(tempURL, targetAppURL: Bundle.main.bundleURL)
                }.value
                pw.close()
                self.progressWindow = nil
                self.isInstalling = false
                // PoolBar does not quit while a sheet is open.
                for window in NSApp.windows { window.attachedSheet.map { window.endSheet($0, returnCode: .cancel) } }
                NSApp.terminate(nil)
            } catch {
                pw.close()
                self.progressWindow = nil
                self.isInstalling = false
                // A cancelled download throws URLError.cancelled, not CancellationError.
                if !Task.isCancelled { self.showAlert(title: "Update failed", detail: error.localizedDescription) }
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
        let mountRes = run("/usr/bin/hdiutil", ["attach", dmgURL.path, "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", mountDir.path])
        guard mountRes.status == 0 else { throw AppUpdateError.mountFailed(mountRes.output) }
        let appInDMG = mountDir.appendingPathComponent("PoolBar.app")
        guard FileManager.default.fileExists(atPath: appInDMG.path) else { throw AppUpdateError.missingAppInImage }
        let plistURL = appInDMG.appendingPathComponent("Contents/Info.plist")
        let bundleID = (NSDictionary(contentsOf: plistURL)?["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bundleID == expectedBundleIdentifier else { throw AppUpdateError.invalidBundleIdentifier }
        let signRes = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", appInDMG.path])
        guard signRes.status == 0 else { throw AppUpdateError.invalidSignature }
        guard let downloadedSignature = signatureSummary(for: appInDMG) else { throw AppUpdateError.invalidSignature }
        let currentSignature = signatureSummary(for: Bundle.main.bundleURL)
        let validation = validateUpdateSignature(downloaded: downloadedSignature, current: currentSignature)
        switch validation {
        case .trusted, .needsLocalSignature:
            break
        case .unsigned:
            throw AppUpdateError.untrustedSignature("update is ad-hoc signed or unsigned")
        case .untrusted(let reason):
            throw AppUpdateError.untrustedSignature(reason)
        }

        let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("poolbar-stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        var handedOffStageDir = false
        defer {
            if !handedOffStageDir {
                try? FileManager.default.removeItem(at: stageDir)
            }
        }
        let stagedApp = stageDir.appendingPathComponent("PoolBar.app")
        let cpRes = run("/usr/bin/ditto", [appInDMG.path, stagedApp.path])
        guard cpRes.status == 0 else { throw AppUpdateError.replacementFailed(cpRes.output) }
        if validation == .needsLocalSignature {
            let localRes = run("/usr/bin/codesign", ["--force", "--deep", "--sign", CodeSignatureSummary.localSigningName, stagedApp.path])
            guard localRes.status == 0 else { throw AppUpdateError.localSigningFailed(localRes.output) }
            // Another certificate can have the same name. macOS would treat the result as a different app.
            guard let stagedSignature = signatureSummary(for: stagedApp),
                  validateUpdateSignature(downloaded: stagedSignature, current: currentSignature) == .trusted else {
                throw AppUpdateError.localSigningFailed("The certificate in your keychain is not the one that signed this copy.")
            }
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "$1.old"
        if mv "$1" "$1.old"; then
          if mv "$2" "$1"; then
            rm -rf "$1.old"
          else
            mv "$1.old" "$1" 2>/dev/null || true
          fi
        fi
        open "$1"
        rm -rf "$3"
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "poolbar-updater", targetAppURL.path, stagedApp.path, stageDir.path]
        try proc.run()
        handedOffStageDir = true
    }

    nonisolated private static func signatureSummary(for appURL: URL) -> CodeSignatureSummary? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var cfInfo: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation | kSecCSInternalInformation))
        guard SecCodeCopySigningInformation(staticCode, flags, &cfInfo) == errSecSuccess,
              let info = cfInfo as? [String: Any] else { return nil }
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        let fingerprints = certificates.map(certificateSHA256)
        var leafName: CFString?
        if let leaf = certificates.first {
            SecCertificateCopyCommonName(leaf, &leafName)
        }
        return CodeSignatureSummary(
            identifier: info[kSecCodeInfoIdentifier as String] as? String,
            teamIdentifier: info[kSecCodeInfoTeamIdentifier as String] as? String,
            certificateFingerprints: fingerprints,
            leafCommonName: leafName as String?,
            certificateChainValidated: evaluatesToAppleRoot(certificates)
        )
    }

    nonisolated private static func certificateSHA256(_ certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
    }

    /// Validates the leaf chain with X.509 trust evaluation, then requires the evaluated chain
    /// (not merely the signature's embedded certificate bag) to terminate at Apple's pinned root.
    nonisolated private static func evaluatesToAppleRoot(_ certificates: [SecCertificate]) -> Bool {
        guard !certificates.isEmpty else { return false }
        let policy = SecPolicyCreateBasicX509()
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificates as CFArray, policy, &trust) == errSecSuccess,
              let trust else { return false }
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else { return false }
        return chain.contains { certificateSHA256($0) == CodeSignatureSummary.appleRootCASHA256 }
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
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    private func showAlert(title: String, detail: String) {
        // Not in the task that calls this, for the same reason as the update prompt.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = detail
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }
}

@MainActor
private final class UpdateProgressWindow {
    private let window: NSWindow
    private let label: NSTextField
    private let bar: NSProgressIndicator
    private let cancelButton: NSButton
    private let onCancel: () -> Void

    init(title: String, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 118),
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
        cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small
        let footerRow = NSStackView(views: [NSView(), cancelButton])
        footerRow.orientation = .horizontal
        let stack = NSStackView(views: [label, bar, footerRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 14, right: 20)
        bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        window.contentView = stack
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
    }

    @objc private func cancelTapped() {
        cancelButton.isEnabled = false
        label.stringValue = "Canceling…"
        onCancel()
    }

    func setCancelEnabled(_ enabled: Bool) {
        cancelButton.isEnabled = enabled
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
