import Foundation

// Historical usage is a separate projection. One request can appear in several
// dimensions, and a log label does not establish a live routing account.
struct GatewayUsageReport: Equatable, Codable, Identifiable {
    enum Dimension: String, Codable, CaseIterable { case provider, account, model, day }

    struct Metrics: Equatable, Codable {
        let requests: Int?
        let tokens: Int
        let costUSD: Double?
        var failures: Int?
    }

    struct Row: Equatable, Codable {
        let dimension: Dimension
        let label: String
        let metrics: Metrics
    }

    let id: String
    let name: String
    let kind: PoolSourceKind
    let period: String
    let scope: String
    let includedInOverview: Bool
    let total: Metrics
    let rows: [Row]

    init(config: PoolServerSourceConfig, period: UsagePeriod, scope: String, included: Bool = true,
         total: Metrics, rows: [Row]) {
        id = config.id
        name = config.name
        kind = config.kind
        self.period = period.shortLabel
        self.scope = scope
        includedInOverview = included
        self.total = total
        self.rows = Dimension.allCases.flatMap { dimension in
            rows.filter { $0.dimension == dimension }.sorted {
                if dimension == .day { return $0.label < $1.label }
                if $0.metrics.tokens != $1.metrics.tokens { return $0.metrics.tokens > $1.metrics.tokens }
                return $0.label < $1.label
            }
        }
    }
}

extension GatewaySourceClient {
    typealias Metrics = GatewayUsageReport.Metrics
    typealias Detail = GatewayUsageReport.Row
    typealias Dimension = GatewayUsageReport.Dimension

    // Only retain display fields. In particular, do not persist raw dictionary
    // keys for byAccount/byModel, byApiKey, or a spend report's echoed api_key.
    func label(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 256,
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !name.lowercased().hasPrefix("sk-"),
              key.map({ $0.isEmpty || !name.contains($0) }) ?? true else { return nil }
        return name
    }

    private func tokens(_ input: Any?, _ output: Any?) -> Int? {
        guard let input = quotaInt(input), let output = quotaInt(output) else { return nil }
        return countSum([input, output])
    }

    private func metrics(_ requests: Any?, _ tokens: Any?, _ cost: Any?) -> Metrics? {
        guard let requests = quotaInt(requests), requests >= 0,
              let tokens = quotaInt(tokens), tokens >= 0 else { return nil }
        return Metrics(requests: requests, tokens: tokens, costUSD: quotaNumber(cost).flatMap { $0 >= 0 ? $0 : nil })
    }

    func report(_ usage: UsageOverview, period: UsagePeriod, rows: [Detail], scope: String) -> GatewayUsageReport {
        let total = Metrics(requests: usage.totalRequests, tokens: usage.totalTokens, costUSD: usage.estimatedCost,
                            failures: usage.reportsOutcomes ? usage.failureCount : nil)
        return GatewayUsageReport(config: config, period: period, scope: scope, total: total, rows: rows)
    }

    // LiteLLM's date parameters are inclusive UTC dates. There are no request
    // counts, so this cannot contribute to the rolling usage overview.
    func liteRange(_ period: UsagePeriod, now: Date) -> (start: String, end: String) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return (formatter.string(from: now.addingTimeInterval(86400 - period.seconds)), formatter.string(from: now))
    }

    func liteUsage(_ response: [Object], period: UsagePeriod, now: Date) -> GatewayUsageReport? {
        func values(_ item: Object) -> Metrics? {
            guard let count = tokens(item["total_input_tokens"], item["total_output_tokens"]),
                  let cost = quotaNumber(item["total_cost"]), cost >= 0 else { return nil }
            return Metrics(requests: nil, tokens: count, costUSD: cost)
        }
        // A calling-key report has at most one group. Never fold other keys into this one.
        guard response.count <= 1 else { return nil }
        let total: Metrics
        if let first = response.first {
            guard let value = values(first) else { return nil }
            total = value
        } else {
            total = Metrics(requests: nil, tokens: 0, costUSD: 0)
        }
        let models = response.first?["model_details"] as? [Object] ?? []
        let rows = models.compactMap { item -> Detail? in
            guard let name = label(item["model"]), let value = values(item) else { return nil }
            return Detail(dimension: .model, label: name, metrics: value)
        }
        let range = liteRange(period, now: now)
        let dates = range.start == range.end ? range.end : "\(range.start) – \(range.end)"
        return GatewayUsageReport(config: config, period: period, scope: "\(dates) UTC · separate key report",
                                  included: false, total: total, rows: rows)
    }

    func omniUsage(_ json: Object, period: UsagePeriod) throws -> (UsageOverview, GatewayUsageReport) {
        guard json["range"] as? String == period.codexLBTimeframe,
              let coverage = json["coverage"] as? Object, quotaBool(coverage["truncatedByRetention"]) == false,
              let summary = json["summary"] as? Object,
              let value = metrics(summary["requests"], summary["totalTokens"], summary["costUsd"]),
              let count = value.requests, let success = quotaInt(summary["successfulRequests"]),
              (0...count).contains(success) else { throw invalidReport }
        let usage = UsageOverview(totalRequests: count, successCount: success, failureCount: count - success,
                                  canceledCount: 0, totalTokens: value.tokens, estimatedCost: value.costUSD,
                                  pricedRequests: nil, timeline: [])
        let rows = details(json, groups: [("byProvider", .provider), ("byModel", .model), ("daily", .day)], cost: "costUsd")
        let suffix = quotaBool(json["byModelTruncated"]) == true ? " · top models only" : ""
        return (usage, report(usage, period: period, rows: rows, scope: "\(period.shortLabel) · key usage · UTC days\(suffix)"))
    }

    private func details(_ json: Object, groups: [(String, Dimension)], cost: String) -> [Detail] {
        var result: [Detail] = []
        for (field, dimension) in groups {
            for item in json[field] as? [Object] ?? [] {
                guard let value = metrics(item["requests"], item["totalTokens"], item[cost]) else { continue }
                let title: String?
                switch dimension {
                case .provider: title = label(item["provider"])
                case .model:
                    guard let model = label(item["model"]) else { continue }
                    title = [label(item["provider"]), model].compactMap { $0 }.joined(separator: " · ")
                case .account:
                    guard let account = label(item["accountLogLabel"]) else { continue }
                    title = quotaBool(item["ambiguous"]) == false ? account : "\(account) (ambiguous)"
                case .day: title = label(item["date"])
                }
                if let title { result.append(Detail(dimension: dimension, label: title, metrics: value)) }
            }
        }
        return result
    }

    func nineUsage(_ json: Object, chart: [Object]?, period: UsagePeriod, now: Date) throws -> (UsageOverview, GatewayUsageReport) {
        let count = tokens(json["totalPromptTokens"], json["totalCompletionTokens"])
        guard let total = metrics(json["totalRequests"], count, json["totalCost"]), let requests = total.requests else {
            throw invalidReport
        }
        var rows: [Detail] = []
        var accounts: [String: (name: String, metrics: Metrics)] = [:]
        let groups: [(String, Dimension)] = [("byProvider", .provider), ("byModel", .model), ("byAccount", .account)]
        for (field, dimension) in groups {
            for (identifier, item) in json[field] as? [String: Object] ?? [:] {
                let count = tokens(item["promptTokens"], item["completionTokens"])
                guard let value = metrics(item["requests"], count, item["cost"]) else { continue }
                let provider = label(item["provider"])
                if dimension == .account {
                    // 9router emits one row per model and connection.
                    guard let id = label(item["connectionId"]), let name = label(item["accountName"]) else { continue }
                    let title = [provider, name].compactMap { $0 }.joined(separator: " · ")
                    if let old = accounts[id] {
                        guard let a = old.metrics.requests, let b = value.requests,
                              let req = countSum([a, b]), let tok = countSum([old.metrics.tokens, value.tokens]) else { throw invalidReport }
                        let cost = old.metrics.costUSD.flatMap { x in value.costUSD.map { x + $0 } }
                        accounts[id] = (old.name, Metrics(requests: req, tokens: tok, costUSD: cost?.isFinite == true ? cost : nil))
                    } else { accounts[id] = (title, value) }
                } else if dimension == .model, let model = label(item["rawModel"]) {
                    rows.append(Detail(dimension: .model, label: [provider, model].compactMap { $0 }.joined(separator: " · "), metrics: value))
                } else if dimension == .provider, let name = label(identifier) {
                    rows.append(Detail(dimension: .provider, label: name, metrics: value))
                }
            }
        }
        rows += accounts.values.map { Detail(dimension: .account, label: $0.name, metrics: $0.metrics) }
        var timeline: [(Date, Double)] = []
        let bucketCount = period == .day ? 24 : Int(period.seconds / 86400)
        if let chart, chart.count == bucketCount {
            let samples = chart.compactMap { metrics($0["requests"], $0["tokens"], $0["cost"]) }
            if samples.count == bucketCount, countSum(samples.map(\.tokens)) == total.tokens,
               countSum(samples.compactMap(\.requests)) == requests {
                for (index, sample) in samples.enumerated() {
                    if period == .day {
                        timeline.append((now.addingTimeInterval((Double(index) - 23.5) * 3600), Double(sample.tokens)))
                    } else if let day = label(chart[index]["label"]) {
                        rows.append(Detail(dimension: .day, label: String(format: "%02d · %@", index + 1, day), metrics: sample))
                    }
                }
            }
        }
        let usage = UsageOverview(totalRequests: requests, successCount: 0, failureCount: 0, canceledCount: 0,
                                  totalTokens: total.tokens, estimatedCost: total.costUSD, pricedRequests: nil, timeline: timeline)
        let scope = period == .day ? "24h" : "\(period.shortLabel) · server calendar days"
        return (usage, report(usage, period: period, rows: rows, scope: scope))
    }

    func openCodexUsage(_ json: Object, chart: Object?, period: UsagePeriod, now: Date) throws -> (UsageOverview, GatewayUsageReport) {
        let end = Int(now.timeIntervalSince1970 * 1000)
        guard let summary = json["summary"] as? Object, quotaBool(json["historyTruncated"]) != true,
              quotaBool(json["usageIncomplete"]) != true, quotaBool(json["entriesTruncated"]) != true,
              quotaBool(json["customWindow"]) == true, quotaInt(json["until"]) == end,
              quotaInt(json["since"]) == end - Int(period.seconds * 1000),
              let value = metrics(summary["requests"], summary["totalTokens"], summary["estimatedCostUsd"]),
              let count = value.requests else { throw invalidReport }
        let priced = quotaInt(summary["pricedRequests"])
        guard priced.map({ (0...count).contains($0) }) ?? true else { throw invalidReport }
        let points = chart.flatMap { openCodexTimeline($0, period: period, now: now) } ?? []
        let usage = UsageOverview(totalRequests: count, successCount: 0, failureCount: 0, canceledCount: 0,
                                  totalTokens: value.tokens, estimatedCost: value.costUSD, pricedRequests: priced, timeline: points)
        let groups: [(String, Dimension)] = [("providers", .provider), ("models", .model), ("accounts", .account), ("days", .day)]
        let rows = details(json, groups: groups, cost: "estimatedCostUsd")
        return (usage, report(usage, period: period, rows: rows, scope: "\(period.shortLabel) · server-local dates"))
    }

    private func openCodexTimeline(_ chart: Object, period: UsagePeriod, now: Date) -> [(Date, Double)]? {
        guard quotaBool(chart["truncated"]) == false, chart["metric"] as? String == "total",
              chart["aggregation"] as? String == "sum", let start = quotaNumber(chart["start"]),
              let end = quotaNumber(chart["end"]), let seconds = quotaNumber(chart["bucketSeconds"]),
              let count = quotaInt(chart["buckets"]), (1...2000).contains(count), seconds > 0,
              end - start == period.seconds, seconds * Double(count) == period.seconds,
              end >= now.timeIntervalSince1970, end - now.timeIntervalSince1970 <= seconds + 60,
              let series = chart["series"] as? [Object] else { return nil }
        var values = Array(repeating: 0, count: count)
        for item in series {
            guard let points = item["points"] as? [Any], points.count == count else { return nil }
            for i in points.indices {
                guard let value = quotaInt(points[i]), let sum = countSum([values[i], value]) else { return nil }
                values[i] = sum
            }
        }
        return values.indices.map { i in
            let date = Date(timeIntervalSince1970: start + seconds * (Double(i) + 0.5))
            return (min(now, date), Double(values[i]))
        }
    }
}
