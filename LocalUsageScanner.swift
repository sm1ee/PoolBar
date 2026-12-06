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
    let explicitCostUSD: Double?

    init(
        timestamp: Date,
        model: String,
        inputTokens: Int,
        outputTokens: Int,
        cacheReadTokens: Int,
        cacheWriteTokens: Int,
        explicitCostUSD: Double? = nil
    ) {
        self.timestamp = timestamp
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.explicitCostUSD = explicitCostUSD
    }

    var totalTokens: Int {
        inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
    }

    var estimatedCostUSD: Double {
        if let explicitCostUSD, explicitCostUSD > 0 { return explicitCostUSD }
        let m = model.lowercased()
        // Per-1M token pricing estimates (standard API equivalents)
        let (inPerM, outPerM, cacheReadPerM, cacheWritePerM): (Double, Double, Double, Double) = {
            if m.contains("opus") || m.contains("mythos") || m.contains("fable") {
                return (15.0, 75.0, 1.5, 18.75)
            }
            if m.contains("haiku") {
                return (0.8, 4.0, 0.08, 1.0)
            }
            if m.contains("claude") || m.contains("sonnet") {
                return (3.0, 15.0, 0.3, 3.75)
            }
            if m.contains("o3") || m.contains("gpt-5") || m.contains("codex") {
                return (2.0, 8.0, 0.5, 2.0)
            }
            if m.contains("o4-mini") || m.contains("mini") {
                return (1.1, 4.4, 0.275, 1.1)
            }
            return (2.5, 10.0, 0.25, 2.5)
        }()
        return (Double(inputTokens) * inPerM
            + Double(outputTokens) * outPerM
            + Double(cacheReadTokens) * cacheReadPerM
            + Double(cacheWriteTokens) * cacheWritePerM) / 1_000_000.0
    }
}

enum LocalUsageScanner {
    /// Parses Claude Code JSONL session lines, deduplicating streaming chunks by `message.id`.
    static func parseClaudeJSONL(_ text: String, since cutoff: Date) -> [LocalTokenRecord] {
        var byMessageID: [String: LocalTokenRecord] = [:]
        var anonymous: [LocalTokenRecord] = []

        text.enumerateLines { line, _ in
            guard line.contains("\"usage\""),
                  let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }

            let ts = quotaDate(obj["timestamp"]) ?? Date.distantPast
            guard ts >= cutoff else { return }

            let message = obj["message"] as? [String: Any]
            let usage = (message?["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any])
            guard let usage else { return }

            let input = quotaInt(usage["input_tokens"]) ?? 0
            let output = quotaInt(usage["output_tokens"]) ?? 0
            let cacheRead = quotaInt(usage["cache_read_input_tokens"]) ?? 0
            let cacheWrite = quotaInt(usage["cache_creation_input_tokens"]) ?? 0
            guard input + output + cacheRead + cacheWrite > 0 else { return }

            let model = (message?["model"] as? String) ?? (obj["model"] as? String) ?? "claude-sonnet"
            let rec = LocalTokenRecord(
                timestamp: ts,
                model: model,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite
            )
            if let msgID = (message?["id"] as? String) ?? (obj["requestId"] as? String), !msgID.isEmpty {
                if let existing = byMessageID[msgID] {
                    if rec.totalTokens >= existing.totalTokens {
                        byMessageID[msgID] = rec
                    }
                } else {
                    byMessageID[msgID] = rec
                }
            } else {
                anonymous.append(rec)
            }
        }
        return Array(byMessageID.values) + anonymous
    }

    /// Parses Codex CLI rollout JSONL session lines (`event_msg` -> `token_count`).
    static func parseCodexJSONL(_ text: String, since cutoff: Date) -> [LocalTokenRecord] {
        var records: [LocalTokenRecord] = []
        var activeModel = "gpt-5-codex"
        var lastTotal = 0

        text.enumerateLines { line, _ in
            guard line.contains("token_count") || line.contains("\"model\""),
                  let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }

            if let payload = obj["payload"] as? [String: Any] {
                if let m = payload["model"] as? String, !m.isEmpty { activeModel = m }
                if let ctx = payload["turn_context"] as? [String: Any], let m = ctx["model"] as? String, !m.isEmpty {
                    activeModel = m
                }
            }

            guard (obj["type"] as? String) == "event_msg",
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count",
                  let info = payload["info"] as? [String: Any] else { return }

            let ts = quotaDate(obj["timestamp"]) ?? Date.distantPast
            guard ts >= cutoff else { return }

            if let lastUsage = info["last_token_usage"] as? [String: Any] {
                let rawIn = quotaInt(lastUsage["input_tokens"]) ?? 0
                let cached = quotaInt(lastUsage["cached_input_tokens"]) ?? 0
                let uncachedIn = max(0, rawIn - cached)
                let out = (quotaInt(lastUsage["output_tokens"]) ?? 0) + (quotaInt(lastUsage["reasoning_output_tokens"]) ?? 0)
                if uncachedIn + cached + out > 0 {
                    records.append(LocalTokenRecord(
                        timestamp: ts,
                        model: activeModel,
                        inputTokens: uncachedIn,
                        outputTokens: out,
                        cacheReadTokens: cached,
                        cacheWriteTokens: 0
                    ))
                }
            } else if let totalUsage = info["total_token_usage"] as? [String: Any] {
                let total = quotaInt(totalUsage["total_tokens"]) ?? 0
                let delta = max(0, total - lastTotal)
                lastTotal = max(lastTotal, total)
                if delta > 0 {
                    records.append(LocalTokenRecord(
                        timestamp: ts,
                        model: activeModel,
                        inputTokens: delta,
                        outputTokens: 0,
                        cacheReadTokens: 0,
                        cacheWriteTokens: 0
                    ))
                }
            }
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
            totalTokens += rec.totalTokens
            totalCost += rec.estimatedCostUSD
            timeline.append((rec.timestamp, Double(rec.totalTokens)))
        }
        timeline.sort { $0.date < $1.date }
        return UsageOverview(
            totalRequests: records.count,
            successCount: records.count,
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
        await Task.detached(priority: .utility) {
            let cutoff = now.addingTimeInterval(-period.seconds)
            let fileCutoff = cutoff.addingTimeInterval(-3_600)
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            var allRecords: [LocalTokenRecord] = []

            func recentJSONLFiles(under root: URL, maxFiles: Int = 250) -> [URL] {
                guard fm.fileExists(atPath: root.path),
                      let enumerator = fm.enumerator(
                        at: root,
                        includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
                        options: [.skipsHiddenFiles]
                      ) else { return [] }
                var matched: [(url: URL, mtime: Date)] = []
                for case let url as URL in enumerator {
                    guard url.pathExtension == "jsonl" else { continue }
                    guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]),
                          vals.isRegularFile == true,
                          let mtime = vals.contentModificationDate,
                          mtime >= fileCutoff,
                          (vals.fileSize ?? 0) <= 32_000_000 else { continue }
                    matched.append((url, mtime))
                }
                return matched.sorted { $0.mtime > $1.mtime }.prefix(maxFiles).map(\.url)
            }

            for file in recentJSONLFiles(under: home.appendingPathComponent(".claude/projects")) {
                if let text = try? String(contentsOf: file, encoding: .utf8) {
                    allRecords.append(contentsOf: parseClaudeJSONL(text, since: cutoff))
                }
            }
            for file in recentJSONLFiles(under: home.appendingPathComponent(".codex/sessions")) {
                if let text = try? String(contentsOf: file, encoding: .utf8) {
                    allRecords.append(contentsOf: parseCodexJSONL(text, since: cutoff))
                }
            }
            allRecords.append(contentsOf: scanOMPClientUsage(home: home, since: cutoff))

            return aggregate(allRecords)
        }.value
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
            guard inTok + outTok + cacheRead + cacheWrite > 0 else { continue }
            out.append(LocalTokenRecord(
                timestamp: Date(timeIntervalSince1970: recordedMs / 1000.0),
                model: model,
                inputTokens: inTok,
                outputTokens: outTok,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                explicitCostUSD: cost
            ))
        }
        return out
    }
}
