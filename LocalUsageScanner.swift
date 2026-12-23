import Darwin
import Foundation
import SQLite3

// MARK: - Local CLI Usage & Cost Scanner (~/.claude/projects, ~/.codex/sessions, ~/.omp/agent/agent.db)

struct LocalTokenRecord: Equatable {
    let timestamp: Date
    let model: String
    let inputTokens: Int
    let outputTokens: Int
    let cacheReadTokens: Int
    let cacheWriteTokens: Int
    /// The part of `cacheWriteTokens` that Claude keeps for an hour, at twice the input price.
    let hourCacheWriteTokens: Int
    let explicitCostUSD: Double?
    let dedupKey: String?

    init?(
        timestamp: Date,
        model: String,
        inputTokens: Int,
        outputTokens: Int,
        cacheReadTokens: Int,
        cacheWriteTokens: Int,
        hourCacheWriteTokens: Int = 0,
        explicitCostUSD: Double? = nil,
        dedupKey: String? = nil
    ) {
        // JSONL and SQLite are both external inputs. A corrupt row must not trap
        // the background scanner or make negative usage cancel valid requests.
        guard let total = countSum([inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens]), total > 0 else { return nil }
        self.timestamp = timestamp
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.hourCacheWriteTokens = min(max(0, hourCacheWriteTokens), cacheWriteTokens)
        self.explicitCostUSD = explicitCostUSD
        self.dedupKey = dedupKey
    }

    var totalTokens: Int {
        inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
    }

    var estimatedCostUSD: Double {
        if let explicitCostUSD, explicitCostUSD.isFinite, explicitCostUSD > 0 { return explicitCostUSD }
        let (inPerM, outPerM, cacheReadPerM, cacheWritePerM) = Self.pricePerMillion(model: model)
        return (Double(inputTokens) * inPerM
            + Double(outputTokens) * outPerM
            + Double(cacheReadTokens) * cacheReadPerM
            + Double(cacheWriteTokens - hourCacheWriteTokens) * cacheWritePerM
            + Double(hourCacheWriteTokens) * inPerM * 2) / 1_000_000.0
    }

    /// USD per 1M tokens for input, output, cache read and cache write, from the given model version up.
    /// Checked on 2026-12-22 against platform.claude.com/docs/en/about-claude/pricing and developers.openai.com/api/docs/pricing.
    /// The first match counts, so a version after this list gets the newest known price of its family.
    /// shortcut: fast mode and the surcharge for very long prompts are not counted, add them when they matter.
    private static let prices: [(family: String, from: (Int, Int), price: (Double, Double, Double, Double))] = [
        ("opus", (5, 5), (4, 20, 0.2, 5)),
        ("opus", (4, 5), (5, 25, 0.5, 6.25)),
        ("opus", (0, 0), (15, 75, 1.5, 18.75)),
        ("fable", (5, 2), (8, 40, 0.2, 10)),
        ("fable", (5, 1), (10, 50, 0.25, 12.5)),
        ("fable", (0, 0), (10, 50, 1, 12.5)),
        ("mythos", (5, 2), (8, 40, 0.2, 10)),
        ("mythos", (5, 1), (10, 50, 0.25, 12.5)),
        ("mythos", (0, 0), (10, 50, 1, 12.5)),
        ("haiku", (5, 0), (0.1, 0.5, 0.01, 0.125)),
        ("haiku", (0, 0), (1, 5, 0.1, 1.25)),
        ("sonnet", (5, 5), (2, 10, 0.1, 2.5)),
        ("sonnet", (5, 0), (2, 10, 0.2, 2.5)),
        ("sonnet", (0, 0), (3, 15, 0.3, 3.75)),
        ("claude", (0, 0), (3, 15, 0.3, 3.75)),
        ("-astra", (6, 2), (8, 40, 0.4, 10)),
        ("-astra", (0, 0), (10, 50, 1, 12.5)),
        ("-sol", (6, 1), (2, 10, 0.1, 2.5)),
        ("-sol", (6, 0), (2, 10, 0.2, 2.5)),
        ("-sol", (0, 0), (5, 30, 0.5, 6.25)),
        ("-terra", (6, 0), (1, 5, 0.05, 1.25)),
        ("-terra", (0, 0), (2, 12, 0.2, 2.5)),
        ("-luna", (6, 0), (0.1, 0.5, 0.01, 0.125)),
        ("-luna", (0, 0), (0.2, 1.2, 0.02, 0.25)),
        ("codex-mini", (0, 0), (1.1, 4.4, 0.275, 1.1)),
        ("-mini", (5, 4), (0.75, 4.5, 0.075, 0.75)),
        ("-mini", (0, 0), (1.1, 4.4, 0.275, 1.1)),
        ("gpt-5", (5, 5), (5, 30, 0.5, 5)),
        ("gpt-5", (5, 4), (2.5, 15, 0.25, 2.5)),
        ("gpt-5", (5, 2), (1.75, 14, 0.175, 1.75)),
        ("gpt-5", (0, 0), (1.25, 10, 0.125, 1.25)),
        ("codex", (0, 0), (1.25, 10, 0.125, 1.25)),
        ("o3", (0, 0), (2, 8, 0.5, 2)),
    ]

    static func pricePerMillion(model: String) -> (Double, Double, Double, Double) {
        let id = model.lowercased()
        // The version follows the name: claude-opus-4-20250514, claude-3-5-sonnet, gpt-5.2-codex, o3-mini. A date, a region or "[1m]" is not part of it.
        let named = id.range(of: #"(claude|gpt|opus|sonnet|haiku|fable|mythos|\bo)-?\d{1,2}([-.]\d{1,2})?(?!\d)"#, options: .regularExpression)
        let numbers = (named.map { id[$0] } ?? "").split { !$0.isNumber }.compactMap { Int($0) }
        let version = (numbers.first ?? .max, numbers.dropFirst().first ?? 0)
        return prices.first { id.contains($0.family) && version >= $0.from }?.price ?? (2.5, 10, 0.25, 2.5)
    }
}

enum LocalUsageScanner {
    /// Parses Claude Code JSONL session lines, deduplicating streaming chunks by `message.id`.
    static func parseClaudeJSONL(_ text: String, since cutoff: Date) -> [LocalTokenRecord] {
        var records: [LocalTokenRecord] = []
        let decoder = JSONDecoder()
        text.enumerateLines { line, _ in
            guard line.contains("\"usage\""),
                  let data = line.data(using: .utf8),
                  let rec = claudeRecord(fromLine: data, decoder: decoder),
                  rec.timestamp >= cutoff else { return }
            records.append(rec)
        }
        return deduplicated(records)
    }

    static func claudeRecord(fromLine data: Data, decoder: JSONDecoder) -> LocalTokenRecord? {
        if let line = try? decoder.decode(ClaudeLinePayload.self, from: data) {
            return line.record
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return claudeRecord(from: obj)
    }

    static func claudeRecord(from obj: [String: Any]) -> LocalTokenRecord? {
        let message = obj["message"] as? [String: Any]
        guard let usage = (message?["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any]) else { return nil }
        let input = quotaInt(usage["input_tokens"]) ?? 0
        let output = quotaInt(usage["output_tokens"]) ?? 0
        let cacheRead = quotaInt(usage["cache_read_input_tokens"]) ?? 0
        let cacheWrite = quotaInt(usage["cache_creation_input_tokens"]) ?? 0
        let hourWrite = quotaInt((usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"]) ?? 0
        let primaryID = (message?["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let fallbackID = (obj["requestId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let messageID = primaryID ?? fallbackID
        return LocalTokenRecord(
            timestamp: quotaDate(obj["timestamp"]) ?? Date.distantPast,
            model: (message?["model"] as? String) ?? (obj["model"] as? String) ?? "claude-sonnet",
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheWriteTokens: cacheWrite,
            hourCacheWriteTokens: hourWrite,
            dedupKey: messageID.map { "claude:\($0)" }
        )
    }

    static func deduplicated(_ records: [LocalTokenRecord]) -> [LocalTokenRecord] {
        var keyed: [String: LocalTokenRecord] = [:]
        var unkeyed: [LocalTokenRecord] = []
        for rec in records {
            guard let key = rec.dedupKey else {
                unkeyed.append(rec)
                continue
            }
            if let existing = keyed[key], existing.totalTokens >= rec.totalTokens { continue }
            keyed[key] = rec
        }
        return Array(keyed.values) + unkeyed
    }

    struct CodexParseState: Equatable {
        var activeModel = "gpt-5-codex"
        var lastTotal: Int?
        /// The session of this file, when it is a fork or a sub-agent.
        var forkID: String?
        var turnID: String?

        mutating func consume(_ obj: [String: Any]) -> LocalTokenRecord? {
            if let payload = obj["payload"] as? [String: Any] {
                // The first `session_meta` is the session of the file. The one of its parent follows.
                if forkID == nil, obj["type"] as? String == "session_meta", payload["forked_from_id"] is String {
                    forkID = payload["id"] as? String
                }
                if let id = payload["turn_id"] as? String, UUID(uuidString: id) != nil { turnID = id }
                if let m = payload["model"] as? String, !m.isEmpty { activeModel = m }
                if let ctx = payload["turn_context"] as? [String: Any], let m = ctx["model"] as? String, !m.isEmpty {
                    activeModel = m
                }
            }

            guard (obj["type"] as? String) == "event_msg",
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count",
                  let info = payload["info"] as? [String: Any] else { return nil }

            guard let timestamp = quotaDate(obj["timestamp"]) else { return nil }
            let total = quotaInt((info["total_token_usage"] as? [String: Any])?["total_tokens"])
            let previousTotal = lastTotal ?? 0
            if let total {
                guard total >= 0, total != lastTotal else { return nil }
                lastTotal = total
            }
            // A fork starts with a copy of its parent's turns under new times. The ids are UUIDv7,
            // so a copied turn sorts before the session that it was copied into.
            if let forkID, let turnID, turnID < forkID { return nil }
            let tsPart: String = {
                if let s = obj["timestamp"] as? String, !s.isEmpty { return s }
                return String(Int64(timestamp.timeIntervalSince1970 * 1000))
            }()
            let dedupKey = "codex:\(tsPart)|\(total.map(String.init) ?? "-")"

            if let lastUsage = info["last_token_usage"] as? [String: Any] {
                let rawIn = quotaInt(lastUsage["input_tokens"]) ?? 0
                let cached = quotaInt(lastUsage["cached_input_tokens"]) ?? 0
                let written = quotaInt(lastUsage["cache_write_input_tokens"]) ?? 0
                let out = quotaInt(lastUsage["output_tokens"]) ?? 0
                if rawIn >= 0, cached >= 0, written >= 0, out >= 0,
                   let record = LocalTokenRecord(
                       timestamp: timestamp, model: activeModel, inputTokens: max(0, rawIn - cached - written),
                       outputTokens: out, cacheReadTokens: cached, cacheWriteTokens: written, dedupKey: dedupKey
                   ) {
                    return record
                }
                // A sum without parts is no request: Codex sets its counter to the window size after a context-window error.
                if lastUsage["total_tokens"] != nil { return nil }
            }
            // An empty last_token_usage is equivalent to missing detail. Use the
            // increase in the cumulative counter, including across append scans.
            guard let total, total > previousTotal else { return nil }
            return LocalTokenRecord(
                timestamp: timestamp,
                model: activeModel,
                inputTokens: total - previousTotal,
                outputTokens: 0,
                cacheReadTokens: 0,
                cacheWriteTokens: 0,
                dedupKey: dedupKey
            )
        }
    }

    /// Parses Codex CLI rollout JSONL session lines (`event_msg` -> `token_count`).
    static func parseCodexJSONL(_ text: String, since cutoff: Date) -> [LocalTokenRecord] {
        var state = CodexParseState()
        var records: [LocalTokenRecord] = []
        text.enumerateLines { line, _ in
            guard line.contains("token_count") || line.contains("\"model\"") || line.contains("session_meta"),
                  let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let rec = state.consume(obj),
                  rec.timestamp >= cutoff else { return }
            records.append(rec)
        }
        return records
    }

    static func aggregate(_ records: [LocalTokenRecord]) -> UsageOverview? {
        guard !records.isEmpty else { return nil }
        var totalTokens = 0
        var totalCost = 0.0
        var timeline: [(date: Date, tokens: Double)] = []
        timeline.reserveCapacity(records.count)
        for rec in records {
            guard rec.totalTokens <= Int.max - totalTokens else { return nil }
            totalTokens += rec.totalTokens
            totalCost += rec.estimatedCostUSD
            timeline.append((rec.timestamp, Double(rec.totalTokens)))
        }
        timeline.sort { $0.date < $1.date }
        return UsageOverview(
            totalRequests: records.count,
            successCount: 0,
            failureCount: 0,
            canceledCount: 0,
            totalTokens: totalTokens,
            estimatedCost: totalCost,
            pricedRequests: records.count,
            timeline: timeline
        )
    }

    /// Scans local Claude Code and Codex CLI JSONL files modified within `period` off the main thread.
    static func scan(period: UsagePeriod, now: Date = Date()) async -> UsageOverview? {
        await LocalUsageIndex.shared.overview(period: period, now: now)
    }

    /// Reads OMP (`~/.omp/agent/agent.db`) `client_usage` rows recorded since `cutoff`.
    static func scanOMPClientUsage(home: URL, since cutoff: Date) -> [LocalTokenRecord] {
        let dbURL = home.appendingPathComponent(".omp/agent/agent.db")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        let sql = """
            SELECT recorded_at, model, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, cost_usd
            FROM client_usage
            WHERE recorded_at >= ?
            ORDER BY recorded_at ASC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(cutoff.timeIntervalSince1970 * 1000.0))

        var out: [LocalTokenRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let recordedMs = sqlite3_column_double(stmt, 0)
            let model = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "omp"
            let inTok = Int(sqlite3_column_int64(stmt, 2))
            let outTok = Int(sqlite3_column_int64(stmt, 3))
            let cacheRead = Int(sqlite3_column_int64(stmt, 4))
            let cacheWrite = Int(sqlite3_column_int64(stmt, 5))
            let cost = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6)
            guard let record = LocalTokenRecord(
                timestamp: Date(timeIntervalSince1970: recordedMs / 1000.0),
                model: model,
                inputTokens: inTok,
                outputTokens: outTok,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                explicitCostUSD: cost
            ) else { continue }
            out.append(record)
        }
        return out
    }

    /// Reads Hermes (`~/.hermes/state.db` and `~/.hermes/profiles/*/state.db`) `sessions` rows recorded since `cutoff`.
    static func scanHermesSessions(home: URL, since cutoff: Date) -> [LocalTokenRecord] {
        let fm = FileManager.default
        let hermesRoot = home.appendingPathComponent(".hermes")
        guard fm.fileExists(atPath: hermesRoot.path) else { return [] }

        var dbURLs: [URL] = []
        var seenDBPaths: Set<String> = []
        func appendDB(_ url: URL) {
            guard fm.fileExists(atPath: url.path) else { return }
            let resolved = url.resolvingSymlinksInPath().path
            if seenDBPaths.insert(resolved).inserted { dbURLs.append(url) }
        }
        appendDB(hermesRoot.appendingPathComponent("state.db"))
        let profilesDir = hermesRoot.appendingPathComponent("profiles")
        if let children = try? fm.contentsOfDirectory(at: profilesDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for dir in children {
                appendDB(dir.appendingPathComponent("state.db"))
            }
        }

        var out: [LocalTokenRecord] = []
        let cutoffSec = cutoff.timeIntervalSince1970
        let sql = """
            SELECT started_at, model, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, actual_cost_usd, estimated_cost_usd
            FROM sessions
            WHERE started_at >= ? AND (COALESCE(input_tokens, 0) + COALESCE(output_tokens, 0) + COALESCE(cache_read_tokens, 0) + COALESCE(cache_write_tokens, 0)) > 0
            ORDER BY started_at ASC
            """
        for dbURL in dbURLs {
            var db: OpaquePointer?
            guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
                if let db { sqlite3_close(db) }
                continue
            }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 1000)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { continue }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoffSec)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let ts = sqlite3_column_double(stmt, 0)
                let model = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "hermes"
                let inTok = Int(sqlite3_column_int64(stmt, 2))
                let outTok = Int(sqlite3_column_int64(stmt, 3))
                let cacheRead = Int(sqlite3_column_int64(stmt, 4))
                let cacheWrite = Int(sqlite3_column_int64(stmt, 5))
                let actualCost = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6)
                let estCost = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 7)
                let resolvedCost = (actualCost.flatMap { $0 > 0 ? $0 : nil }) ?? (estCost.flatMap { $0 > 0 ? $0 : nil })
                guard let record = LocalTokenRecord(
                    timestamp: Date(timeIntervalSince1970: ts),
                    model: model,
                    inputTokens: inTok,
                    outputTokens: outTok,
                    cacheReadTokens: cacheRead,
                    cacheWriteTokens: cacheWrite,
                    explicitCostUSD: resolvedCost
                ) else { continue }
                out.append(record)
            }
        }
        return out
    }
}

private struct LooseInt: Decodable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = Int(exactly: double) ?? -1
        } else {
            value = Int((try? container.decode(String.self)) ?? "") ?? 0
        }
    }
}

private struct ClaudeUsagePayload: Decodable {
    let input_tokens: LooseInt?
    let output_tokens: LooseInt?
    let cache_read_input_tokens: LooseInt?
    let cache_creation_input_tokens: LooseInt?
    let cache_creation: ClaudeCacheCreationPayload?
}

private struct ClaudeCacheCreationPayload: Decodable {
    let ephemeral_1h_input_tokens: LooseInt?
}

private struct ClaudeMessagePayload: Decodable {
    let id: String?
    let model: String?
    let usage: ClaudeUsagePayload?
}

private struct ClaudeLinePayload: Decodable {
    let timestamp: String?
    let requestId: String?
    let model: String?
    let message: ClaudeMessagePayload?
    let usage: ClaudeUsagePayload?

    var record: LocalTokenRecord? {
        guard let usage = message?.usage ?? usage else { return nil }
        let input = usage.input_tokens?.value ?? 0
        let output = usage.output_tokens?.value ?? 0
        let cacheRead = usage.cache_read_input_tokens?.value ?? 0
        let cacheWrite = usage.cache_creation_input_tokens?.value ?? 0
        let hourWrite = usage.cache_creation?.ephemeral_1h_input_tokens?.value ?? 0
        let primaryID = message?.id.flatMap { $0.isEmpty ? nil : $0 }
        let fallbackID = requestId.flatMap { $0.isEmpty ? nil : $0 }
        let messageID = primaryID ?? fallbackID
        return LocalTokenRecord(
            timestamp: quotaDate(timestamp) ?? Date.distantPast,
            model: message?.model ?? model ?? "claude-sonnet",
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheWriteTokens: cacheWrite,
            hourCacheWriteTokens: hourWrite,
            dedupKey: messageID.map { "claude:\($0)" }
        )
    }
}

struct LocalUsageRoots: Equatable {
    var claudeProjects: [URL]
    var codexSessions: [URL]
    var ompHome: URL?

    static func discover(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LocalUsageRoots {
        let fm = FileManager.default
        func children(of base: URL, prefix: String) -> [URL] {
            ((try? fm.contentsOfDirectory(atPath: base.path)) ?? [])
                .filter { $0.hasPrefix(prefix) }
                .sorted()
                .map { base.appendingPathComponent($0) }
        }
        func configured(_ key: String) -> [URL] {
            (environment[key] ?? "").split(separator: ",").compactMap { part in
                let path = part.trimmingCharacters(in: .whitespacesAndNewlines)
                return path.isEmpty ? nil : URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
            }
        }
        func existingDirectories(_ urls: [URL]) -> [URL] {
            var seen: Set<String> = []
            return urls.filter { url in
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
                return seen.insert(url.resolvingSymlinksInPath().path).inserted
            }
        }
        let config = home.appendingPathComponent(".config")
        let claudeHomes = configured("CLAUDE_CONFIG_DIR") + children(of: home, prefix: ".claude") + children(of: config, prefix: "claude")
        let codexHomes = configured("CODEX_HOME") + children(of: home, prefix: ".codex")
        return LocalUsageRoots(
            claudeProjects: existingDirectories(claudeHomes.map { $0.appendingPathComponent("projects") }),
            codexSessions: existingDirectories(codexHomes.flatMap { home in ["sessions", "archived_sessions"].map { home.appendingPathComponent($0) } }),
            ompHome: home
        )
    }
}

final class LocalUsageIndex: @unchecked Sendable {
    static let shared = LocalUsageIndex()
    static let horizon: TimeInterval = 31 * 86_400

    private enum LogKind: Equatable {
        case claude
        case codex
    }

    private struct StoredRecord {
        let time: TimeInterval
        let input: Int
        let output: Int
        let cacheRead: Int
        let cacheWrite: Int
        let hourCacheWrite: Int
        let model: Int

        var total: Int { input + output + cacheRead + cacheWrite }
    }

    private struct FileEntry {
        let kind: LogKind
        let fileID: UInt64
        var size: UInt64 = 0
        var mtime: TimeInterval = 0
        var offset: UInt64 = 0
        var boundaryHash = 0
        var keyed: [UInt64: StoredRecord] = [:]
        var unkeyed: [StoredRecord] = []
        var codexState = LocalUsageScanner.CodexParseState()
    }

    private static let usageNeedle = Array("\"usage\"".utf8)
    private static let assistantNeedle = Array("\"assistant\"".utf8)
    private static let tokenCountNeedle = Array("\"token_count\"".utf8)
    private static let turnContextNeedle = Array("\"turn_context\"".utf8)
    private static let modelNeedle = Array("\"model\"".utf8)
    private static let sessionMetaNeedle = Array("\"session_meta\"".utf8)

    private let queue: DispatchQueue
    private var files: [String: FileEntry] = [:]
    private var models: [String] = []
    private var modelIDs: [String: Int] = [:]

    init(qos: DispatchQoS = .utility) {
        queue = DispatchQueue(label: "io.smlee.poolbar.local-usage", qos: qos)
    }

    func overview(period: UsagePeriod, now: Date = Date(), roots: LocalUsageRoots? = nil) async -> UsageOverview? {
        await withCheckedContinuation { continuation in
            queue.async {
                let ioPolicy = getiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD)
                setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_STANDARD)
                defer { setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, ioPolicy) }
                continuation.resume(returning: self.collect(period: period, now: now, roots: roots ?? .discover()))
            }
        }
    }

    private func collect(period: UsagePeriod, now: Date, roots: LocalUsageRoots) -> UsageOverview? {
        let horizon = now.addingTimeInterval(-Self.horizon)
        let decoder = JSONDecoder()
        var live: Set<String> = []
        for (kind, directories) in [(LogKind.claude, roots.claudeProjects), (LogKind.codex, roots.codexSessions)] {
            for directory in directories {
                for path in Self.jsonlPaths(under: directory) where !live.contains(path) {
                    var info = stat()
                    guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
                    let mtime = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
                    guard mtime >= horizon.timeIntervalSince1970 else { continue }
                    live.insert(path)
                    autoreleasepool {
                        update(path: path, kind: kind, fileID: UInt64(info.st_ino), size: UInt64(info.st_size), mtime: mtime, horizon: horizon, decoder: decoder)
                    }
                }
            }
        }
        files = files.filter { live.contains($0.key) }

        let cutoff = now.addingTimeInterval(-period.seconds)
        let cutoffTime = cutoff.timeIntervalSince1970
        let interval = cutoffTime...now.timeIntervalSince1970
        var best: [UInt64: StoredRecord] = [:]
        var loose: [StoredRecord] = []
        for entry in files.values where entry.mtime >= cutoffTime {
            for (key, rec) in entry.keyed where interval.contains(rec.time) {
                if let existing = best[key], existing.total >= rec.total { continue }
                best[key] = rec
            }
            loose.append(contentsOf: entry.unkeyed.filter { interval.contains($0.time) })
        }
        let omp = roots.ompHome.map { LocalUsageScanner.scanOMPClientUsage(home: $0, since: cutoff) } ?? []
        let hermes = roots.ompHome.map { LocalUsageScanner.scanHermesSessions(home: $0, since: cutoff) } ?? []
        let extra = (omp + hermes).filter { interval.contains($0.timestamp.timeIntervalSince1970) }
        return summarize(Array(best.values) + loose, extra: extra, cutoffTime: cutoffTime)
    }

    private func summarize(_ records: [StoredRecord], extra: [LocalTokenRecord], cutoffTime: TimeInterval) -> UsageOverview? {
        let count = records.count + extra.count
        guard count > 0 else { return nil }
        var prices: [Int: (Double, Double, Double, Double)] = [:]
        var totalTokens = 0
        var totalCost = 0.0
        var perMinute: [Int: Double] = [:]
        for rec in records {
            guard rec.total <= Int.max - totalTokens else { return nil }
            let price: (Double, Double, Double, Double)
            if let cached = prices[rec.model] {
                price = cached
            } else {
                price = LocalTokenRecord.pricePerMillion(model: models[rec.model])
                prices[rec.model] = price
            }
            totalTokens += rec.total
            totalCost += (Double(rec.input) * price.0 + Double(rec.output) * price.1
                + Double(rec.cacheRead) * price.2 + Double(rec.cacheWrite - rec.hourCacheWrite) * price.3
                + Double(rec.hourCacheWrite) * price.0 * 2) / 1_000_000.0
            perMinute[Int(rec.time / 60), default: 0] += Double(rec.total)
        }
        for rec in extra {
            guard rec.totalTokens <= Int.max - totalTokens else { return nil }
            totalTokens += rec.totalTokens
            totalCost += rec.estimatedCostUSD
            perMinute[Int(rec.timestamp.timeIntervalSince1970 / 60), default: 0] += Double(rec.totalTokens)
        }
        let timeline = perMinute.keys.sorted().map { minute -> (date: Date, tokens: Double) in
            let ts = max(cutoffTime, Double(minute) * 60)
            return (date: Date(timeIntervalSince1970: ts), tokens: perMinute[minute] ?? 0)
        }
        return UsageOverview(
            totalRequests: count,
            successCount: 0, // The logs hold answered requests only, so outcomes are not reported.
            failureCount: 0,
            canceledCount: 0,
            totalTokens: totalTokens,
            estimatedCost: totalCost,
            pricedRequests: count,
            timeline: timeline
        )
    }

    private func update(path: String, kind: LogKind, fileID: UInt64, size: UInt64, mtime: TimeInterval, horizon: Date, decoder: JSONDecoder) {
        var entry = files[path] ?? FileEntry(kind: kind, fileID: fileID)
        if entry.kind == kind, entry.fileID == fileID, size == entry.size, mtime == entry.mtime { return }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }

        // A log may be truncated and rewritten past the old offset between scans.
        // Only resume when the last complete line still ends at the saved boundary.
        if entry.kind != kind || entry.fileID != fileID || size <= entry.size
            || Self.boundaryHash(fd: fd, at: entry.offset) != entry.boundaryHash {
            entry = FileEntry(kind: kind, fileID: fileID)
        }

        let horizonTime = horizon.timeIntervalSince1970
        let keepLongLine: (UnsafeRawBufferPointer) -> Bool = { head in
            switch kind {
            case .claude:
                return Self.contains(head, Self.assistantNeedle) || Self.contains(head, Self.usageNeedle)
            case .codex:
                return Self.contains(head, Self.tokenCountNeedle) || Self.contains(head, Self.turnContextNeedle)
                    || Self.contains(head, Self.sessionMetaNeedle)
            }
        }
        let readTo = Self.readLines(fd: fd, from: entry.offset, keepLongLine: keepLongLine) { line in
            let parsed: LocalTokenRecord?
            switch kind {
            case .claude:
                guard Self.contains(line, Self.usageNeedle),
                      let base = line.baseAddress else { return }
                parsed = autoreleasepool {
                    LocalUsageScanner.claudeRecord(fromLine: Data(bytes: base, count: line.count), decoder: decoder)
                }
            case .codex:
                guard Self.contains(line, Self.tokenCountNeedle)
                    || Self.contains(line, Self.turnContextNeedle)
                    || Self.contains(line, Self.sessionMetaNeedle)
                    || (line.count <= 262_144 && Self.contains(line, Self.modelNeedle)) else { return }
                parsed = autoreleasepool { Self.jsonObject(line).flatMap { entry.codexState.consume($0) } }
            }
            guard let rec = parsed, rec.timestamp.timeIntervalSince1970 >= horizonTime else { return }
            let stored = StoredRecord(
                time: rec.timestamp.timeIntervalSince1970,
                input: rec.inputTokens,
                output: rec.outputTokens,
                cacheRead: rec.cacheReadTokens,
                cacheWrite: rec.cacheWriteTokens,
                hourCacheWrite: rec.hourCacheWriteTokens,
                model: modelID(rec.model)
            )
            if let key = rec.dedupKey.map(Self.fingerprint) {
                if let existing = entry.keyed[key], existing.total >= stored.total { return }
                entry.keyed[key] = stored
            } else {
                entry.unkeyed.append(stored)
            }
        }
        guard let readTo, let boundary = Self.boundaryHash(fd: fd, at: readTo) else { return }
        entry.offset = readTo
        entry.boundaryHash = boundary
        entry.size = size
        entry.mtime = mtime
        entry.keyed = entry.keyed.filter { $0.value.time >= horizonTime }
        entry.unkeyed.removeAll { $0.time < horizonTime }
        files[path] = entry
    }

    private func modelID(_ name: String) -> Int {
        if let id = modelIDs[name] { return id }
        models.append(name)
        modelIDs[name] = models.count - 1
        return models.count - 1
    }

    private static func fingerprint(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return hash
    }

    private static func jsonlPaths(under root: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: root.resolvingSymlinksInPath(),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var paths: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            paths.append(url.path)
        }
        return paths
    }

    private static func boundaryHash(fd: Int32, at offset: UInt64) -> Int? {
        guard offset > 0 else { return 0 }
        let length = Int(min(offset, 256))
        return withUnsafeTemporaryAllocation(byteCount: length, alignment: 1) { buffer in
            guard pread(fd, buffer.baseAddress, length, off_t(offset) - off_t(length)) == length else { return nil }
            // Data.hashValue can sample just the prefix, missing a changed token count near the end.
            var hasher = Hasher()
            hasher.combine(bytes: UnsafeRawBufferPointer(buffer))
            return hasher.finalize()
        }
    }

    static func readLines(
        path: String,
        from offset: UInt64,
        maxLineBytes: Int = 64 << 20,
        keepLongLine: (UnsafeRawBufferPointer) -> Bool = { _ in true },
        _ body: (UnsafeRawBufferPointer) -> Void
    ) -> UInt64? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return readLines(fd: fd, from: offset, maxLineBytes: maxLineBytes, keepLongLine: keepLongLine, body)
    }

    private static func readLines(
        fd: Int32,
        from offset: UInt64,
        maxLineBytes: Int = 64 << 20,
        keepLongLine: (UnsafeRawBufferPointer) -> Bool,
        _ body: (UnsafeRawBufferPointer) -> Void
    ) -> UInt64? {
        guard lseek(fd, off_t(offset), SEEK_SET) >= 0 else { return nil }

        let chunkSize = 8 << 20
        let decisionBytes = 64 << 10
        let headBytes = 4 << 10
        let chunk = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 16)
        defer { chunk.deallocate() }
        var carry: [UInt8] = []
        var dropping = false
        var decided = false
        var consumed = offset
        var position = offset

        func resetCarry() {
            if carry.capacity > 1 << 20 { carry = [] } else { carry.removeAll(keepingCapacity: true) }
            decided = false
        }

        while true {
            let n = read(fd, chunk, chunkSize)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            guard n > 0 else { break }
            var start = 0
            while start < n {
                guard let newline = memchr(chunk + start, 0x0A, n - start) else {
                    if !dropping {
                        carry.append(contentsOf: UnsafeRawBufferPointer(start: chunk + start, count: n - start))
                        if !decided && carry.count > decisionBytes {
                            decided = true
                            dropping = !carry.withUnsafeBytes { keepLongLine(UnsafeRawBufferPointer(rebasing: $0[..<headBytes])) }
                        }
                        if dropping || carry.count > maxLineBytes {
                            dropping = true
                            resetCarry()
                        }
                    }
                    break
                }
                let end = chunk.distance(to: newline)
                let lineLen = end - start
                if dropping {
                    dropping = false
                } else if carry.isEmpty {
                    if lineLen <= maxLineBytes {
                        let lineBuf = UnsafeRawBufferPointer(start: chunk + start, count: lineLen)
                        if lineLen <= decisionBytes || keepLongLine(UnsafeRawBufferPointer(start: chunk + start, count: min(lineLen, headBytes))) {
                            body(lineBuf)
                        }
                    }
                } else {
                    carry.append(contentsOf: UnsafeRawBufferPointer(start: chunk + start, count: lineLen))
                    if carry.count <= maxLineBytes { carry.withUnsafeBytes { body($0) } }
                    resetCarry()
                }
                start = end + 1
                consumed = position + UInt64(start)
            }
            position += UInt64(n)
        }
        return consumed
    }

    private static func contains(_ line: UnsafeRawBufferPointer, _ needle: [UInt8], within limit: Int = .max) -> Bool {
        let length = min(line.count, limit)
        guard let base = line.baseAddress, length >= needle.count else { return false }
        return needle.withUnsafeBytes { memmem(base, length, $0.baseAddress, needle.count) != nil }
    }

    private static func jsonObject(_ line: UnsafeRawBufferPointer) -> [String: Any]? {
        guard let base = line.baseAddress, !line.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(bytes: base, count: line.count))) as? [String: Any]
    }
}
