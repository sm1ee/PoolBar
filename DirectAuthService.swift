import AppKit
import Darwin
import Foundation
import Security
import SQLite3

// MARK: - Credential Storage (0600 file by default, optional macOS Keychain backend)

enum CredentialStorageBackend: String, Codable, CaseIterable, Identifiable {
    case protectedFile = "protectedFile"
    case macOSKeychain = "macOSKeychain"

    var id: Self { self }

    var displayName: String {
        switch self {
        case .protectedFile: return "Protected File"
        case .macOSKeychain: return "macOS Keychain"
        }
    }

    var detailText: String {
        switch self {
        case .protectedFile:
            return "Stores credentials in a user-only 0600 file. Most compatible with unsigned or ad-hoc builds."
        case .macOSKeychain:
            return "Stores credentials in macOS Keychain. Best with a stable Developer ID signature; ad-hoc rebuilds can trigger repeated prompts."
        }
    }
}

struct CredentialMigrationResult: Equatable {
    let success: Bool
    let migratedCount: Int
    let failureCount: Int
    let cleanupFailureCount: Int
    let backend: CredentialStorageBackend

    var message: String {
        if success {
            let cleanup = cleanupFailureCount > 0 ? " (\(cleanupFailureCount) old entr\(cleanupFailureCount == 1 ? "y" : "ies") could not be removed)" : ""
            return "Migrated \(migratedCount) credential\(migratedCount == 1 ? "" : "s") to \(backend.displayName)\(cleanup)."
        }
        return "Credential migration to \(backend.displayName) failed for \(failureCount) item\(failureCount == 1 ? "" : "s"). The previous storage backend is still active."
    }
}

enum PoolBarKeychain {
    private static let service = "io.smlee.poolbar"
    private static let backendDefaultsKey = "poolbar.credentials.backend.v1"
    private static let lock = NSLock()
    private static var cache: [String: String]?
    /// Identity of the file `cache` was read from. The GUI and the CLI both write credentials.json,
    /// so the cache is only reused while the on-disk file is unchanged (atomic renames change inode).
    private static var cacheStamp: StoreFileStamp?
    private static var checkedLegacyKeys: Set<String> = []

    private struct StoreFileStamp: Equatable {
        let inode: UInt64
        let size: Int64
        let modified: TimeInterval
    }

    static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PoolBar", isDirectory: true).appendingPathComponent("credentials.json")
    }

    private static func storeFileStampLocked() -> StoreFileStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: storeURL.path) else { return nil }
        return StoreFileStamp(
            inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
            size: (attrs[.size] as? NSNumber)?.int64Value ?? -1,
            modified: (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        )
    }

    /// Serializes read-modify-write cycles on credentials.json across processes (GUI, CLI).
    /// Callers must already hold `lock`; fcntl locks are per-process, so the in-process NSLock is
    /// what keeps two threads from sharing (and prematurely releasing) this lock. macOS also looks for
    /// deadlocks per process, so it reports EDEADLK when unrelated threads of two processes wait.
    private static func withStoreFileLockLocked<T>(_ body: () -> T) -> T {
        let dir = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lockPath = dir.appendingPathComponent("credentials.lock").path
        let fd = lockPath.withCString { Darwin.open($0, O_RDWR | O_CREAT, 0o600) }
        guard fd >= 0 else { return body() }
        var spec = flock()
        spec.l_type = Int16(F_WRLCK)
        spec.l_whence = Int16(SEEK_SET)
        var locked = false
        while true {
            if Darwin.fcntl(fd, F_SETLKW, &spec) == 0 { locked = true; break }
            if errno == EDEADLK { usleep(20_000); continue }
            if errno != EINTR { break }
        }
        defer {
            if locked {
                spec.l_type = Int16(F_UNLCK)
                _ = Darwin.fcntl(fd, F_SETLK, &spec)
            }
            Darwin.close(fd)
        }
        return body()
    }

    private static func loadStoreLocked() -> [String: String] {
        let stamp = storeFileStampLocked()
        if let cache, stamp == cacheStamp { return cache }
        var loaded: [String: String] = [:]
        let fm = FileManager.default
        if fm.fileExists(atPath: storeURL.path) {
            if let data = try? Data(contentsOf: storeURL),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                loaded = decoded
            } else {
                // Back up unreadable/corrupt file rather than silently discarding it on next write.
                let ts = Int(Date().timeIntervalSince1970)
                let backup = storeURL.deletingLastPathComponent()
                    .appendingPathComponent("credentials.json.corrupt.\(ts)")
                try? fm.copyItem(at: storeURL, to: backup)
                _ = backup.path.withCString { chmod($0, 0o600) }
            }
        }
        cache = loaded
        cacheStamp = stamp
        return loaded
    }

    @discardableResult
    private static func persistStoreLocked(_ store: [String: String]) -> Bool {
        let url = storeURL
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return false
        }
        _ = dir.path.withCString { chmod($0, 0o700) }
        guard let data = try? JSONEncoder().encode(store) else { return false }

        // Atomic write via O_EXCL 0600 temp file so credentials are never briefly 0644 on disk.
        let tempURL = dir.appendingPathComponent(".credentials.json.\(UUID().uuidString).tmp")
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
        cache = store
        cacheStamp = storeFileStampLocked()
        return true
    }

    private static func backendLocked() -> CredentialStorageBackend {
        guard let raw = UserDefaults.standard.string(forKey: backendDefaultsKey),
              let backend = CredentialStorageBackend(rawValue: raw) else { return .protectedFile }
        return backend
    }

    static var backend: CredentialStorageBackend {
        lock.withLock { backendLocked() }
    }

    private static func keychainQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    @discardableResult
    private static func saveSystemKeychain(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query = keychainQuery(account: account)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        return status == errSecSuccess
    }

    private static func readSystemKeychain(account: String) -> String? {
        var query = keychainQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    @discardableResult
    private static func deleteSystemKeychain(account: String) -> Bool {
        let status = SecItemDelete(keychainQuery(account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func readAllSystemKeychain() -> (entries: [String: String], readFailed: Bool) {
        // The file-based login keychain rejects kSecMatchLimitAll together with kSecReturnData
        // (errSecParam), so list account names first and read each value individually.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return ([:], false) }
        guard status == errSecSuccess else { return ([:], true) }
        let items: [[String: Any]]
        if let list = result as? [[String: Any]] {
            items = list
        } else if let single = result as? [String: Any] {
            items = [single]
        } else {
            return ([:], true)
        }
        var entries: [String: String] = [:]
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  let value = readSystemKeychain(account: account) else { return ([:], true) }
            entries[account] = value
        }
        return (entries, false)
    }

    private static func readLegacyKeychain(account: String) -> String? {
        readSystemKeychain(account: account)
    }

    private static func deleteLegacyKeychain(account: String) {
        deleteSystemKeychain(account: account)
    }

    @discardableResult
    static func migrate(to target: CredentialStorageBackend) -> CredentialMigrationResult {
        lock.withLock { withStoreFileLockLocked { migrateLocked(to: target) } }
    }

    private static func migrateLocked(to target: CredentialStorageBackend) -> CredentialMigrationResult {
        do {
            let source = backendLocked()
            guard source != target else {
                return CredentialMigrationResult(success: true, migratedCount: 0, failureCount: 0, cleanupFailureCount: 0, backend: target)
            }

            let entries: [String: String]
            switch source {
            case .protectedFile:
                entries = loadStoreLocked()
            case .macOSKeychain:
                let keychainEntries = readAllSystemKeychain()
                guard !keychainEntries.readFailed else {
                    return CredentialMigrationResult(success: false, migratedCount: 0, failureCount: max(1, keychainEntries.entries.count), cleanupFailureCount: 0, backend: target)
                }
                entries = keychainEntries.entries
            }

            var failureCount = 0
            switch target {
            case .protectedFile:
                if !persistStoreLocked(entries) {
                    failureCount = max(1, entries.count)
                }
            case .macOSKeychain:
                for (account, value) in entries where !saveSystemKeychain(value, account: account) {
                    failureCount += 1
                }
            }
            guard failureCount == 0 else {
                return CredentialMigrationResult(success: false, migratedCount: 0, failureCount: failureCount, cleanupFailureCount: 0, backend: target)
            }

            UserDefaults.standard.set(target.rawValue, forKey: backendDefaultsKey)
            checkedLegacyKeys.formUnion(entries.keys)

            var cleanupFailureCount = 0
            switch target {
            case .protectedFile:
                for account in entries.keys where !deleteSystemKeychain(account: account) {
                    cleanupFailureCount += 1
                }
            case .macOSKeychain:
                cache = [:]
                cacheStamp = nil
                if FileManager.default.fileExists(atPath: storeURL.path) {
                    do { try FileManager.default.removeItem(at: storeURL) }
                    catch { cleanupFailureCount += 1 }
                }
            }
            return CredentialMigrationResult(
                success: true,
                migratedCount: entries.count,
                failureCount: 0,
                cleanupFailureCount: cleanupFailureCount,
                backend: target
            )
        }
    }

    /// `replacing` writes only over an existing value, so a secret that was deleted meanwhile stays deleted.
    @discardableResult
    static func save(_ value: String, account: String, replacing: Bool = false) -> Bool {
        lock.withLock {
            checkedLegacyKeys.insert(account)
            if backendLocked() == .macOSKeychain {
                guard !replacing || readActiveLocked(account: account) != nil else { return false }
                return saveSystemKeychain(value, account: account)
            }
            return withStoreFileLockLocked {
                var store = loadStoreLocked()
                guard !replacing || store[account] != nil else { return false }
                store[account] = value
                return persistStoreLocked(store)
            }
        }
    }

    /// Reads only the active credential backend without legacy Keychain migration.
    static func readActiveOnly(account: String) -> String? {
        lock.withLock { readActiveLocked(account: account) }
    }

    private static func readActiveLocked(account: String) -> String? {
        // Tolerate partially completed migrations without silently locking the user out.
        (backendLocked() == .macOSKeychain ? readSystemKeychain(account: account) : nil) ?? loadStoreLocked()[account]
    }

    static func read(account: String) -> String? {
        if backend == .macOSKeychain { return readActiveOnly(account: account) }
        let (cached, shouldCheckLegacy) = lock.withLock { () -> (String?, Bool) in
            let store = loadStoreLocked()
            if let existing = store[account] { return (existing, false) }
            let needLegacy = checkedLegacyKeys.insert(account).inserted
            return (nil, needLegacy)
        }
        if let cached { return cached }
        guard shouldCheckLegacy else { return nil }
        guard let legacy = readLegacyKeychain(account: account) else { return nil }
        let (finalValue, migratedToDisk) = lock.withLock { () -> (String, Bool) in
            withStoreFileLockLocked {
                var store = loadStoreLocked()
                // Do not clobber a value concurrently saved while reading legacy Keychain
                if let concurrent = store[account] { return (concurrent, true) }
                store[account] = legacy
                let ok = persistStoreLocked(store)
                return (legacy, ok)
            }
        }
        if migratedToDisk {
            deleteLegacyKeychain(account: account)
        }
        return finalValue
    }

    static func delete(account: String) {
        lock.withLock {
            checkedLegacyKeys.insert(account)
            withStoreFileLockLocked {
                var store = loadStoreLocked()
                guard store.removeValue(forKey: account) != nil else { return }
                persistStoreLocked(store)
            }
        }
        deleteSystemKeychain(account: account)
    }

    @discardableResult
    static func saveJSON<T: Encodable>(_ object: T, account: String, replacing: Bool = false) -> Bool {
        guard let data = try? JSONEncoder().encode(object),
              let string = String(data: data, encoding: .utf8) else { return false }
        return save(string, account: account, replacing: replacing)
    }

    static func readJSON<T: Decodable>(_ type: T.Type, account: String) -> T? {
        guard let string = read(account: account),
              let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func readActiveOnlyJSON<T: Decodable>(_ type: T.Type, account: String) -> T? {
        guard let string = readActiveOnly(account: account),
              let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

struct DirectOAuthTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var idToken: String?
    var expiresAt: Date?
    var clientID: String?
    var tokenEndpoint: String?

    init(
        accessToken: String,
        refreshToken: String? = nil,
        idToken: String? = nil,
        expiresAt: Date? = nil,
        clientID: String? = nil,
        tokenEndpoint: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.idToken = idToken
        self.expiresAt = expiresAt
        self.clientID = clientID
        self.tokenEndpoint = tokenEndpoint
    }
}

// MARK: - Loopback OAuth Callback Listener

final class LoopbackOAuthServer: @unchecked Sendable {
    private var listenFD: Int32
    let port: UInt16
    private let lock = NSLock()
    private var closed = false

    init(port: UInt16) throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "PoolBar.OAuth", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Failed to open local callback socket."])
        }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "PoolBar.OAuth", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Local callback port \(port) is busy."])
        }
        guard Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "PoolBar.OAuth", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Failed to listen on port \(port)."])
        }
        self.listenFD = fd
        self.port = port
    }

    func waitForCallback(expectedPath: String, timeout: TimeInterval = 180) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                defer { self.closeFD() }
                let deadline = Date().addingTimeInterval(timeout)
                while Date() < deadline {
                    if self.isClosed {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    var pfd = pollfd(fd: self.listenFD, events: Int16(POLLIN), revents: 0)
                    let ready = Darwin.poll(&pfd, 1, 250)
                    if ready <= 0 { continue }
                    if self.isClosed {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let clientFD = Darwin.accept(self.listenFD, nil, nil)
                    if clientFD < 0 { continue }
                    var tv = timeval(tv_sec: 2, tv_usec: 0)
                    _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    var noSigPipe: Int32 = 1
                    _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                    var buffer = [UInt8](repeating: 0, count: 8192)
                    let n = Darwin.recv(clientFD, &buffer, buffer.count, 0)
                    guard n > 0, let requestText = String(bytes: buffer[0..<n], encoding: .utf8),
                          let firstLine = requestText.components(separatedBy: "\r\n").first else {
                        Darwin.close(clientFD)
                        continue
                    }
                    let parts = firstLine.split(separator: " ")
                    guard parts.count >= 2 else {
                        Darwin.close(clientFD)
                        continue
                    }
                    let rawTarget = String(parts[1])
                    let fullURL = URL(string: "http://localhost:\(self.port)\(rawTarget)")
                    let matchesPath = fullURL?.path == expectedPath
                    let heading = fullURL?.query?.contains("error=") == true ? "Sign-in was not completed" : "Signed in to PoolBar"
                    let html = matchesPath
                        ? "<!doctype html><html><body style='font-family:-apple-system,sans-serif;text-align:center;padding:48px;background:#111418;color:#f3f4f6'><h2>\(heading)</h2><p style='color:#9ca3af'>You can close this tab and return to PoolBar.</p></body></html>"
                        : "<!doctype html><html><body>Not found</body></html>"
                    let statusLine = matchesPath ? "HTTP/1.1 200 OK" : "HTTP/1.1 404 Not Found"
                    let response = "\(statusLine)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    _ = response.withCString { Darwin.send(clientFD, $0, strlen($0), 0) }
                    Darwin.close(clientFD)
                    if matchesPath, let fullURL {
                        self.close()
                        continuation.resume(returning: fullURL)
                        return
                    }
                }
                self.close()
                continuation.resume(throwing: NSError(domain: "PoolBar.OAuth", code: -1, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for browser sign-in."]))
            }
        }
    }

    private var isClosed: Bool {
        lock.withLock { closed }
    }

    func closeFD() {
        lock.withLock {
            closed = true
            guard listenFD >= 0 else { return }
            Darwin.close(listenFD)
            listenFD = -1
        }
    }

    func close() {
        lock.withLock {
            closed = true
        }
    }

    deinit { closeFD() }
}

// MARK: - Direct Provider Auth & Quota Service

enum DirectAuthError: LocalizedError {
    case missingTokens
    case authExpired(String)
    /// The local tool that owns this session can still renew it.
    case sharedSessionExpired(String)
    case http(Int, String)
    case invalidResponse(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingTokens: return "Missing saved credentials — please sign in again."
        case .authExpired(let msg), .sharedSessionExpired(let msg): return msg
        case .http(let code, let msg): return "HTTP \(code): \(msg)"
        case .invalidResponse(let msg): return msg
        case .cancelled: return "Sign-in cancelled."
        }
    }
}

struct DeviceOAuthPrompt {
    let provider: ProviderKind
    let deviceCode: String
    let userCode: String
    let verificationURL: URL
    let interval: Int
    let expiresIn: Int
    let tokenEndpoint: String
    let clientID: String
}

final class DirectProviderService: @unchecked Sendable {
    private let session: URLSession
    private let refreshLock = NSLock()
    private var refreshTasks: [String: Task<DirectOAuthTokens, Error>] = [:]
    private var pendingCallbacks: [ProviderKind: LoopbackOAuthServer] = [:]

    // Official public CLI OAuth parameters (same public clients used by Claude Code, Codex CLI, Copilot CLI, Kimi CLI, Grok CLI)
    private static let claudeClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    private static let claudeAuthURL = "https://claude.ai/oauth/authorize"
    private static let claudeTokenURL = "https://platform.claude.com/v1/oauth/token"
    private static let claudeRedirectPort: UInt16 = 54545
    private static let claudeRedirectPath = "/callback"
    private static let claudeAuthorizeScope = "org:create_api_key user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"

    private static let codexClientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    private static let codexAuthURL = "https://auth.openai.com/oauth/authorize"
    private static let codexTokenURL = "https://auth.openai.com/oauth/token"
    private static let codexRedirectPort: UInt16 = 1455
    private static let codexRedirectPath = "/auth/callback"
    private static let codexScope = "openid email profile offline_access"

    private static let copilotClientID = "Iv1.b507a08c87ecfe98"

    private static let kimiClientID = "17e5f671-d194-4dfb-9706-5516cb48c098"
    private static let kimiDeviceURL = "https://auth.kimi.com/api/oauth/device_authorization"
    private static let kimiTokenURL = "https://auth.kimi.com/api/oauth/token"

    private static let grokClientID = "b1a00492-073a-47ea-816f-4c329264a828"
    private static let grokOIDCDiscoveryURL = "https://auth.x.ai/.well-known/openid-configuration"
    private static let grokScope = "openid profile email offline_access grok-cli:access api:access"

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(sessionConfiguration cfg: URLSessionConfiguration = .ephemeral) {
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 30
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieStorage = nil
        cfg.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    static func tokenKey(for accountID: String) -> String { "direct.oauth.\(accountID)" }

    @discardableResult
    func saveTokens(_ tokens: DirectOAuthTokens, for accountID: String, replacing: Bool = false) -> Bool {
        PoolBarKeychain.saveJSON(tokens, account: Self.tokenKey(for: accountID), replacing: replacing)
    }

    func loadTokens(for accountID: String) -> DirectOAuthTokens? {
        PoolBarKeychain.readJSON(DirectOAuthTokens.self, account: Self.tokenKey(for: accountID))
    }

    func deleteTokens(for accountID: String) {
        PoolBarKeychain.delete(account: Self.tokenKey(for: accountID))
    }

    // MARK: - Interactive Browser OAuth (Claude & Codex)

    struct PendingBrowserOAuth {
        let provider: ProviderKind
        let authURL: URL
        let state: String
        let verifier: String
        let redirectURI: String
        let expectedPath: String
        let server: LoopbackOAuthServer?
    }

    /// A new sign-in takes the port over from one that still waits for an abandoned browser tab.
    private func callbackServer(for provider: ProviderKind, port: UInt16) -> LoopbackOAuthServer? {
        pendingCallbacks[provider]?.closeFD()
        pendingCallbacks[provider] = try? LoopbackOAuthServer(port: port)
        return pendingCallbacks[provider]
    }

    func beginBrowserOAuth(provider: ProviderKind) throws -> PendingBrowserOAuth {
        let pkce = generatePKCEPair()
        let state = generateOAuthState()

        switch provider {
        case .claude:
            let server = callbackServer(for: .claude, port: Self.claudeRedirectPort)
            let redirectURI = "http://localhost:\(Self.claudeRedirectPort)\(Self.claudeRedirectPath)"
            let query = buildPercentEncodedQuery([
                ("client_id", Self.claudeClientID),
                ("code", "true"),
                ("code_challenge", pkce.challenge),
                ("code_challenge_method", "S256"),
                ("redirect_uri", redirectURI),
                ("response_type", "code"),
                ("scope", Self.claudeAuthorizeScope),
                ("state", state),
            ])
            guard let authURL = URL(string: "\(Self.claudeAuthURL)?\(query)") else {
                throw DirectAuthError.invalidResponse("Failed to construct Claude OAuth URL.")
            }
            return PendingBrowserOAuth(
                provider: .claude,
                authURL: authURL,
                state: state,
                verifier: pkce.verifier,
                redirectURI: redirectURI,
                expectedPath: Self.claudeRedirectPath,
                server: server
            )
        case .codex:
            let server = callbackServer(for: .codex, port: Self.codexRedirectPort)
            let redirectURI = "http://localhost:\(Self.codexRedirectPort)\(Self.codexRedirectPath)"
            let query = buildPercentEncodedQuery([
                ("client_id", Self.codexClientID),
                ("code_challenge", pkce.challenge),
                ("code_challenge_method", "S256"),
                ("codex_cli_simplified_flow", "true"),
                ("id_token_add_organizations", "true"),
                ("prompt", "login"),
                ("redirect_uri", redirectURI),
                ("response_type", "code"),
                ("scope", Self.codexScope),
                ("state", state),
            ])
            guard let authURL = URL(string: "\(Self.codexAuthURL)?\(query)") else {
                throw DirectAuthError.invalidResponse("Failed to construct Codex OAuth URL.")
            }
            return PendingBrowserOAuth(
                provider: .codex,
                authURL: authURL,
                state: state,
                verifier: pkce.verifier,
                redirectURI: redirectURI,
                expectedPath: Self.codexRedirectPath,
                server: server
            )
        default:
            throw DirectAuthError.invalidResponse("Browser OAuth is supported for Claude and Codex.")
        }
    }

    func completeBrowserOAuth(_ pending: PendingBrowserOAuth, manualCallbackURL: String? = nil) async throws -> (record: DirectAccountRecord, tokens: DirectOAuthTokens) {
        let callbackURL: URL
        if let manual = manualCallbackURL?.trimmingCharacters(in: .whitespacesAndNewlines), !manual.isEmpty {
            pending.server?.close()
            guard let parsed = URL(string: manual) else {
                throw DirectAuthError.invalidResponse("Invalid callback URL.")
            }
            callbackURL = parsed
        } else if let server = pending.server {
            callbackURL = try await server.waitForCallback(expectedPath: pending.expectedPath)
        } else {
            throw DirectAuthError.invalidResponse("Local callback port was busy — please paste the callback URL.")
        }

        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value {
            let desc = items.first(where: { $0.name == "error_description" })?.value ?? err
            throw DirectAuthError.invalidResponse("OAuth error: \(desc)")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw DirectAuthError.invalidResponse("Missing authorization code in callback URL.")
        }
        let returnedState = items.first(where: { $0.name == "state" })?.value
            ?? callbackURL.fragment.flatMap { $0.isEmpty ? nil : $0 }
        guard returnedState == pending.state else {
            throw DirectAuthError.invalidResponse("Missing or mismatched OAuth state.")
        }

        switch pending.provider {
        case .claude:
            let (tokens, tokenEmail, tokenOrgUUID, tokenPlan) = try await exchangeClaudeCode(
                code: code, state: pending.state, verifier: pending.verifier, redirectURI: pending.redirectURI
            )
            let profile = try? await fetchClaudeProfile(accessToken: tokens.accessToken)
            let account = profile?["account"] as? [String: Any]
            let org = profile?["organization"] as? [String: Any]
            let email = (account?["email_address"] as? String) ?? (account?["email"] as? String) ?? tokenEmail ?? "claude-account"
            let orgUUID = ((org?["uuid"] as? String) ?? tokenOrgUUID)?.lowercased()
            let plan = parseClaudeProfilePlan(profile) ?? tokenPlan
            let record = DirectAccountRecord(provider: .claude, email: email, organizationID: orgUUID, cachedPlan: plan)
            return (record, tokens)

        case .codex:
            let tokens = try await exchangeCodexCode(code: code, verifier: pending.verifier, redirectURI: pending.redirectURI)
            let (email, accountID, plan) = extractCodexIdentity(from: tokens)
            let record = DirectAccountRecord(provider: .codex, email: email ?? "codex-account", accountID: accountID, cachedPlan: plan)
            return (record, tokens)

        default:
            throw DirectAuthError.invalidResponse("Unsupported browser OAuth provider.")
        }
    }

    private struct ClaudeTokenExchangeBody: Encodable {
        let grant_type: String
        let code: String
        let redirect_uri: String
        let client_id: String
        let code_verifier: String
        let state: String
    }

    private func exchangeClaudeCode(code: String, state: String, verifier: String, redirectURI: String) async throws -> (tokens: DirectOAuthTokens, email: String?, orgUUID: String?, plan: String?) {
        let parts = code.split(separator: "#", maxSplits: 1).map(String.init)
        let cleanCode = parts.first ?? code
        let effectiveState = parts.count > 1 && !parts[1].isEmpty ? parts[1] : state

        var req = URLRequest(url: URL(string: Self.claudeTokenURL)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("axios/1.15.2", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONEncoder().encode(ClaudeTokenExchangeBody(
            grant_type: "authorization_code",
            code: cleanCode,
            redirect_uri: redirectURI,
            client_id: Self.claudeClientID,
            code_verifier: verifier,
            state: effectiveState
        ))
        let (data, resp) = try await session.data(for: req)
        let codeStatus = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(codeStatus),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let access = json["access_token"] as? String, !access.isEmpty else {
            let msg = String(data: data, encoding: .utf8) ?? "Token exchange failed"
            throw DirectAuthError.http(codeStatus, String(msg.prefix(200)))
        }
        let expiresIn = quotaNumber(json["expires_in"])
        let tokens = DirectOAuthTokens(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String,
            idToken: nil,
            expiresAt: expiresIn.map { Date().addingTimeInterval($0) },
            clientID: Self.claudeClientID
        )
        let acct = json["account"] as? [String: Any]
        let org = json["organization"] as? [String: Any]
        let email = (acct?["email_address"] ?? acct?["email"]) as? String
        let orgUUID = org?["uuid"] as? String
        let plan = formatPlanName((org?["rate_limit_tier"] ?? org?["organization_type"]) as? String)
        return (tokens, email, orgUUID, plan)
    }

    private func exchangeCodexCode(code: String, verifier: String, redirectURI: String) async throws -> DirectOAuthTokens {
        var req = URLRequest(url: URL(string: Self.codexTokenURL)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let bodyText = buildPercentEncodedQuery([
            ("grant_type", "authorization_code"),
            ("client_id", Self.codexClientID),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", verifier),
        ])
        req.httpBody = Data(bodyText.utf8)
        let (data, resp) = try await session.data(for: req)
        let codeStatus = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(codeStatus),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let access = json["access_token"] as? String, !access.isEmpty else {
            let msg = String(data: data, encoding: .utf8) ?? "Token exchange failed"
            throw DirectAuthError.http(codeStatus, String(msg.prefix(200)))
        }
        let expiresIn = quotaNumber(json["expires_in"])
        return DirectOAuthTokens(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String,
            idToken: json["id_token"] as? String,
            expiresAt: expiresIn.map { Date().addingTimeInterval($0) },
            clientID: Self.codexClientID
        )
    }

    // MARK: - Device Flow OAuth (GitHub Copilot, Kimi, Grok / xAI)

    func startDeviceFlow(provider: ProviderKind) async throws -> DeviceOAuthPrompt {
        let deviceEndpoint: String
        let tokenEndpoint: String
        let clientID: String
        var formItems: [(String, String)] = []

        switch provider {
        case .copilot:
            deviceEndpoint = "https://github.com/login/device/code"
            tokenEndpoint = "https://github.com/login/oauth/access_token"
            clientID = Self.copilotClientID
            formItems = [
                ("client_id", clientID),
                ("scope", "read:user"),
            ]
        case .kimi:
            deviceEndpoint = Self.kimiDeviceURL
            tokenEndpoint = Self.kimiTokenURL
            clientID = Self.kimiClientID
            formItems = [
                ("client_id", clientID),
            ]
        case .grok:
            let oidc = (try? await getJSON(Self.grokOIDCDiscoveryURL, headers: ["Accept": "application/json"])) ?? [:]
            deviceEndpoint = (oidc["device_authorization_endpoint"] as? String) ?? "https://auth.x.ai/oauth2/device/code"
            tokenEndpoint = (oidc["token_endpoint"] as? String) ?? "https://auth.x.ai/oauth2/token"
            clientID = Self.grokClientID
            formItems = [
                ("client_id", clientID),
                ("scope", Self.grokScope),
            ]
        default:
            throw DirectAuthError.invalidResponse("Device flow is not supported for \(provider.displayName).")
        }

        guard let url = URL(string: deviceEndpoint) else {
            throw DirectAuthError.invalidResponse("Invalid device authorization URL.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if provider == .kimi {
            req.setValue("poolbar", forHTTPHeaderField: "X-Msh-Platform")
            req.setValue("0.2.0", forHTTPHeaderField: "X-Msh-Version")
        }
        req.httpBody = Data(buildPercentEncodedQuery(formItems).utf8)

        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let deviceCode = json["device_code"] as? String,
              let userCode = json["user_code"] as? String,
              let uri = (json["verification_uri_complete"] ?? json["verification_uri"]) as? String,
              let verifyURL = URL(string: uri) else {
            let msg = String((String(data: data, encoding: .utf8) ?? "").prefix(160))
            throw DirectAuthError.invalidResponse("Failed to start \(provider.displayName) device login: \(msg)")
        }
        return DeviceOAuthPrompt(
            provider: provider,
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verifyURL,
            interval: max(5, quotaInt(json["interval"]) ?? 5),
            expiresIn: quotaInt(json["expires_in"]) ?? 900,
            tokenEndpoint: tokenEndpoint,
            clientID: clientID
        )
    }

    func pollDeviceFlow(_ prompt: DeviceOAuthPrompt) async throws -> (record: DirectAccountRecord, tokens: DirectOAuthTokens) {
        guard let tokenURL = URL(string: prompt.tokenEndpoint) else {
            throw DirectAuthError.invalidResponse("Invalid token endpoint.")
        }
        let deadline = Date().addingTimeInterval(TimeInterval(min(prompt.expiresIn, 300)))
        var interval = TimeInterval(prompt.interval)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(interval))
            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if prompt.provider == .kimi {
                req.setValue("poolbar", forHTTPHeaderField: "X-Msh-Platform")
                req.setValue("0.2.0", forHTTPHeaderField: "X-Msh-Version")
            }
            req.httpBody = Data(buildPercentEncodedQuery([
                ("client_id", prompt.clientID),
                ("device_code", prompt.deviceCode),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
            ]).utf8)
            guard let (data, _) = try? await session.data(for: req),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let token = json["access_token"] as? String, !token.isEmpty {
                let expiresIn = quotaNumber(json["expires_in"])
                let tokens = DirectOAuthTokens(
                    accessToken: token,
                    refreshToken: json["refresh_token"] as? String,
                    idToken: json["id_token"] as? String,
                    expiresAt: expiresIn.map { Date().addingTimeInterval($0) },
                    clientID: prompt.clientID,
                    tokenEndpoint: prompt.tokenEndpoint
                )
                let email: String
                switch prompt.provider {
                case .copilot:
                    email = (try? await fetchGitHubLogin(token: token)) ?? "copilot-user"
                case .kimi:
                    let payload = tokens.idToken.flatMap(decodeJWTPayload) ?? decodeJWTPayload(token)
                    email = (payload?["email"] as? String) ?? (payload?["sub"] as? String) ?? "kimi-account"
                case .grok:
                    let payload = tokens.idToken.flatMap(decodeJWTPayload) ?? decodeJWTPayload(token)
                    email = (payload?["email"] as? String) ?? (payload?["preferred_username"] as? String) ?? (payload?["sub"] as? String) ?? "grok-account"
                default:
                    email = "\(prompt.provider.rawIdentifier)-account"
                }
                let record = DirectAccountRecord(provider: prompt.provider, email: email)
                return (record, tokens)
            }
            let err = (json["error"] as? String ?? "").lowercased()
            if err == "authorization_pending" || err.isEmpty { continue }
            if err == "slow_down" { interval += 5; continue }
            let desc = (json["error_description"] as? String) ?? err
            throw DirectAuthError.invalidResponse("\(prompt.provider.displayName) login failed: \(desc)")
        }
        throw DirectAuthError.invalidResponse("\(prompt.provider.displayName) device login timed out.")
    }

    private func fetchGitHubLogin(token: String) async throws -> String {
        var req = URLRequest(url: URL(string: "https://api.github.com/user")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("copilot/1.0.117", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (json?["login"] as? String) ?? (json?["email"] as? String) ?? "copilot-user"
    }

    // MARK: - Local CLI Auto-Import (Codex CLI, GitHub Copilot, Gemini CLI)

    private static func isIncompatibleAPIKeyForOAuthProvider(provider: ProviderKind, token: String, credentialType: String? = nil) -> Bool {
        guard provider == .claude || provider == .codex else { return false }
        let kind = (credentialType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        if kind == "api" || kind == "apikey" { return true }
        if provider == .claude && token.hasPrefix("sk-ant-api") { return true }
        if provider == .codex && (token.hasPrefix("sk-proj-") || (token.hasPrefix("sk-") && decodeJWTPayload(token) == nil)) {
            return true
        }
        return false
    }

    private static func stripEnvOrTomlValue(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = s.first, first == "\"" || first == "'" {
            if let endIdx = s.dropFirst().firstIndex(of: first) {
                return String(s[s.index(after: s.startIndex)..<endIdx])
            }
            return s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        if let commentIdx = s.firstIndex(of: "#") {
            s = String(s[..<commentIdx])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The environment can name another folder for a tool. `allFolders` then reads the default one too: an account
    /// from there is still shared with the tool.
    func importLocalCLIAccounts(allFolders: Bool = false) -> [(record: DirectAccountRecord, tokens: DirectOAuthTokens)] {
        var imported: [(DirectAccountRecord, DirectOAuthTokens)] = []
        var seenKeyIDs: Set<String> = []
        var seenStableIDs: Set<String> = []
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment

        func markSeen(provider: ProviderKind, token: String, stableID: String? = nil) -> Bool {
            let fp = shortSHA256Hex(token, length: 8)
            if let stableID, !stableID.isEmpty, !stableID.hasPrefix("key:") {
                if !seenStableIDs.insert("\(provider.rawIdentifier):\(stableID.lowercased())").inserted {
                    return false
                }
            }
            return seenKeyIDs.insert("\(provider.rawIdentifier):key:\(fp)").inserted
        }

        func folders(_ variable: String, _ name: String) -> [URL] {
            let standard = home.appendingPathComponent(name)
            guard let path = env[variable], !path.isEmpty else { return [standard] }
            let chosen = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
            return allFolders ? [chosen, standard] : [chosen]
        }

        // 1. Codex CLI ($CODEX_HOME/auth.json or ~/.codex/auth.json)
        for folder in folders("CODEX_HOME", ".codex") {
            let codexPath = folder.appendingPathComponent("auth.json")
            if let data = try? Data(contentsOf: codexPath),
               let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                let tokObj = (json["tokens"] as? [String: Any]) ?? json
                if let access = (tokObj["access_token"] ?? tokObj["accessToken"]) as? String, !access.isEmpty,
                   !Self.isIncompatibleAPIKeyForOAuthProvider(provider: .codex, token: access) {
                    let tokens = DirectOAuthTokens(
                        accessToken: access,
                        refreshToken: (tokObj["refresh_token"] ?? tokObj["refreshToken"]) as? String,
                        idToken: (tokObj["id_token"] ?? tokObj["idToken"]) as? String,
                        expiresAt: jwtExpiry(access),
                        clientID: Self.codexClientID
                    )
                    let (email, acctID, plan) = extractCodexIdentity(from: tokens)
                    let finalAcctID = acctID ?? (tokObj["account_id"] ?? tokObj["accountId"]) as? String
                    if markSeen(provider: .codex, token: access, stableID: memberID(finalAcctID, tokens)) {
                        let record = DirectAccountRecord(
                            provider: .codex,
                            email: email ?? "codex-local",
                            accountID: finalAcctID,
                            note: "Imported from Codex CLI",
                            cachedPlan: plan,
                            importSource: "codex-cli"
                        )
                        imported.append((record, tokens))
                    }
                }
            }
        }

        // 2. GitHub Copilot (~/.config/github-copilot/hosts.json or apps.json)
        for rel in [".config/github-copilot/hosts.json", ".config/github-copilot/apps.json"] {
            let path = home.appendingPathComponent(rel)
            guard let data = try? Data(contentsOf: path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            for (hostKey, value) in json {
                guard hostKey.contains("github.com"),
                      let entry = value as? [String: Any],
                      let oauthToken = entry["oauth_token"] as? String, !oauthToken.isEmpty else { continue }
                let user = (entry["user"] as? String) ?? "copilot-local"
                guard markSeen(provider: .copilot, token: oauthToken) else { break }
                let tokens = DirectOAuthTokens(accessToken: oauthToken, refreshToken: nil, idToken: nil, expiresAt: nil, clientID: Self.copilotClientID)
                let record = DirectAccountRecord(provider: .copilot, email: user, note: "Imported from Copilot", importSource: "copilot-cli")
                imported.append((record, tokens))
                break
            }
            if imported.contains(where: { $0.0.provider == .copilot }) { break }
        }

        // 3. Gemini CLI (~/.gemini/oauth_creds.json)
        let geminiPath = home.appendingPathComponent(".gemini/oauth_creds.json")
        if let data = try? Data(contentsOf: geminiPath),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let access = (json["access_token"] ?? json["accessToken"]) as? String, !access.isEmpty,
           markSeen(provider: .gemini, token: access) {
            let idToken = (json["id_token"] ?? json["idToken"]) as? String
            let expiry = quotaDate(json["expiry_date"] ?? json["expiryDate"])
            let tokens = DirectOAuthTokens(
                accessToken: access,
                refreshToken: (json["refresh_token"] ?? json["refreshToken"]) as? String,
                idToken: idToken,
                expiresAt: expiry,
                clientID: nil
            )
            let payload = idToken.flatMap(decodeJWTPayload) ?? decodeJWTPayload(access)
            let email = (payload?["email"] as? String) ?? "gemini-local"
            let record = DirectAccountRecord(provider: .gemini, email: email, note: "Imported from Gemini CLI", importSource: "gemini-cli")
            imported.append((record, tokens))
        }

        // 4. Claude Code file fallback ($CLAUDE_CONFIG_DIR/.credentials.json or ~/.claude/.credentials.json)
        for folder in folders("CLAUDE_CONFIG_DIR", ".claude") {
            let claudeCredPath = folder.appendingPathComponent(".credentials.json")
            if let data = try? Data(contentsOf: claudeCredPath),
               let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                let oauth = (json["claudeAiOauth"] as? [String: Any]) ?? json
                if let access = (oauth["accessToken"] ?? oauth["access_token"]) as? String, !access.isEmpty,
                   !Self.isIncompatibleAPIKeyForOAuthProvider(provider: .claude, token: access),
                   markSeen(provider: .claude, token: access) {
                    let tokens = DirectOAuthTokens(
                        accessToken: access,
                        refreshToken: (oauth["refreshToken"] ?? oauth["refresh_token"]) as? String,
                        idToken: nil,
                        expiresAt: quotaDate(oauth["expiresAt"] ?? oauth["expires_at"]),
                        clientID: Self.claudeClientID
                    )
                    let email = (oauth["email"] as? String) ?? "claude-local"
                    let plan = formatPlanName((oauth["rateLimitTier"] ?? oauth["subscriptionType"]) as? String)
                    let record = DirectAccountRecord(provider: .claude, email: email, note: "Imported from Claude CLI", cachedPlan: plan, importSource: "claude-cli")
                    imported.append((record, tokens))
                }
            }
        }

        // 5. Kimi Code CLI (~/.kimi/credentials/kimi-code.json or ~/.kimi-code/credentials.json)
        for rel in [".kimi/credentials/kimi-code.json", ".kimi-code/credentials.json", ".kimi/credentials.json"] {
            let path = home.appendingPathComponent(rel)
            guard let data = try? Data(contentsOf: path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let access = (json["access_token"] ?? json["accessToken"]) as? String, !access.isEmpty else { continue }
            guard markSeen(provider: .kimi, token: access) else { break }
            let tokens = DirectOAuthTokens(
                accessToken: access,
                refreshToken: (json["refresh_token"] ?? json["refreshToken"]) as? String,
                idToken: (json["id_token"] ?? json["idToken"]) as? String,
                expiresAt: quotaDate(json["expires_at"] ?? json["expiresAt"]),
                clientID: Self.kimiClientID,
                tokenEndpoint: Self.kimiTokenURL
            )
            let payload = tokens.idToken.flatMap(decodeJWTPayload) ?? decodeJWTPayload(access)
            let email = (payload?["email"] as? String) ?? (payload?["sub"] as? String) ?? "kimi-local"
            let record = DirectAccountRecord(provider: .kimi, email: email, note: "Imported from Kimi CLI", importSource: "kimi-cli")
            imported.append((record, tokens))
            break
        }

        // 6. OpenCode (~/.local/share/opencode/auth.json or ~/.config/opencode/auth.json)
        for rel in [".local/share/opencode/auth.json", ".config/opencode/auth.json"] {
            let path = home.appendingPathComponent(rel)
            guard let data = try? Data(contentsOf: path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var foundInFile = 0
            for (rawKey, rawVal) in json.sorted(by: { $0.key < $1.key }) {
                guard let entry = rawVal as? [String: Any] else { continue }
                let token = ((entry["access"] ?? entry["access_token"] ?? entry["key"] ?? entry["apiKey"]) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let token, !token.isEmpty else { continue }
                let lowerKey = rawKey.lowercased()
                guard ["opencode-go", "opencode_go", "openrouter", "deepseek", "claude", "anthropic", "codex", "openai", "openai-codex"].contains(lowerKey) else {
                    continue
                }
                let provider = ProviderKind(rawProvider: lowerKey)
                let credType = entry["type"] as? String
                if Self.isIncompatibleAPIKeyForOAuthProvider(provider: provider, token: token, credentialType: credType) {
                    continue
                }
                let fp = shortSHA256Hex(token, length: 8)
                let keyID = "key:\(fp)"
                let refresh = (entry["refresh"] ?? entry["refresh_token"]) as? String
                let expires = quotaDate(entry["expires"] ?? entry["expires_at"])
                let tokens = DirectOAuthTokens(
                    accessToken: token,
                    refreshToken: refresh,
                    idToken: nil,
                    expiresAt: expires,
                    clientID: provider == .claude ? Self.claudeClientID : (provider == .codex ? Self.codexClientID : nil)
                )
                let codexIdentity = provider == .codex ? extractCodexIdentity(from: tokens) : (nil, nil, nil)
                let accountID = codexIdentity.1 ?? keyID
                guard markSeen(provider: provider, token: token, stableID: memberID(codexIdentity.1, tokens)) else { continue }
                let payload = decodeJWTPayload(token)
                let isOpenCodeGo = lowerKey.contains("opencode-go") || lowerKey.contains("opencode_go")
                let defaultLabel: String = isOpenCodeGo
                    ? "opencode-go · \(fp.prefix(4))"
                    : "\(provider.rawIdentifier) · \(fp.prefix(4))"
                let email = (entry["email"] as? String)
                    ?? codexIdentity.0
                    ?? (payload?["email"] as? String)
                    ?? defaultLabel
                let plan = isOpenCodeGo ? "Go" : codexIdentity.2
                let record = DirectAccountRecord(
                    provider: provider,
                    email: email,
                    accountID: accountID,
                    note: "Imported from OpenCode",
                    cachedPlan: plan,
                    importSource: "opencode:\(lowerKey)"
                )
                imported.append((record, tokens))
                foundInFile += 1
            }
            if foundInFile > 0 { break }
        }

        // 7. OMP / Oh My Pi (~/.omp/agent/agent.db — active auth_credentials & Devin usage_history)
        let ompAccounts = importOMPAccounts(home: home, seenKeyIDs: &seenKeyIDs, seenStableIDs: &seenStableIDs)
        imported.append(contentsOf: ompAccounts)

        // 7b. Hermes (~/.hermes/auth.json & ~/.hermes/profiles/*/auth.json — providers & credential_pool)
        imported.append(contentsOf: importHermesAccounts(home: home, seenKeyIDs: &seenKeyIDs, seenStableIDs: &seenStableIDs))

        // 7c. Pi (~/.pi/agent/auth.json or ~/.pi/auth.json)
        imported.append(contentsOf: importPiAccounts(home: home, seenKeyIDs: &seenKeyIDs, seenStableIDs: &seenStableIDs))

        // 8. Z.ai / ZCode (~/.zcode/v2/credentials.json plaintext fallback, ~/.agents/.glm.env, or GLM_API_KEY / ZAI_API_KEY)
        var zcodeKey: String? = nil
        var zcodeNote = "Imported from Z.ai / ZCode"
        for rel in [".zcode/v2/credentials.json", ".zcode/credentials.json"] {
            let path = home.appendingPathComponent(rel)
            guard let data = try? Data(contentsOf: path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let k = (json["api_key"] ?? json["apiKey"] ?? json["token"] ?? json["access_token"]) as? String, !k.isEmpty {
                zcodeKey = k
                zcodeNote = "Imported from ZCode CLI"
                break
            }
        }
        if zcodeKey == nil,
           let envText = try? String(contentsOf: home.appendingPathComponent(".agents/.glm.env"), encoding: .utf8) {
            for line in envText.components(separatedBy: .newlines) {
                var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("export ") {
                    trimmed = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !trimmed.hasPrefix("#"),
                      let eq = trimmed.firstIndex(of: "=") else { continue }
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let v = Self.stripEnvOrTomlValue(String(trimmed[trimmed.index(after: eq)...]))
                if (k == "GLM_API_KEY" || k == "ZAI_API_KEY"), !v.isEmpty {
                    zcodeKey = v
                    zcodeNote = "Imported from ~/.agents/.glm.env"
                    break
                }
            }
        }
        if zcodeKey == nil {
            if let k = (env["GLM_API_KEY"] ?? env["ZAI_API_KEY"])?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
                zcodeKey = k
                zcodeNote = "Imported from env"
            }
        }
        if let zcodeKey, markSeen(provider: .zcode, token: zcodeKey) {
            let fp = shortSHA256Hex(zcodeKey, length: 8)
            let tokens = DirectOAuthTokens(accessToken: zcodeKey)
            let record = DirectAccountRecord(provider: .zcode, email: "z.ai-coding-plan", accountID: "key:\(fp)", note: zcodeNote, importSource: "zcode-local")
            imported.append((record, tokens))
        }

        // 9. Devin CLI (~/.local/share/devin/credentials.toml, ~/.config/devin/config.json, or DEVIN_API_KEY)
        // The CLI login can be a different account from the OMP-synced one, so it is
        // always imported; identical keys are still dropped by markSeen below.
        do {
            var devinToken: String? = nil
            var devinNote = "Imported from Devin CLI"
            let devinToml = home.appendingPathComponent(".local/share/devin/credentials.toml")
            if let text = try? String(contentsOf: devinToml, encoding: .utf8) {
                for line in text.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else { continue }
                    let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let v = Self.stripEnvOrTomlValue(String(trimmed[trimmed.index(after: eq)...]))
                    if ["api_key", "windsurf_api_key", "token", "access_token", "session_token"].contains(k), !v.isEmpty {
                        devinToken = v
                        break
                    }
                }
            }
            if devinToken == nil,
               let data = try? Data(contentsOf: home.appendingPathComponent(".config/devin/config.json")),
               let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let k = (json["api_key"] ?? json["apiKey"] ?? json["windsurf_api_key"] ?? json["token"] ?? json["access_token"]) as? String, !k.isEmpty {
                devinToken = k
            }
            if devinToken == nil,
               let k = env["DEVIN_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
                devinToken = k
                devinNote = "Imported from DEVIN_API_KEY"
            }
            if let devinToken, markSeen(provider: .devin, token: devinToken) {
                let fp = shortSHA256Hex(devinToken, length: 8)
                let tokens = DirectOAuthTokens(accessToken: devinToken)
                let record = DirectAccountRecord(provider: .devin, email: "devin-cli · \(fp.prefix(4))", accountID: "key:\(fp)", note: devinNote, importSource: "devin-cli")
                imported.append((record, tokens))
            }
        }

        return imported
    }

    private func importOMPAccounts(home: URL, seenKeyIDs: inout Set<String>, seenStableIDs: inout Set<String>) -> [(record: DirectAccountRecord, tokens: DirectOAuthTokens)] {
        let dbURL = home.appendingPathComponent(".omp/agent/agent.db")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        var imported: [(record: DirectAccountRecord, tokens: DirectOAuthTokens)] = []
        var activeDevinCredCount = 0

        let credSQL = "SELECT id, provider, credential_type, data FROM auth_credentials WHERE disabled_cause IS NULL ORDER BY id ASC"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, credSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let provPtr = sqlite3_column_text(stmt, 1),
                      let dataPtr = sqlite3_column_text(stmt, 3) else { continue }
                let rowID = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let rawProvider = String(cString: provPtr).lowercased()
                let credType = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
                let rawJSON = String(cString: dataPtr)
                guard let data = rawJSON.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }

                if rawProvider == "devin" {
                    activeDevinCredCount += 1
                    continue
                }

                guard ["opencode-go", "opencode_go", "openrouter", "deepseek", "anthropic", "openai-codex"].contains(rawProvider) else {
                    continue
                }
                let provider = ProviderKind(rawProvider: rawProvider)
                let token = ((obj["key"] ?? obj["access"] ?? obj["access_token"]) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let token, !token.isEmpty else { continue }
                if Self.isIncompatibleAPIKeyForOAuthProvider(provider: provider, token: token, credentialType: credType) {
                    continue
                }
                let fp = shortSHA256Hex(token, length: 8)
                let keyID = "key:\(fp)"
                let refresh = (obj["refresh"] ?? obj["refresh_token"]) as? String
                let expires = quotaDate(obj["expires"] ?? obj["expires_at"])
                let tokens = DirectOAuthTokens(
                    accessToken: token,
                    refreshToken: refresh,
                    idToken: nil,
                    expiresAt: expires,
                    clientID: provider == .claude ? Self.claudeClientID : (provider == .codex ? Self.codexClientID : nil)
                )
                let (_, codexAID, codexPlan) = provider == .codex ? extractCodexIdentity(from: tokens) : (nil, nil, nil)
                let accountIDHint = (obj["accountId"] as? String) ?? codexAID
                let orgID = (obj["orgId"] as? String)?.lowercased()
                if let stableID = memberID(accountIDHint, tokens), !stableID.isEmpty, !stableID.hasPrefix("key:") {
                    // One Claude login has separate limits in each organization.
                    let organization = provider == .claude ? orgID.map { ":" + $0 } ?? "" : ""
                    guard seenStableIDs.insert("\(provider.rawIdentifier):\(stableID.lowercased())\(organization)").inserted else { continue }
                }
                guard seenKeyIDs.insert("\(provider.rawIdentifier):\(keyID)").inserted else { continue }

                let payload = decodeJWTPayload(token)
                let isOpenCodeGo = rawProvider == "opencode-go" || rawProvider == "opencode_go"
                let label: String = {
                    if let email = (obj["email"] as? String) ?? (payload?["email"] as? String), !email.isEmpty {
                        return email
                    }
                    if isOpenCodeGo { return "opencode-go · \(fp.prefix(4))" }
                    return "\(provider.rawIdentifier) · \(fp.prefix(4))"
                }()
                let accountID = accountIDHint ?? keyID
                let plan = isOpenCodeGo ? "Go" : codexPlan
                let record = DirectAccountRecord(
                    provider: provider,
                    email: label,
                    accountID: accountID,
                    organizationID: orgID,
                    note: "Imported from OMP",
                    cachedPlan: plan,
                    importSource: "omp:\(rowID)"
                )
                imported.append((record, tokens))
            }
        }

        // Import Devin accounts tracked in OMP usage_history (deduplicated by email before applying active limit)
        if activeDevinCredCount > 0 {
            let devinSQL = """
                SELECT account_key, MAX(email) AS email, MAX(recorded_at) AS latest_ts
                FROM usage_history
                WHERE provider = 'devin' AND account_key IS NOT NULL AND account_key != ''
                GROUP BY account_key
                ORDER BY latest_ts DESC
                """
            var dStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, devinSQL, -1, &dStmt, nil) == SQLITE_OK, let dStmt {
                defer { sqlite3_finalize(dStmt) }
                var seenDevinEmails: Set<String> = []
                var devinAdded = 0
                while sqlite3_step(dStmt) == SQLITE_ROW && devinAdded < activeDevinCredCount {
                    guard let keyPtr = sqlite3_column_text(dStmt, 0) else { continue }
                    let accountKey = String(cString: keyPtr)
                    let emailCol = sqlite3_column_text(dStmt, 1).map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    if let emailCol, !emailCol.isEmpty {
                        guard seenDevinEmails.insert(emailCol.lowercased()).inserted else { continue }
                    }
                    let suffix: String = {
                        if let range = accountKey.range(of: "secret:") {
                            return String(accountKey[range.upperBound...].prefix(4))
                        }
                        return String(shortSHA256Hex(accountKey, length: 4))
                    }()
                    let label = (emailCol?.isEmpty == false) ? emailCol! : "devin · \(suffix)"
                    let record = DirectAccountRecord(
                        provider: .devin,
                        email: label,
                        accountID: accountKey,
                        note: "Synced from OMP",
                        cachedPlan: "Devin",
                        importSource: "omp:devin:\(accountKey)"
                    )
                    let tokens = DirectOAuthTokens(accessToken: "omp-usage-sync")
                    imported.append((record, tokens))
                    devinAdded += 1
                }
            }
        }

        return imported
    }

    private func importHermesAccounts(home: URL, seenKeyIDs: inout Set<String>, seenStableIDs: inout Set<String>) -> [(record: DirectAccountRecord, tokens: DirectOAuthTokens)] {
        let fm = FileManager.default
        let hermesRoot = home.appendingPathComponent(".hermes")
        guard fm.fileExists(atPath: hermesRoot.path) else { return [] }

        var authFiles: [(profile: String, url: URL)] = []
        let mainAuth = hermesRoot.appendingPathComponent("auth.json")
        if fm.fileExists(atPath: mainAuth.path) {
            authFiles.append(("default", mainAuth))
        }
        let profilesDir = hermesRoot.appendingPathComponent("profiles")
        if let children = try? fm.contentsOfDirectory(at: profilesDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for dir in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let authURL = dir.appendingPathComponent("auth.json")
                if fm.fileExists(atPath: authURL.path) {
                    authFiles.append((dir.lastPathComponent, authURL))
                }
            }
        }

        let supported: Set<String> = ["openai-codex", "codex", "anthropic", "claude", "opencode-go", "opencode_go", "copilot", "github-copilot", "openrouter", "deepseek"]
        var imported: [(record: DirectAccountRecord, tokens: DirectOAuthTokens)] = []

        func ingest(rawProvider: String, token: String, refresh: String?, idToken: String?, expires: Date?, emailHint: String?, accountIDHint: String?, credType: String?, sourceTag: String, profile: String) {
            let lower = rawProvider.lowercased()
            guard supported.contains(lower), !token.isEmpty else { return }
            let provider = ProviderKind(rawProvider: lower)
            if Self.isIncompatibleAPIKeyForOAuthProvider(provider: provider, token: token, credentialType: credType) {
                return
            }
            let fp = shortSHA256Hex(token, length: 8)
            let keyID = "key:\(fp)"
            let tokens = DirectOAuthTokens(
                accessToken: token,
                refreshToken: refresh,
                idToken: idToken,
                expiresAt: expires,
                clientID: provider == .claude ? Self.claudeClientID : (provider == .codex ? Self.codexClientID : nil)
            )
            let (codexEmail, codexAID, codexPlan) = provider == .codex ? extractCodexIdentity(from: tokens) : (nil, nil, nil)
            let stableID = accountIDHint ?? codexAID
            if let seenID = memberID(stableID, tokens), !seenID.isEmpty, !seenID.hasPrefix("key:") {
                guard seenStableIDs.insert("\(provider.rawIdentifier):\(seenID.lowercased())").inserted else { return }
            }
            guard seenKeyIDs.insert("\(provider.rawIdentifier):\(keyID)").inserted else { return }

            let payload = idToken.flatMap(decodeJWTPayload) ?? decodeJWTPayload(token)
            let isOpenCodeGo = lower.contains("opencode-go") || lower.contains("opencode_go")
            let trimmedHint = emailHint?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label: String = {
                if let e = codexEmail ?? (payload?["email"] as? String), !e.isEmpty { return e }
                if let e = trimmedHint, !e.isEmpty { return e }
                if isOpenCodeGo { return "opencode-go · \(fp.prefix(4))" }
                return "\(provider.rawIdentifier) · \(fp.prefix(4))"
            }()
            let note = profile == "default" ? "Imported from Hermes" : "Imported from Hermes (\(profile))"
            let plan = isOpenCodeGo ? "Go" : codexPlan
            let record = DirectAccountRecord(
                provider: provider,
                email: label,
                accountID: stableID ?? keyID,
                note: note,
                cachedPlan: plan,
                importSource: sourceTag
            )
            imported.append((record, tokens))
        }

        for (profile, url) in authFiles {
            guard let data = try? Data(contentsOf: url),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }

            if let providers = json["providers"] as? [String: Any] {
                for (rawKey, rawVal) in providers.sorted(by: { $0.key < $1.key }) {
                    guard let entry = rawVal as? [String: Any] else { continue }
                    let tokObj = (entry["tokens"] as? [String: Any]) ?? entry
                    guard let token = ((tokObj["access_token"] ?? tokObj["accessToken"] ?? tokObj["access"] ?? tokObj["key"] ?? tokObj["apiKey"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !token.isEmpty else { continue }
                    let refresh = (tokObj["refresh_token"] ?? tokObj["refreshToken"] ?? tokObj["refresh"]) as? String
                    let idToken = (tokObj["id_token"] ?? tokObj["idToken"]) as? String
                    let expires = quotaDate(tokObj["expires_at"] ?? tokObj["expiresAt"] ?? tokObj["expires"]) ?? jwtExpiry(token)
                    let aid = (tokObj["account_id"] ?? tokObj["accountId"]) as? String
                    let emailHint = (entry["email"] ?? entry["label"]) as? String
                    let credType = (entry["type"] ?? tokObj["type"]) as? String
                    ingest(rawProvider: rawKey, token: token, refresh: refresh, idToken: idToken, expires: expires, emailHint: emailHint, accountIDHint: aid, credType: credType, sourceTag: "hermes:\(profile):\(rawKey)", profile: profile)
                }
            }

            if let pool = json["credential_pool"] as? [String: Any] {
                for (rawKey, rawList) in pool.sorted(by: { $0.key < $1.key }) {
                    guard let items = rawList as? [[String: Any]] else { continue }
                    for (idx, item) in items.enumerated() {
                        guard let token = ((item["access_token"] ?? item["accessToken"] ?? item["access"] ?? item["key"] ?? item["apiKey"] ?? item["api_key"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !token.isEmpty else { continue }
                        let refresh = (item["refresh_token"] ?? item["refreshToken"] ?? item["refresh"]) as? String
                        let idToken = (item["id_token"] ?? item["idToken"]) as? String
                        let expires = quotaDate(item["expires_at"] ?? item["expiresAt"] ?? item["expires"]) ?? jwtExpiry(token)
                        let aid = (item["account_id"] ?? item["accountId"]) as? String
                        let itemID = (item["id"] as? String) ?? "\(idx)"
                        let emailHint = (item["email"] ?? item["label"]) as? String
                        let credType = item["type"] as? String
                        ingest(rawProvider: rawKey, token: token, refresh: refresh, idToken: idToken, expires: expires, emailHint: emailHint, accountIDHint: aid, credType: credType, sourceTag: "hermes:\(profile):\(rawKey):\(itemID)", profile: profile)
                    }
                }
            }
        }
        return imported
    }

    private func importPiAccounts(home: URL, seenKeyIDs: inout Set<String>, seenStableIDs: inout Set<String>) -> [(record: DirectAccountRecord, tokens: DirectOAuthTokens)] {
        let supported: Set<String> = ["anthropic", "claude", "openai-codex", "codex", "opencode-go", "opencode_go", "github-copilot", "copilot", "openrouter", "deepseek"]
        var imported: [(record: DirectAccountRecord, tokens: DirectOAuthTokens)] = []
        for rel in [".pi/agent/auth.json", ".pi/auth.json"] {
            let path = home.appendingPathComponent(rel)
            guard let data = try? Data(contentsOf: path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var foundInFile = 0
            for (rawKey, rawVal) in json.sorted(by: { $0.key < $1.key }) {
                let lower = rawKey.lowercased()
                guard supported.contains(lower), let entry = rawVal as? [String: Any] else { continue }
                guard let token = ((entry["access"] ?? entry["access_token"] ?? entry["key"] ?? entry["apiKey"]) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !token.isEmpty else { continue }
                let provider = ProviderKind(rawProvider: lower)
                let credType = entry["type"] as? String
                if Self.isIncompatibleAPIKeyForOAuthProvider(provider: provider, token: token, credentialType: credType) {
                    continue
                }
                let fp = shortSHA256Hex(token, length: 8)
                let keyID = "key:\(fp)"
                let refresh = (entry["refresh"] ?? entry["refresh_token"]) as? String
                let expires = quotaDate(entry["expires"] ?? entry["expires_at"]) ?? jwtExpiry(token)
                let tokens = DirectOAuthTokens(
                    accessToken: token,
                    refreshToken: refresh,
                    idToken: nil,
                    expiresAt: expires,
                    clientID: provider == .claude ? Self.claudeClientID : (provider == .codex ? Self.codexClientID : nil)
                )
                let (codexEmail, codexAID, codexPlan) = provider == .codex ? extractCodexIdentity(from: tokens) : (nil, nil, nil)
                if let seenID = memberID(codexAID, tokens), !seenID.isEmpty, !seenID.hasPrefix("key:") {
                    guard seenStableIDs.insert("\(provider.rawIdentifier):\(seenID.lowercased())").inserted else { continue }
                }
                guard seenKeyIDs.insert("\(provider.rawIdentifier):\(keyID)").inserted else { continue }
                let payload = decodeJWTPayload(token)
                let isOpenCodeGo = lower.contains("opencode-go") || lower.contains("opencode_go")
                let label = (entry["email"] as? String)
                    ?? codexEmail
                    ?? (payload?["email"] as? String)
                    ?? (isOpenCodeGo ? "opencode-go · \(fp.prefix(4))" : "\(provider.rawIdentifier) · \(fp.prefix(4))")
                let plan = isOpenCodeGo ? "Go" : codexPlan
                let record = DirectAccountRecord(
                    provider: provider,
                    email: label,
                    accountID: codexAID ?? keyID,
                    note: "Imported from Pi",
                    cachedPlan: plan,
                    importSource: "pi:\(lower)"
                )
                imported.append((record, tokens))
                foundInFile += 1
            }
            if foundInFile > 0 { break }
        }
        return imported
    }

    func readOMPUsageQuota(provider: String, accountKey: String?, now: Date = Date()) -> AccountQuota? {
        let dbURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".omp/agent/agent.db")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        let targetKey: String? = {
            if let accountKey, !accountKey.isEmpty, !accountKey.hasPrefix("key:") {
                return accountKey
            }
            let latestKeySQL = "SELECT account_key FROM usage_history WHERE provider = ? ORDER BY recorded_at DESC LIMIT 1"
            var kStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, latestKeySQL, -1, &kStmt, nil) == SQLITE_OK, let kStmt else { return nil }
            defer { sqlite3_finalize(kStmt) }
            _ = provider.withCString { sqlite3_bind_text(kStmt, 1, $0, -1, Self.sqliteTransient) }
            guard sqlite3_step(kStmt) == SQLITE_ROW, let ptr = sqlite3_column_text(kStmt, 0) else { return nil }
            return String(cString: ptr)
        }()
        guard let targetKey, !targetKey.isEmpty else { return nil }

        let sql = """
            SELECT u.label, u.window_label, u.used_fraction, u.resets_at, u.recorded_at
            FROM usage_history u
            INNER JOIN (
                SELECT limit_id, MAX(recorded_at) AS max_ts
                FROM usage_history
                WHERE provider = ? AND account_key = ?
                GROUP BY limit_id
            ) m ON u.limit_id = m.limit_id AND u.recorded_at = m.max_ts
            WHERE u.provider = ? AND u.account_key = ?
            ORDER BY u.recorded_at DESC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        provider.withCString {
            sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 3, $0, -1, Self.sqliteTransient)
        }
        targetKey.withCString {
            sqlite3_bind_text(stmt, 2, $0, -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 4, $0, -1, Self.sqliteTransient)
        }

        var windows: [QuotaWindow] = []
        var latestRecorded: Date?
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard sqlite3_column_type(stmt, 2) != SQLITE_NULL else { continue }
            let rawLabel = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
                ?? sqlite3_column_text(stmt, 1).map { String(cString: $0) }
                ?? "Quota"
            let usedFraction = sqlite3_column_double(stmt, 2)
            let rawResetMs = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? 0.0 : sqlite3_column_double(stmt, 3)
            let resetDate: Date? = rawResetMs > 0 ? Date(timeIntervalSince1970: rawResetMs / 1000.0) : nil
            let recordedMs = sqlite3_column_double(stmt, 4)
            if recordedMs > 0 {
                let recordedDate = Date(timeIntervalSince1970: recordedMs / 1000.0)
                if latestRecorded == nil || recordedDate > latestRecorded! {
                    latestRecorded = recordedDate
                }
            }

            let lower = rawLabel.lowercased()
            let (label, duration): (String, TimeInterval?) = {
                if lower.contains("daily") { return ("Daily", 86_400) }
                if lower.contains("weekly") { return ("Weekly", 604_800) }
                if lower.contains("5 hour") || lower == "5h" { return ("5h", 18_000) }
                if lower.contains("monthly") { return ("Monthly", 2_592_000) }
                return (rawLabel, nil)
            }()
            // If reset already passed since OMP recorded it, treat window as refreshed (100% left)
            let effectiveRemaining: Double = {
                if let resetDate, resetDate <= now { return 100 }
                return min(100, max(0, (1.0 - usedFraction) * 100.0))
            }()
            let effectiveReset = (resetDate != nil && resetDate! <= now) ? nil : resetDate
            if !windows.contains(where: { $0.label.lowercased() == label.lowercased() }) {
                windows.append(QuotaWindow(label: label, remaining: effectiveRemaining, reset: effectiveReset, duration: duration))
            }
        }
        guard !windows.isEmpty else { return nil }
        // Keep primary quota windows first (Daily, Weekly, then credits)
        windows.sort { a, b in
            let order: [String: Int] = ["5h": 0, "daily": 1, "weekly": 2, "monthly": 3]
            return (order[a.label.lowercased()] ?? 10) < (order[b.label.lowercased()] ?? 10)
        }
        let syncedText: String? = latestRecorded.map { "OMP · \(shortDuration(max(0, now.timeIntervalSince($0)))) ago" }
        let planName = provider.lowercased() == "devin" ? "Devin" : provider.capitalized
        return AccountQuota(windows: windows, plan: planName, balance: syncedText)
    }

    func makeTokenAccount(provider: ProviderKind, token: String, label: String?) -> (record: DirectAccountRecord, tokens: DirectOAuthTokens) {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = DirectOAuthTokens(accessToken: trimmedToken)
        let fp = shortSHA256Hex(trimmedToken, length: 8)
        let payload = decodeJWTPayload(trimmedToken)
        let codexIdentity = provider == .codex ? extractCodexIdentity(from: tokens) : (nil, nil, nil)
        let email = (trimmedLabel?.isEmpty == false ? trimmedLabel! : nil)
            ?? codexIdentity.0
            ?? (payload?["email"] as? String)
            ?? "\(provider.rawIdentifier) · \(fp.prefix(4))"
        let accountID = codexIdentity.1 ?? "key:\(fp)"
        let record = DirectAccountRecord(provider: provider, email: email, accountID: accountID, note: "Direct API / Token", cachedPlan: codexIdentity.2)
        return (record, tokens)
    }

    /// Reads non-secret server URLs and roles from existing CLIProxyAPI-Statusbar and codex-lb-statusbar
    /// UserDefaults plists for 1-click setup migration. Never accesses other apps' Keychain items.
    func discoverLegacyStatusBarServers() -> [LegacyServerCandidate] {
        let prefsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        var found: [LegacyServerCandidate] = []

        let cpaPlist = prefsDir.appendingPathComponent("io.smlee.cliproxyapi.statusbar.plist")
        if let dict = NSDictionary(contentsOf: cpaPlist) as? [String: Any],
           let rawURL = dict["cliProxyStatusbar.dashboardURL"] as? String,
           let normalized = normalizeServerURL(rawURL) {
            found.append(LegacyServerCandidate(
                kind: .easyCLIProxyAPI,
                name: "CLIProxyAPI",
                baseURL: normalized,
                loginRole: "admin",
                sourceApp: "CLIProxyAPI-Statusbar"
            ))
        }

        let codexPlist = prefsDir.appendingPathComponent("local.codex-lb.statusbar.plist")
        if let dict = NSDictionary(contentsOf: codexPlist) as? [String: Any],
           let rawURL = dict["codexLBBaseURL"] as? String,
           let normalized = normalizeServerURL(rawURL) {
            let rolesMap = dict["codexLBLoginRolesByURL"] as? [String: String] ?? [:]
            let role = rolesMap[rawURL] ?? rolesMap[normalized] ?? "admin"
            found.append(LegacyServerCandidate(
                kind: .codexLB,
                name: "codex-lb",
                baseURL: normalized,
                loginRole: role,
                sourceApp: "codex-lb-statusbar"
            ))
        }

        return found
    }

    // MARK: - Smart Server Auto-Detection (Zero-Guessing URL Probe)

    /// Probes a URL to automatically detect whether it hosts EasyCLIProxyAPI or codex-lb,
    /// whether authentication is required, and a clean suggested display name.
    func probeServerURL(_ rawURL: String, timeout: TimeInterval = 2.5, includingParents: Bool = true) async -> DetectedServerInfo? {
        guard var parts = normalizeServerURL(rawURL).flatMap(URLComponents.init(string:)) else { return nil }
        // An address copied from the browser has a page path, query or fragment behind the server root.
        parts.query = nil
        parts.fragment = nil
        while true {
            if let url = parts.string, let info = await probeServerRoot(url, timeout: timeout) { return info }
            guard includingParents, let slash = parts.path.lastIndex(of: "/") else { return nil }
            parts.path = String(parts.path[..<slash])
        }
    }

    private func probeServerRoot(_ rawURL: String, timeout: TimeInterval) async -> DetectedServerInfo? {
        guard let normalized = normalizeServerURL(rawURL), let base = URL(string: normalized) else { return nil }
        let host = base.host ?? "Server"
        let isLocal = ["127.0.0.1", "localhost", "::1"].contains(host.lowercased())

        let cfg = session.configuration
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 1
        let probeSession = URLSession(configuration: cfg)
        defer { probeSession.invalidateAndCancel() }

        @Sendable func fetch(_ path: String) async -> (Int, Data?, HTTPURLResponse?) {
            guard let url = joinServerURL(base, path) else { return (0, nil, nil) }
            var req = URLRequest(url: url)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await probeSession.data(for: req),
                  let http = resp as? HTTPURLResponse else { return (0, nil, nil) }
            return (http.statusCode, data, http)
        }

        async let cpaCheck = fetch("/api/auth/status")
        async let lbCheck = fetch("/api/dashboard-auth/session")

        let (cpaCode, cpaData, _) = await cpaCheck
        if (200..<300).contains(cpaCode),
           let cpaData,
           let cpaJSON = (try? JSONSerialization.jsonObject(with: cpaData)) as? [String: Any],
           (cpaJSON["authRequired"] != nil || cpaJSON["authenticated"] != nil) {
            let authReq = cpaJSON["authRequired"] as? Bool ?? true
            let ver = cpaJSON["version"] as? String
            let name = isLocal ? "Local CLIProxyAPI" : "CLIProxyAPI (\(host))"
            return DetectedServerInfo(
                kind: .easyCLIProxyAPI,
                baseURL: normalized,
                suggestedName: name,
                authRequired: authReq,
                guestAvailable: false,
                version: ver
            )
        }

        let (lbCode, lbData, lbHTTP) = await lbCheck
        if (200..<300).contains(lbCode),
           let lbData,
           let lbJSON = (try? JSONSerialization.jsonObject(with: lbData)) as? [String: Any],
           (lbJSON["authenticated"] != nil || lbJSON["guestAccessEnabled"] != nil || lbJSON["passwordRequired"] != nil) {
            let alreadyAuthed = lbJSON["authenticated"] as? Bool == true
            let guest = lbJSON["guestAccessEnabled"] as? Bool == true
            let authReq = !alreadyAuthed
            let ver = lbHTTP?.value(forHTTPHeaderField: "X-App-Version")
            let name = isLocal ? "Local codex-lb" : "codex-lb (\(host))"
            return DetectedServerInfo(
                kind: .codexLB,
                baseURL: normalized,
                suggestedName: name,
                authRequired: authReq,
                guestAvailable: guest,
                version: ver
            )
        }
        return nil
    }

    /// Quickly scans standard local loopback ports for live EasyCLIProxyAPI and codex-lb instances.
    func scanLocalLoopbackServers() async -> [DetectedServerInfo] {
        let candidates = [
            "http://127.0.0.1:9317",
            "http://127.0.0.1:2455",
            "http://127.0.0.1:8000",
        ]
        var detected: [DetectedServerInfo] = []
        await withTaskGroup(of: DetectedServerInfo?.self) { group in
            for url in candidates {
                group.addTask { await self.probeServerURL(url, timeout: 1.2) }
            }
            for await item in group {
                if let item { detected.append(item) }
            }
        }
        return detected.sorted { $0.baseURL < $1.baseURL }
    }

    // MARK: - Token Refresh

    enum SharedTokenDecision: Equatable {
        case useCurrent
        case adopt(DirectOAuthTokens)
        case expired
        case refreshSelf
    }

    static func sharedTokenDecision(
        current: DirectOAuthTokens,
        isShared: Bool,
        latest: DirectOAuthTokens?,
        forceRefresh: Bool,
        now: Date = Date()
    ) -> SharedTokenDecision {
        guard isShared else { return .refreshSelf }
        if let latest, latest.accessToken != current.accessToken,
           (latest.expiresAt.map { $0 > now } ?? true) {
            return .adopt(latest)
        }
        if forceRefresh || (current.expiresAt.map { $0 <= now } ?? false) { return .expired }
        return .useCurrent
    }

    func validTokens(for record: DirectAccountRecord, forceRefresh: Bool = false) async throws -> DirectOAuthTokens {
        let current: DirectOAuthTokens
        let isOMPDevin = record.provider == .devin && (record.importSource?.hasPrefix("omp") == true || record.note?.contains("OMP") == true)
        if let fileTokens = PoolBarKeychain.readActiveOnlyJSON(DirectOAuthTokens.self, account: Self.tokenKey(for: record.id)) {
            current = fileTokens
        } else if isOMPDevin {
            let syncTokens = DirectOAuthTokens(accessToken: "omp-usage-sync")
            saveTokens(syncTokens, for: record.id)
            current = syncTokens
        } else if record.importSource != nil,
                  let reimported = importLocalCLIAccounts(allFolders: true).first(where: { directAccountMatches(existing: record, incoming: $0.record) })?.tokens {
            saveTokens(reimported, for: record.id)
            current = reimported
        } else if let migrated = loadTokens(for: record.id) {
            current = migrated
        } else {
            throw DirectAuthError.missingTokens
        }
        let needsRefresh = forceRefresh || (current.expiresAt.map { $0.timeIntervalSinceNow < 300 } ?? false)
        guard needsRefresh else { return current }
        let shared = Self.sharedLocalCredential(for: record, current: current, local: importLocalCLIAccounts(allFolders: true))
        switch Self.sharedTokenDecision(current: current, isShared: shared.isShared, latest: shared.latest, forceRefresh: forceRefresh) {
        case .useCurrent:
            return current
        case .adopt(let latest):
            saveTokens(latest, for: record.id, replacing: true)
            return latest
        case .expired:
            let tool = localToolName(for: shared.source ?? record.importSource)
            throw DirectAuthError.sharedSessionExpired("\(record.provider.displayName) sign-in is shared with \(tool) and has expired. Use \(tool) once to refresh it, or sign in to PoolBar directly.")
        case .refreshSelf:
            guard let refresh = current.refreshToken, !refresh.isEmpty else {
                if forceRefresh {
                    throw DirectAuthError.authExpired("\(record.provider.displayName) session expired — sign in again.")
                }
                return current
            }
            return try await refreshSingleFlight(record: record, usedRefreshToken: refresh)
        }
    }

    /// The local tool's copy of an imported account's credential. `isShared` means PoolBar must not refresh it itself.
    static func sharedLocalCredential(
        for record: DirectAccountRecord,
        current: DirectOAuthTokens,
        local: [(record: DirectAccountRecord, tokens: DirectOAuthTokens)]
    ) -> (isShared: Bool, latest: DirectOAuthTokens?, source: String?) {
        guard let owned = record.importSource else { return (false, nil, nil) }
        let compatible = local.filter { directAccountIdentitiesCompatible($0.record, record) }
        var candidates = compatible.filter { entry in
            entry.record.importSource.map { importSourcesMatch(owned, $0) } ?? false
        }
        // The import keeps one copy per account across tools, so the owning tool's copy can hide behind another tool's.
        if candidates.isEmpty, let id = stableAccountID(record) {
            candidates = compatible.filter { stableAccountID($0.record) == id }
        }
        if candidates.isEmpty { return (false, nil, nil) }
        if candidates.count == 1 { return (true, candidates[0].tokens, candidates[0].record.importSource) }
        let mine = candidates.first { entry in
            entry.tokens.accessToken == current.accessToken
                || (entry.tokens.refreshToken != nil && entry.tokens.refreshToken == current.refreshToken)
        }
        return (true, mine?.tokens, mine?.record.importSource)
    }

    private func localToolName(for source: String?) -> String {
        guard let source else { return "the local CLI" }
        if source.hasPrefix("opencode") { return "OpenCode" }
        if source.hasPrefix("omp") { return "OMP" }
        if source.hasPrefix("hermes") { return "Hermes" }
        if source.hasPrefix("pi") { return "Pi" }
        switch source {
        case "codex-cli": return "Codex CLI"
        case "claude-cli": return "Claude Code"
        case "gemini-cli": return "Gemini CLI"
        case "kimi-cli": return "Kimi CLI"
        case "qwen-cli": return "Qwen CLI"
        default: return "the local CLI"
        }
    }

    private func refreshSingleFlight(record: DirectAccountRecord, usedRefreshToken: String) async throws -> DirectOAuthTokens {
        let task: Task<DirectOAuthTokens, Error> = refreshLock.withLock {
            if let running = refreshTasks[record.id] { return running }
            let created = Task { try await self.performRefresh(record: record, usedRefreshToken: usedRefreshToken) }
            refreshTasks[record.id] = created
            return created
        }
        defer {
            refreshLock.withLock {
                if refreshTasks[record.id] == task { refreshTasks[record.id] = nil }
            }
        }
        return try await task.value
    }

    private func tokenLockURL(for accountID: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let safeID = String(accountID.map { ch in
            (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") ? ch : "-"
        })
        return base.appendingPathComponent("PoolBar/token-locks", isDirectory: true)
            .appendingPathComponent("direct-\(safeID).lock")
    }

    /// OAuth refresh tokens are often single-use. PoolBar's GUI, CLI, and imported agent harnesses can
    /// otherwise refresh the same account concurrently and clobber each other's credential update.
    /// A small fcntl(2) lock file gives us a cross-process critical section; the lock is re-read inside
    /// performRefresh, so a process that waited behind another one reuses the newly rotated token.
    private func withCrossProcessTokenLock<T>(accountID: String, _ operation: () async throws -> T) async throws -> T {
        let url = tokenLockURL(for: accountID)
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            _ = dir.path.withCString { chmod($0, 0o700) }
        } catch {
            throw DirectAuthError.invalidResponse("Could not prepare the credential lock directory.")
        }
        let fd = url.path.withCString { Darwin.open($0, O_RDWR | O_CREAT, 0o600) }
        guard fd >= 0 else { throw DirectAuthError.invalidResponse("Could not open the credential lock file.") }
        var lockSpec = flock()
        lockSpec.l_type = Int16(F_WRLCK)
        lockSpec.l_whence = Int16(SEEK_SET)
        lockSpec.l_start = 0
        lockSpec.l_len = 0
        while Darwin.fcntl(fd, F_SETLKW, &lockSpec) != 0 {
            if errno == EINTR { continue }
            if errno == EDEADLK { usleep(20_000); continue }
            Darwin.close(fd)
            throw DirectAuthError.invalidResponse("Could not lock the credential store for token refresh.")
        }
        defer {
            lockSpec.l_type = Int16(F_UNLCK)
            _ = Darwin.fcntl(fd, F_SETLK, &lockSpec)
            Darwin.close(fd)
        }
        return try await operation()
    }

    private func performRefresh(record: DirectAccountRecord, usedRefreshToken: String) async throws -> DirectOAuthTokens {
        try await withCrossProcessTokenLock(accountID: record.id) {
            // Re-read after entering the cross-process critical section. If the GUI or CLI completed
            // the refresh while this caller waited, the latest refresh token differs and can be reused.
            guard let latest = loadTokens(for: record.id) else { throw DirectAuthError.missingTokens }
            guard let refresh = latest.refreshToken, !refresh.isEmpty, refresh == usedRefreshToken else { return latest }
            // A refresh token works once. If the new one cannot be saved, the account is signed out, so check that first.
            guard saveTokens(latest, for: record.id, replacing: true) else {
                throw DirectAuthError.invalidResponse("PoolBar cannot save the \(record.provider.displayName) sign-in, so it did not renew it.")
            }
            let refreshed = try await refreshTokens(
                provider: record.provider,
                refreshToken: refresh,
                clientID: latest.clientID,
                tokenEndpoint: latest.tokenEndpoint
            )
            let merged = DirectOAuthTokens(
                accessToken: refreshed.accessToken,
                refreshToken: refreshed.refreshToken ?? refresh,
                idToken: refreshed.idToken ?? latest.idToken,
                expiresAt: refreshed.expiresAt,
                clientID: refreshed.clientID ?? latest.clientID,
                tokenEndpoint: refreshed.tokenEndpoint ?? latest.tokenEndpoint
            )
            saveTokens(merged, for: record.id, replacing: true)
            return merged
        }
    }

    /// Only 400 and 401 reject a session (RFC 6749). A rate limit, a server problem or the block page of a proxy does not.
    private static func refreshAnswer(_ answer: (data: Data, response: URLResponse), for provider: ProviderKind) throws -> (json: [String: Any], access: String) {
        let status = (answer.response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400 || status == 401 {
            throw DirectAuthError.authExpired("\(provider.displayName) session expired — sign in again.")
        }
        guard (200..<300).contains(status),
              let json = (try? JSONSerialization.jsonObject(with: answer.data)) as? [String: Any],
              let access = json["access_token"] as? String, !access.isEmpty else {
            throw DirectAuthError.http(status, "Temporary error refreshing \(provider.displayName) token.")
        }
        return (json, access)
    }

    private func refreshTokens(provider: ProviderKind, refreshToken: String, clientID: String?, tokenEndpoint: String?) async throws -> DirectOAuthTokens {
        switch provider {
        case .claude:
            var req = URLRequest(url: URL(string: Self.claudeTokenURL)!)
            req.httpMethod = "POST"
            // A refresh token works once, so a reply that arrives after the timeout signs the account out.
            req.timeoutInterval = 25
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue("axios/1.15.2", forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
                "client_id": clientID ?? Self.claudeClientID,
            ])
            let (json, access) = try Self.refreshAnswer(await session.data(for: req), for: provider)
            return DirectOAuthTokens(
                accessToken: access,
                refreshToken: json["refresh_token"] as? String,
                idToken: nil,
                expiresAt: quotaNumber(json["expires_in"]).map { Date().addingTimeInterval($0) },
                clientID: clientID ?? Self.claudeClientID
            )
        case .codex, .kimi, .grok:
            let endpoint: String
            let defaultCID: String
            switch provider {
            case .codex:
                endpoint = tokenEndpoint ?? Self.codexTokenURL
                defaultCID = Self.codexClientID
            case .kimi:
                endpoint = tokenEndpoint ?? Self.kimiTokenURL
                defaultCID = Self.kimiClientID
            case .grok:
                endpoint = tokenEndpoint ?? "https://auth.x.ai/oauth2/token"
                defaultCID = Self.grokClientID
            default:
                throw DirectAuthError.authExpired("Token refresh unsupported for \(provider.displayName).")
            }
            guard let url = URL(string: endpoint) else {
                throw DirectAuthError.authExpired("Invalid token refresh endpoint.")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 25
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if provider == .kimi {
                req.setValue("poolbar", forHTTPHeaderField: "X-Msh-Platform")
                req.setValue("0.5.8", forHTTPHeaderField: "X-Msh-Version")
            }
            req.httpBody = Data(buildPercentEncodedQuery([
                ("grant_type", "refresh_token"),
                ("refresh_token", refreshToken),
                ("client_id", clientID ?? defaultCID),
            ]).utf8)
            let (json, access) = try Self.refreshAnswer(await session.data(for: req), for: provider)
            return DirectOAuthTokens(
                accessToken: access,
                refreshToken: json["refresh_token"] as? String,
                idToken: json["id_token"] as? String,
                expiresAt: quotaNumber(json["expires_in"]).map { Date().addingTimeInterval($0) },
                clientID: clientID ?? defaultCID,
                tokenEndpoint: endpoint
            )
        default:
            throw DirectAuthError.authExpired("Token refresh unsupported for \(provider.displayName).")
        }
    }

    // MARK: - Direct Quota & Reset Credit Execution

    func fetchQuota(for record: DirectAccountRecord) async throws -> (quota: AccountQuota, updatedOrgID: String?, updatedEmail: String?) {
        let tokens = try await validTokens(for: record)
        do {
            return try await fetchQuotaWithTokens(record: record, tokens: tokens)
        } catch DirectAuthError.http(let code, _) where code == 401 && (tokens.refreshToken != nil || record.importSource != nil) {
            let refreshed = try await validTokens(for: record, forceRefresh: true)
            return try await fetchQuotaWithTokens(record: record, tokens: refreshed)
        }
    }

    /// The 401 of a provider with several addresses. It does not count while another address has a temporary problem: the key can belong to that one.
    private static func rejection(in failures: [Error]) -> Error? {
        func status(_ error: Error) -> Int { if case DirectAuthError.http(let code, _) = error { return code } else { return 0 } }
        guard !failures.contains(where: { $0 is URLError || status($0) == 429 || status($0) >= 500 }) else { return nil }
        return failures.first { status($0) == 401 }
    }

    private func fetchQuotaWithTokens(record: DirectAccountRecord, tokens: DirectOAuthTokens) async throws -> (AccountQuota, String?, String?) {
        switch record.provider {
        case .claude:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-cli/2.1.321 (external, cli)",
            ]
            async let usageTask = getJSON("https://api.anthropic.com/api/oauth/usage?cedar_ember=1", headers: headers)
            async let profileTask = try? getJSON("https://api.anthropic.com/api/oauth/profile", headers: headers)
            var json = try await usageTask
            var orgUUID = record.organizationID
            var updatedEmail: String? = nil
            if let profile = await profileTask {
                json["claude_profile"] = profile
                if let uuid = ((profile["organization"] as? [String: Any])?["uuid"] as? String)?.lowercased(), !uuid.isEmpty {
                    orgUUID = uuid
                }
                let acctObj = profile["account"] as? [String: Any]
                if let email = (acctObj?["email_address"] as? String) ?? (acctObj?["email"] as? String), !email.isEmpty {
                    updatedEmail = email
                }
            }
            let quota = AccountQuota(provider: "claude", json: json)
            return (quota, orgUUID, updatedEmail)

        case .codex:
            var headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "User-Agent": "codex-tui",
            ]
            if let accountID = stableAccountID(record) {
                headers["ChatGPT-Account-Id"] = accountID
            }
            var creditHeaders = headers
            creditHeaders["OpenAI-Beta"] = "codex-1"
            creditHeaders["Originator"] = "Codex Desktop"
            let finalHeaders = headers
            let finalCreditHeaders = creditHeaders
            async let usageTask = getJSON("https://chatgpt.com/backend-api/wham/usage", headers: finalHeaders)
            async let creditTask = try? getJSON("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits", headers: finalCreditHeaders)
            var json = try await usageTask
            if let credits = await creditTask {
                json["rate_limit_reset_credits"] = credits
            }
            let quota = AccountQuota(provider: "codex", json: json)
            return (quota, nil, nil)

        case .copilot:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "User-Agent": "copilot/1.0.117",
            ]
            let json = try await getJSON("https://api.github.com/copilot_internal/user", headers: headers)
            let quota = AccountQuota(provider: "copilot", json: json)
            return (quota, nil, nil)

        case .kimi:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "X-Msh-Platform": "poolbar",
                "X-Msh-Version": "0.2.0",
            ]
            let json = try await getJSON("https://api.kimi.com/coding/v1/usages", headers: headers)
            let quota = AccountQuota(provider: "kimi", json: json)
            return (quota, nil, nil)

        case .grok:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "x-xai-token-auth": "xai-grok-cli",
                "x-grok-client-version": "0.2.91",
            ]
            async let creditsTask = getJSON(grokBillingURL + "?format=credits", headers: headers)
            async let monthlyTask = try? getJSON(grokBillingURL, headers: headers)
            var json = try await creditsTask
            json["monthly_billing"] = await monthlyTask
            let quota = AccountQuota(provider: "grok", json: json)
            return (quota, nil, nil)

        case .gemini, .antigravity:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "Content-Type": "application/json",
            ]
            var lastStatus: Int?
            for endpoint in [
                "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
                "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
            ] {
                if let (status, json) = try? await postJSON(endpoint, headers: headers, body: Data("{}".utf8)) {
                    if (200..<300).contains(status), let json {
                        let quota = AccountQuota(provider: record.provider.rawIdentifier, json: json)
                        return (quota, nil, nil)
                    }
                    lastStatus = status
                }
            }
            if lastStatus == 401 {
                throw DirectAuthError.http(401, "Gemini / Antigravity authentication expired.")
            }
            throw DirectAuthError.invalidResponse("Gemini / Antigravity quota unavailable")

        case .zcode:
            var failures: [Error] = []
            for authHeader in [tokens.accessToken, "Bearer \(tokens.accessToken)"] {
                let headers = [
                    "Authorization": authHeader,
                    "Accept": "application/json",
                    "User-Agent": "PoolBar/0.5.8",
                ]
                for endpoint in [
                    "https://api.z.ai/api/monitor/usage/quota/limit",
                    "https://open.bigmodel.cn/api/monitor/usage/quota/limit",
                ] {
                    do {
                        let json = try await getJSON(endpoint, headers: headers)
                        let quota = AccountQuota(provider: "zcode", json: json)
                        if !quota.windows.isEmpty || quota.plan != nil {
                            return (quota, nil, nil)
                        }
                    } catch { failures.append(error) }
                }
            }
            if let rejection = Self.rejection(in: failures) { throw rejection }
            throw DirectAuthError.invalidResponse("Z.ai / ZCode quota unavailable — verify your Coding Plan API key.")

        case .devin:
            if tokens.accessToken == "omp-usage-sync" || record.importSource?.hasPrefix("omp") == true || record.note?.contains("OMP") == true {
                if let ompQuota = readOMPUsageQuota(provider: "devin", accountKey: record.accountID) {
                    return (ompQuota, nil, nil)
                }
                throw DirectAuthError.invalidResponse("No recent Devin quota snapshot in ~/.omp/agent/agent.db.")
            }
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "User-Agent": "PoolBar/0.5.8",
            ]
            var failures: [Error] = []
            do {
                let json = try await getJSON("https://api.devin.ai/v2/analytics/consumption", headers: headers)
                let quota = AccountQuota(provider: "devin", json: json)
                if !quota.windows.isEmpty || quota.balance != nil {
                    return (quota, nil, nil)
                }
            } catch { failures.append(error) }
            do {
                _ = try await getJSON("https://api.devin.ai/v1/sessions?limit=1", headers: headers)
                let quota = AccountQuota(
                    windows: [QuotaWindow(label: "Devin", remaining: 100, reset: nil, duration: nil)],
                    plan: "Active",
                    balance: "Connected"
                )
                return (quota, nil, nil)
            } catch { failures.append(error) }
            if let rejection = Self.rejection(in: failures) { throw rejection }
            throw DirectAuthError.invalidResponse("Devin usage unavailable — connect via OMP or provide a Devin API token.")

        case .opencode:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "User-Agent": "PoolBar/0.5.8",
            ]
            var failures: [Error] = []
            for endpoint in [
                "https://opencode.ai/zen/go/v1/usage",
                "https://opencode.ai/zen/v1/usage",
            ] {
                do {
                    let json = try await getJSON(endpoint, headers: headers)
                    let quota = AccountQuota(provider: "opencode", json: json)
                    if !quota.windows.isEmpty || quota.balance != nil {
                        return (quota, nil, nil)
                    }
                } catch { failures.append(error) }
            }
            if let rejection = Self.rejection(in: failures) { throw rejection }
            throw DirectAuthError.invalidResponse("OpenCode Go quota unavailable — verify your OpenCode Go API key.")

        case .openrouter:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "User-Agent": "PoolBar/0.5.0",
            ]
            let json = try await getJSON("https://openrouter.ai/api/v1/key", headers: headers)
            let quota = AccountQuota(provider: "openrouter", json: json)
            return (quota, nil, nil)

        case .deepseek:
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "User-Agent": "PoolBar/0.5.0",
            ]
            let json = try await getJSON("https://api.deepseek.com/user/balance", headers: headers)
            let quota = AccountQuota(provider: "deepseek", json: json)
            return (quota, nil, nil)

        default:
            throw DirectAuthError.invalidResponse("Direct quota not yet supported for \(record.provider.displayName).")
        }
    }

    func consumeResetCredit(for record: DirectAccountRecord, option: QuotaResetOption, requestID: String) async throws -> String {
        let tokens = try await validTokens(for: record)
        do {
            return try await consumeResetCreditWithTokens(record: record, tokens: tokens, option: option, requestID: requestID)
        } catch DirectAuthError.http(let code, _) where code == 401 && (tokens.refreshToken != nil || record.importSource != nil) {
            let refreshed = try await validTokens(for: record, forceRefresh: true)
            return try await consumeResetCreditWithTokens(record: record, tokens: refreshed, option: option, requestID: requestID)
        }
    }

    private func consumeResetCreditWithTokens(record: DirectAccountRecord, tokens: DirectOAuthTokens, option: QuotaResetOption, requestID: String) async throws -> String {
        switch option.kind {
        case .claudeGrant(let grantID, let cachedOrgID, _, _):
            let headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "Content-Type": "application/json",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-cli/2.1.321 (external, cli)",
            ]
            let orgID: String
            if let id = (cachedOrgID ?? record.organizationID), !id.isEmpty {
                orgID = id.lowercased()
            } else {
                let profile = try await fetchClaudeProfile(accessToken: tokens.accessToken)
                guard let uuid = ((profile["organization"] as? [String: Any])?["uuid"] as? String)?.lowercased(), !uuid.isEmpty else {
                    throw DirectAuthError.invalidResponse("Missing Claude organization UUID.")
                }
                orgID = uuid
            }
            let body = try JSONSerialization.data(withJSONObject: [
                "program": "cedar_ember",
                "grant_id": grantID,
                "request_id": requestID,
            ])
            let (status, json) = try await postJSON("https://api.anthropic.com/api/organizations/\(percentEncodeQueryComponent(orgID))/reset_rate_limits", headers: headers, body: body)
            if status == 429 { throw DirectAuthError.http(429, "Rate limited by Anthropic — try again shortly.") }
            if status == 401 { throw DirectAuthError.http(401, "Authentication rejected by Anthropic.") }
            if status == 403 { throw DirectAuthError.authExpired("Authentication rejected by Anthropic.") }
            guard (200..<300).contains(status) else {
                throw DirectAuthError.http(status, "Reset failed")
            }
            let result = (json?["result"] as? String ?? "").lowercased()
            switch result {
            case "reset": return "\(option.shortTitle) applied (\(option.detailText))."
            case "already_used": throw ResetCreditNotUsed(errorDescription: "This reset grant was already redeemed.", alreadyUsed: true)
            default: throw DirectAuthError.invalidResponse("Reset returned: \(result.isEmpty ? "unknown" : result)")
            }

        case .codexCredit(let creditID):
            var headers = [
                "Authorization": "Bearer \(tokens.accessToken)",
                "Accept": "application/json",
                "Content-Type": "application/json",
                "User-Agent": "codex-tui",
                "OpenAI-Beta": "codex-1",
                "Originator": "Codex Desktop",
            ]
            if let accountID = stableAccountID(record) {
                headers["ChatGPT-Account-Id"] = accountID
            }
            var payload: [String: Any] = ["redeem_request_id": requestID]
            if let creditID, !creditID.isEmpty { payload["credit_id"] = creditID }
            let body = try JSONSerialization.data(withJSONObject: payload)
            let (status, json) = try await postJSON("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume", headers: headers, body: body)
            guard (200..<300).contains(status) else {
                throw DirectAuthError.http(status, "Codex reset credit failed")
            }
            return try codexResetMessage(json)

        case .codexLBCredit:
            throw DirectAuthError.invalidResponse("Unsupported reset kind for direct account.")
        }
    }

    private func fetchClaudeProfile(accessToken: String) async throws -> [String: Any] {
        try await getJSON("https://api.anthropic.com/api/oauth/profile", headers: [
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "claude-cli/2.1.321 (external, cli)",
        ])
    }

    /// Members of one ChatGPT workspace share its account ID, so an import tells them apart by the user ID as well.
    private func memberID(_ accountID: String?, _ tokens: DirectOAuthTokens) -> String? {
        let auth = decodeJWTPayload(tokens.accessToken)?["https://api.openai.com/auth"] as? [String: Any]
        guard let accountID, let user = auth?["chatgpt_user_id"] as? String else { return accountID }
        return "\(accountID):\(user)"
    }

    private func extractCodexIdentity(from tokens: DirectOAuthTokens) -> (email: String?, accountID: String?, plan: String?) {
        let idPayload = tokens.idToken.flatMap(decodeJWTPayload)
        let accessPayload = decodeJWTPayload(tokens.accessToken)
        let idAuth = idPayload?["https://api.openai.com/auth"] as? [String: Any]
        let accessAuth = accessPayload?["https://api.openai.com/auth"] as? [String: Any]
        let email = (idPayload?["email"] as? String)
            ?? (idAuth?["email"] as? String)
            ?? (accessPayload?["email"] as? String)
            ?? (accessAuth?["email"] as? String)
        let accountID = (idAuth?["chatgpt_account_id"] as? String)
            ?? (idPayload?["chatgpt_account_id"] as? String)
            ?? (accessAuth?["chatgpt_account_id"] as? String)
            ?? (accessPayload?["chatgpt_account_id"] as? String)
        let plan = formatPlanName(
            (idAuth?["chatgpt_plan_type"] as? String)
                ?? (idPayload?["chatgpt_plan_type"] as? String)
                ?? (accessAuth?["chatgpt_plan_type"] as? String)
                ?? (accessPayload?["chatgpt_plan_type"] as? String)
        )
        return (email, accountID, plan)
    }

    private func getJSON(_ urlString: String, headers: [String: String]) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else { throw DirectAuthError.invalidResponse("Invalid URL") }
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DirectAuthError.http(status, String((String(data: data, encoding: .utf8) ?? "").prefix(160)))
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DirectAuthError.invalidResponse("Expected JSON object")
        }
        return json
    }

    private func postJSON(_ urlString: String, headers: [String: String], body: Data) async throws -> (Int, [String: Any]?) {
        guard let url = URL(string: urlString) else { throw DirectAuthError.invalidResponse("Invalid URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (status, json)
    }
}
