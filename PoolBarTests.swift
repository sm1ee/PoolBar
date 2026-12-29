import Foundation
import CryptoKit
import SQLite3

/// Serves only synthetic responses. The usage endpoints take longer than the menu's
/// wait budget, while the account list is ready immediately.
private final class SlowUsageProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var pending: DispatchWorkItem?
    /// The usage answers wait until this is false.
    nonisolated(unsafe) static var counting = false

    override func startLoading() {
        let url = request.url!
        let result: String
        switch url.lastPathComponent {
        case "status": result = #"{"authRequired":false}"#
        case "get_cpa_connection": result = #"{"ok":true,"data":{"revision":1}}"#
        case "management_request":
            result = #"{"ok":true,"data":{"files":[{"name":"test.json","auth_index":"1","provider":"codex","status":"quota_exceeded"}]}}"#
        case "get_usage_analysis":
            result = #"{"ok":true,"data":{"upstreams":[{"key":"auth:1","requests":3,"tokens":50301}]}}"#
        case "get_usage_overview":
            result = #"{"ok":true,"data":{"totalRequests":3,"totalTokens":50301}}"#
        case "get_core_status", "get_core_models": result = #"{"ok":true,"data":{}}"#
        default: fatalError("Unexpected fixture request \(url.path)")
        }
        let reply = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(result.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        pending = reply
        let isUsage = url.lastPathComponent.hasPrefix("get_usage_")
        @Sendable func send() {
            if isUsage && Self.counting { DispatchQueue.global().asyncAfter(deadline: .now() + 0.05, execute: send) } else { reply.perform() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + (isUsage ? 2 : 0), execute: send)
    }

    override func stopLoading() { pending?.cancel() }
}

private let grokBilling = #"{"config":{"creditUsagePercent":5,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY"},"monthlyLimit":{"val":100},"used":{"val":20}}}"#

/// A Claude account whose last proxied request (80% left) is older than its direct quota answer (5% left).
private final class OldTrafficProtocol: URLProtocol {
    nonisolated(unsafe) static var indexes = ["1"]
    /// The account whose direct quota request is answered with HTTP 429.
    nonisolated(unsafe) static var limited = ""
    nonisolated(unsafe) static var provider = "claude"
    /// Fields that CLIProxyAPI adds to each account, and the headers of the last direct quota request.
    nonisolated(unsafe) static var fields: [String: Any] = [:]
    nonisolated(unsafe) static var header: [String: String] = [:]
    /// The body of every direct answer, instead of a quota.
    nonisolated(unsafe) static var answer: String?
    /// The accounts of all direct requests.
    nonisolated(unsafe) static var asked: Set<String> = []
    /// The time of the last proxied request.
    nonisolated(unsafe) static var observedAt = Date().addingTimeInterval(-7200)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let stream = request.httpBodyStream
        stream?.open()
        let body = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let call = body?["request"] as? [String: Any]
        let reset = Int(Date().timeIntervalSince1970) + 3600
        let data: [String: Any]
        switch (url.lastPathComponent, call?["path"] as? String) {
        case ("get_cpa_connection", _): data = ["revision": 1]
        case ("management_request", "/credentials"):
            data = ["files": Self.indexes.map { ["name": "\($0).json", "auth_index": $0, "provider": Self.provider, "status": "active", "quota": [
                "observed_at": Self.observedAt.timeIntervalSince1970,
                "signals": ["anthropic-ratelimit-unified-5h-utilization": "0.2", "anthropic-ratelimit-unified-5h-reset": "\(reset)"],
            ]].merging(Self.fields) { $1 } }]
        case ("management_request", "/plugins/sample/quota"):
            data = ["groups": [["displayName": "Sample", "buckets": [["window": "daily", "remainingFraction": 0.4]]]]]
        case ("management_request", "/requests/api-call"):
            let index = (call?["body"] as? [String: Any])?["authIndex"] as? String
            Self.header = (call?["body"] as? [String: Any])?["header"] as? [String: String] ?? [:]
            Self.asked.insert(index ?? "")
            data = ["status_code": index == Self.limited ? 429 : 200, "body": Self.answer ?? (Self.provider == "xai" ? grokBilling : #"{"five_hour":{"utilization":95,"resets_at":\#(reset)}}"#)]
        default: data = [:]
        }
        let reply: [String: Any] = url.lastPathComponent == "status" ? ["authRequired": false] : ["ok": true, "data": data]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: reply))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Answers the way codex-lb does: the error rate is a ratio, and a refused sign-in is HTTP 200.
private final class CodexLBProtocol: URLProtocol {
    nonisolated(unsafe) static var metrics = #""errorRate":0.25"#
    nonisolated(unsafe) static var role = ""
    nonisolated(unsafe) static var accounts = "[]"
    /// The accounts whose reset credits were asked for.
    nonisolated(unsafe) static var probed: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        var status = 200
        let json: String
        switch url.path {
        case "/api/dashboard-auth/session": json = #"{"authenticated":true,"passwordRequired":false\#(Self.role)}"#
        case "/api/dashboard/overview": json = #"{"accounts":\#(Self.accounts),"summary":{"metrics":{"requests":200,"tokens":9,\#(Self.metrics)}}}"#
        case "/api/oauth/start":
            json = #"{"flowId":"f","method":"device","authorizationUrl":null,"verificationUrl":"https://example.com/device","userCode":"AB-12","deviceAuthId":"d"}"#
        case "/api/oauth/complete": json = #"{"status":"pending"}"#
        case "/api/accounts/1/rate-limit-reset-credits/consume": json = #"{"status":"ok","code":"no_credit","windowsReset":0}"#
        case "/api/accounts/2/rate-limit-reset-credits/consume":
            status = 409
            json = #"{"error":{"code":"no_available_reset_credit","message":"No available reset credit"}}"#
        case "/api/accounts/1/usage-reset-credits", "/api/accounts/2/usage-reset-credits":
            Self.probed.append(url.pathComponents[3])
            json = #"{"rateLimitResetCredits":{"availableCount":3}}"#
        case "/api/oauth/status", "/api/oauth/manual-callback": json = #"{"status":"error","errorMessage":"Another account"}"#
        default: fatalError("Unexpected fixture request \(url.path)")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Answers every direct request with one HTTP status, or fails it as a network error.
private final class DirectFailureProtocol: URLProtocol {
    nonisolated(unsafe) static var offline = false
    nonisolated(unsafe) static var status = 429
    nonisolated(unsafe) static var downHost = ""
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var body = ""
    nonisolated(unsafe) static var timeout: TimeInterval = 0
    nonisolated(unsafe) static var queries: Set<String> = []
    /// Runs before each answer.
    nonisolated(unsafe) static var meanwhile: () -> Void = {}
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests += 1
        Self.meanwhile()
        Self.timeout = request.timeoutInterval
        Self.queries.insert(request.url?.query ?? "")
        guard !Self.offline else {
            Self.offline = Self.body.isEmpty
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: request.url?.host == Self.downHost ? 503 : Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// A Claude and a Codex account with reset credits. Records every request that would use one.
private final class ResetCreditProtocol: URLProtocol {
    nonisolated(unsafe) static var used: [String: Double] = [:]
    nonisolated(unsafe) static var limitReached = false
    nonisolated(unsafe) static var weekEnd: Int? = 1_830_000_000
    nonisolated(unsafe) static var code = "reset"
    /// The HTTP status of the answer to a request for a credit, and of all other answers.
    nonisolated(unsafe) static var consumeStatus = 200
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var offline = false
    /// The credits in the list of Codex. Without them the list fails.
    nonisolated(unsafe) static var credits: [String]? = ["credit-1", "credit-2"]
    nonisolated(unsafe) static var requests: [(id: String, credit: String?)] = []
    nonisolated(unsafe) static var paths: Set<String> = []
    /// The next answer about the limits is ready, but it arrives only when `held` is false again.
    nonisolated(unsafe) static var holdsNext = false
    nonisolated(unsafe) static var held = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard !Self.offline else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let url = request.url!
        Self.paths.insert(url.path)
        func window(_ label: String) -> [String: Any] {
            var row: [String: Any] = [:]
            row["resets_at"] = Self.weekEnd
            row["utilization"] = Self.used[label]
            return row
        }
        func codexWindow(_ label: String, _ seconds: Int) -> [String: Any] {
            var row: [String: Any] = ["limit_window_seconds": seconds]
            row["reset_at"] = Self.weekEnd
            row["used_percent"] = Self.used[label]
            return row
        }
        func grant(_ id: String, _ clears: [String]) -> [String: Any] {
            ["id": id, "label": id, "resets_left": 1, "clears": clears, "usable_now": true, "use_requires_limit": false]
        }
        var status = Self.status
        var json: [String: Any] = [:]
        switch url.path {
        case "/api/oauth/usage":
            json = ["five_hour": window("5h"), "seven_day": window("Weekly"), "iguana_necktie": window("Fable / Mythos"),
                    "cedar_ember": ["eligible": true, "grants": [
                        grant("grant-full", ["five_hour", "seven_day", "seven_day_overage_included"]), grant("grant-fable", ["seven_day_overage_included"]),
                    ]]]
        case "/api/oauth/profile":
            json = ["organization": ["uuid": "org-1"]]
        case "/backend-api/wham/usage":
            json = ["rate_limit": ["limit_reached": Self.limitReached, "primary_window": codexWindow("5h", 18_000), "secondary_window": codexWindow("Weekly", 604_800)]]
        case "/backend-api/wham/rate-limit-reset-credits":
            if let credits = Self.credits {
                json = ["available_count": credits.count, "credits": credits.map { ["id": $0, "expires_at": "2027-12-01T00:00:00Z"] }]
            } else { status = 500 }
        case "/backend-api/wham/rate-limit-reset-credits/consume", "/api/organizations/org-1/reset_rate_limits":
            let stream = request.httpBodyStream
            stream?.open()
            let body = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            Self.requests.append(((body?["redeem_request_id"] ?? body?["request_id"]) as! String, (body?["credit_id"] ?? body?["grant_id"]) as? String))
            json = url.path.hasPrefix("/api") ? ["result": Self.code] : ["code": Self.code, "windows_reset": Self.code == "reset" ? 2 : 0]
            status = Self.consumeStatus
        default: fatalError("Unexpected fixture request \(url.path)")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        let data = try! JSONSerialization.data(withJSONObject: json)
        @Sendable func send() {
            guard !Self.held else { return DispatchQueue.global().asyncAfter(deadline: .now() + 0.02, execute: send) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if Self.holdsNext && url.path == "/backend-api/wham/usage" {
            (Self.holdsNext, Self.held) = (false, true)
            DispatchQueue.global().async(execute: send)
        } else {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

/// A codex-lb server with pause and reactivate, kept in memory for the CLI tests.
private final class PauseResumeProtocol: URLProtocol {
    struct Account {
        var id: String
        var email: String
        var status: String
    }
    nonisolated(unsafe) static var accounts: [Account] = []
    nonisolated(unsafe) static var role = "admin"
    nonisolated(unsafe) static var calls: [(method: String, path: String)] = []
    nonisolated(unsafe) static var mutationStatus = 200
    nonisolated(unsafe) static var ignoreMutation = false
    nonisolated(unsafe) static var failOverviewAfterMutation = false
    nonisolated(unsafe) static var mutated = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func reply(_ status: Int, _ object: [String: Any]) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: object))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func startLoading() {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        Self.calls.append((method, url.path))
        switch url.path {
        case "/api/dashboard-auth/session":
            reply(200, ["authenticated": true, "passwordRequired": false, "role": Self.role])
        case "/api/dashboard/overview":
            if Self.failOverviewAfterMutation && Self.mutated {
                reply(500, ["error": ["message": "overview unavailable"]])
                return
            }
            let rows: [[String: Any]] = Self.accounts.map { account in
                [
                    "accountId": account.id, "email": account.email, "displayName": account.email, "status": account.status,
                    "planType": "pro", "availableResetCredits": 1, "resetCreditNearestExpiresAt": "2027-12-01T00:00:00Z",
                ]
            }
            reply(200, ["accounts": rows, "summary": ["metrics": ["requests": 0, "tokens": 0, "errorRate": 0]]])
        case let path where path.hasPrefix("/api/accounts/") && path.hasSuffix("/usage-reset-credits"):
            reply(200, ["rateLimitResetCredits": ["availableCount": 1]])
        case let path where path.hasPrefix("/api/accounts/") && (path.hasSuffix("/pause") || path.hasSuffix("/reactivate")):
            guard method == "POST" else {
                reply(405, ["error": ["message": "POST required"]])
                return
            }
            guard Self.mutationStatus == 200 else {
                reply(Self.mutationStatus, ["error": ["message": "mutation failed"]])
                return
            }
            Self.mutated = true
            let parts = url.pathComponents
            let id = parts.count > 3 ? (parts[3].removingPercentEncoding ?? parts[3]) : ""
            let pause = path.hasSuffix("/pause")
            if !Self.ignoreMutation, let index = Self.accounts.firstIndex(where: { $0.id == id }) {
                Self.accounts[index].status = pause ? "paused" : "active"
            }
            reply(200, ["ok": true])
        default:
            fatalError("Unexpected fixture request \(method) \(url.path)")
        }
    }
}

private final class GatewayProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        assert(request.httpMethod == "GET" && url.host == "fixture.invalid")
        assert(!url.absoluteString.contains("sample-key"))
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let status: Int
        let json: String
        switch url.path {
        case "/proxy/key/spend/report", "/spend/key/spend/report":
            assert(auth == "Bearer sample-key" && url.query == "start_date=2027-01-15&end_date=2027-01-15")
            status = 200
            json = #"[{"api_key":"sample-key","total_input_tokens":40,"total_output_tokens":10,"total_cost":0.51,"model_details":[{"model":"model-a","total_cost":0.51,"total_input_tokens":40,"total_output_tokens":10}]}]"#
        case "/proxy/api/v1/me/usage", "/self/api/v1/me/usage":
            assert(auth == "Bearer sample-key" && url.query == "range=1d")
            status = 200
            json = #"{"range":"1d","coverage":{"truncatedByRetention":false},"summary":{"requests":5,"successfulRequests":4,"totalTokens":150,"costUsd":1.5},"daily":[{"date":"2027-01-15","requests":5,"totalTokens":150,"costUsd":1.5}],"byProvider":[{"provider":"claude","requests":5,"totalTokens":150,"costUsd":1.5}],"byModel":[{"model":"model-a","provider":"claude","requests":5,"totalTokens":150,"costUsd":1.5}],"byModelTruncated":true}"#
        case "/retention/api/v1/me/usage":
            status = 200
            json = #"{"range":"1d","coverage":{"truncatedByRetention":true},"summary":{"requests":1,"successfulRequests":1,"totalTokens":1}}"#
        case "/spend/key/info", "/self/api/usage/om-usage", "/denied/api/v1/me/usage", "/expired/key/spend/report":
            status = 403
            json = #"{"error":"sample-key"}"#
        case "/proxy/api/usage/chart":
            assert(auth == nil && url.query == "period=24h")
            status = 200
            let points = Array(repeating: #"{"requests":0,"tokens":0}"#, count: 23) + [#"{"requests":3,"tokens":360}"#]
            json = "[" + points.joined(separator: ",") + "]"
        case "/proxy/api/usage/timeline":
            assert(auth == "Bearer sample-key" && url.query == "hours=24&bucketMinutes=60&metric=total&aggregation=sum")
            status = 200
            let points = Array(repeating: "0", count: 23).joined(separator: ",")
            json = #"{"start":1799917200,"end":1800003600,"metric":"total","aggregation":"sum","bucketSeconds":3600,"buckets":24,"series":[{"points":[\#(points),500]},{"points":[\#(points),300]}],"truncated":false}"#
        case "/proxy/api/quota-pool", "/pool/api/quota-pool":
            assert(auth == "Bearer sample-key" && url.query == nil)
            status = 200
            json = #"""
            {"schema":"ocx.quota-pool/1","providers":[{"provider":"openai-codex","accounts":[
              {"provider":"openai-codex","accountRef":"opaque","label":"main","plan":"plus","state":"available","windows":[
                {"kind":"burst_5h","label":"5-hour","usedPercent":20,"windowSeconds":18000,"resetsAt":"2027-01-15T10:00:00Z"},
                {"kind":"weekly","label":"Week","used":4,"limit":10},{"kind":"daily","label":"Expired","usedPercent":95,"resetsAt":"2027-01-01T00:00:00Z"}]},
              {"provider":"openai-codex","accountRef":"opaque","state":"paused","windows":[]},
              {"provider":"openai-codex","accountRef":"b","state":"paused","windows":[]},
              {"provider":"openai-codex","accountRef":"c","state":"reauth","windows":[]},
              {"provider":"openai-codex","accountRef":"d","state":"unknown","windows":[{"kind":"custom","label":"Missing"}]},
              {"provider":"openai-codex","accountRef":"e","state":"exhausted","windows":[{"kind":"weekly","label":"Week","exhausted":true}]}
            ]}]}
            """#
        case "/lb/api/dashboard-auth/session":
            status = 200
            json = #"{"authenticated":false,"passwordRequired":true}"#
        case let page where page.hasSuffix("/api/auth/status") || page.hasSuffix("/api/dashboard-auth/session"):
            status = 200
            json = "<html>"
        case "/partial/api/quota-pool", "/partial/api/usage/timeline", "/empty/api/v1/me/usage",
             "/invalid/api/usage/chart", "/pool/api/usage", "/pool/api/usage/timeline":
            status = 404
            json = "{}"
        case "/proxy/key/info":
            assert(auth == "Bearer sample-key" && url.query == nil)
            status = 200
            json = #"{"key":"sample-key","info":{"spend":3.5,"max_budget":10,"budget_reset_at":"2027-01-01T00:00:00Z","budget_duration":"30d","status":"active","budget_limits":[{"budget_duration":"1d","max_budget":4,"reset_at":"2027-01-16T00:00:00+00:00"},{"budget_duration":"5h","max_budget":10}],"budget_limits_usage":{"1d":{"current_spend":1}}}}"#
        case "/expired/key/info":
            status = 200
            json = #"{"info":{"spend":0,"max_budget":null,"status":"expired"}}"#
        case "/proxy/api/usage/om-usage":
            assert(auth == "Bearer sample-key" && url.query == "format=json")
            status = 200
            json = #"{"allowed":true,"personal":{"fiveHourSpentUsd":2,"fiveHourLimitUsd":4,"dailySpentUsd":10,"dailyLimitUsd":10},"providers":[{"provider":"claude","connectionId":"123abc","quotas":{"Weekly":{"used":40,"total":200,"resetAt":"2027-01-01T00:00:00Z"},"5h":{"remainingPercentage":25}}}],"provider":{"provider":"claude","connectionId":"123abc","quotas":{"5h":{"usedPercentage":90}}}}"#
        case "/denied/api/usage/om-usage":
            status = 403
            json = #"{"allowed":false,"error":{"message":"sample-key"}}"#
        case "/empty/api/usage/om-usage", "/retention/api/usage/om-usage":
            status = 200
            json = #"{"allowed":true,"personal":null,"provider":null,"providers":[]}"#
        case "/proxy/api/usage/stats":
            assert(auth == nil && url.query == "period=24h")
            status = 200
            json = #"{"totalRequests":3,"totalPromptTokens":300,"totalCompletionTokens":60,"totalCachedTokens":50,"totalCost":0.75,"byAccount":{"one":{"connectionId":"abc","accountName":"User A","provider":"claude","requests":1,"promptTokens":100,"completionTokens":20,"cost":0.25},"two":{"connectionId":"abc","accountName":"User A","provider":"claude","requests":2,"promptTokens":200,"completionTokens":40,"cost":0.5}},"byProvider":{"claude":{"requests":3,"promptTokens":300,"completionTokens":60}},"byModel":{"alpha":{"rawModel":"model-a","requests":1,"promptTokens":100,"completionTokens":20}},"byApiKey":{"sample-key":{}}}"#
        case "/invalid/api/usage/stats":
            status = 200
            json = #"{"totalRequests":3,"totalPromptTokens":9223372036854775807,"totalCompletionTokens":1}"#
        case "/proxy/api/usage":
            assert(auth == "Bearer sample-key" && url.query == "since=1799913600000&until=1800000000000")
            status = 200
            json = #"{"customWindow":true,"since":1799913600000,"until":1800000000000,"summary":{"requests":5,"totalTokens":800,"estimatedCostUsd":0.5,"pricedRequests":4},"accounts":[{"accountLogLabel":"main","ambiguous":true,"requests":5,"totalTokens":800}],"providers":[{"provider":"openai","requests":5,"totalTokens":800}],"models":[{"model":"model-b","requests":5,"totalTokens":800}],"days":[{"date":"2027-01-15","requests":5,"totalTokens":800}]}"#
        case "/partial/api/usage":
            status = 200
            json = #"{"historyTruncated":true,"customWindow":true,"summary":{"requests":3,"totalTokens":1}}"#
        default: fatalError("Unexpected gateway request")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct PoolBarTests {
    static func main() async {
        if CommandLine.arguments.contains("--runtime-cache") {
            try! await runtimeCacheTests()
            return
        }
        if CommandLine.arguments.contains("--credential-store") {
            credentialStoreCrossProcessTests()
            return
        }
        // Provider & Plan mapping
        assert(ProviderKind(rawProvider: "anthropic") == .claude)
        assert(ProviderKind(rawProvider: "chatgpt") == .codex)
        assert(ProviderKind(rawProvider: "github-copilot") == .copilot)
        assert(ProviderKind(rawProvider: "xai") == .grok)
        assert(ProviderKind(rawProvider: "moonshot") == .kimi)
        assert(ProviderKind(rawProvider: "agy") == .antigravity)
        assert(ProviderKind(rawProvider: "opencode") == .opencode)
        assert(ProviderKind(rawProvider: "swe2") == .devin)
        assert(ProviderKind(rawProvider: "zcode") == .zcode)
        assert(ProviderKind(rawProvider: "glm") == .zcode)

        assert(parseClaudeProfilePlan([
            "account": ["has_claude_max": true],
            "organization": ["rate_limit_tier": "default_claude_max_20x", "plan_display_name": "Ultra"],
        ]) == "Ultra")
        assert(parseClaudeProfilePlan([
            "account": ["has_claude_max": true],
            "organization": ["rate_limit_tier": "default_claude_max_5x"],
        ]) == "Max")
        assert(parseClaudeProfilePlan(["account": ["has_claude_pro": true]]) == "Pro")
        assert(formatPlanName("prolite") == "Prolite")
        assert(formatPlanName("promax") == "Promax")

        // Claude Ultra scoped Fable / Mythos + cedar_ember resets
        let now = ISO8601DateFormatter().date(from: "2026-12-06T00:00:00Z")!
        let ultra = AccountQuota(provider: "claude", json: [
            "five_hour": NSNull(),
            "seven_day": ["utilization": 83.0, "resets_at": "2026-12-11T14:59:59Z"],
            "limits": [
                ["kind": "weekly_all", "group": "weekly", "percent": 83, "resets_at": "2026-12-11T14:59:59Z"],
                [
                    "kind": "weekly_scoped", "group": "weekly", "percent": 100, "percent_precise": 100.0,
                    "resets_at": "2026-12-11T14:59:59Z",
                    "scope": ["model": ["display_name": "Fable"]],
                ],
            ],
            "claude_profile": [
                "account": ["has_claude_max": true],
                "organization": ["uuid": "11111111-2222-3333-4444-555555555555", "plan_display_name": "Ultra"],
            ],
            "cedar_ember": [
                "eligible": true,
                "at_limit": false,
                "next_grant_id": "full-reset-2611",
                "grants": [
                    [
                        "id": "full-reset-2611", "label": "One full limit reset",
                        "resets_total": 1, "resets_left": 1,
                        "ends_at": "2026-12-10T22:00:00Z",
                        "clears": ["seven_day", "seven_day_overage_included"],
                        "paused": false, "usable_now": true, "use_requires_limit": false,
                    ],
                    [
                        "id": "launch-2610-fable", "label": "One Fable reset",
                        "resets_total": 1, "resets_left": 1,
                        "ends_at": "2027-03-09T07:59:00Z",
                        "clears": ["seven_day_overage_included"],
                        "paused": false, "usable_now": true, "use_requires_limit": false,
                    ],
                ],
            ],
        ], now: now)
        assert(ultra.plan == "Ultra")
        assert(ultra.windows.count == 2)
        assert(ultra.windows[0].label == "Weekly" && ultra.windows[0].remaining == 17.0)
        assert(ultra.windows[1].label == "Fable / Mythos" && ultra.windows[1].remaining == 0.0)
        assert(ultra.resetOptions.count == 2)
        assert(ultra.resetOptions[0].buttonTitle == "1 full")
        assert(ultra.resetOptions[1].buttonTitle == "1 fable")

        // Menu bar split windows
        let ultraBar = selectMenuBarWindows(from: ultra.windows, showFiveHours: true, showWeekly: true, showFable: true)
        assert(ultraBar.count == 2 && ultraBar[0].tag == "W" && ultraBar[1].tag == "F" && ultraBar[1].remaining == 0.0)

        // Codex windows are named by their length: a Free plan has one 30-day window and an empty second one
        func codexLabels(_ primary: Int, _ secondary: Int) -> [String] {
            AccountQuota(provider: "codex", json: ["rate_limit": [
                "primary_window": ["limit_window_seconds": primary, "used_percent": 25.0],
                "secondary_window": ["limit_window_seconds": secondary, "used_percent": 0.0],
            ]], now: now).windows.map(\.label)
        }
        assert(codexLabels(2_592_000, 0) == ["Monthly"])
        assert(codexLabels(17_940, 604_800) == ["5h", "Weekly"])
        assert(codexLabels(86_400, 9_000_000) == ["Daily", "Secondary"])

        // Codex reset credits
        let codex = AccountQuota(provider: "codex", json: [
            "rate_limit": ["primary_window": ["limit_window_seconds": 18000, "used_percent": 60.0]],
            "rate_limit_reset_credits": [
                "available_count": 2,
                "credits": [
                    ["id": "c_late", "status": "available", "expires_at": "2027-03-01T00:00:00Z"],
                    ["id": "c_soon", "status": "available", "expires_at": "2026-12-15T00:00:00Z"],
                ],
            ],
        ], now: now)
        assert(codex.resetOptions.count == 1 && codex.resetOptions[0].buttonTitle == "2 resets")
        if case .codexCredit(let cid) = codex.resetOptions[0].kind {
            assert(cid == "c_soon")
        } else { assertionFailure("Expected codexCredit") }

        // A server's explicit zero must also remove the previous action and expiry.
        let noCredits = AccountQuota(provider: "codex", json: [
            "rate_limit_reset_credits": ["applicable_available_count": 0, "available_count": 2],
        ], now: now).mergingMetadata(from: codex)
        assert(noCredits.resetCredits == 0 && noCredits.creditExpiry == nil && noCredits.resetOptions.isEmpty)
        let ineligible = AccountQuota(provider: "claude", json: [
            "cedar_ember": ["eligible": false],
        ], now: now).mergingMetadata(from: ultra)
        assert(ineligible.resetOptions.isEmpty && ineligible.resetCredits == 0)
        let newCredit = AccountQuota(provider: "codex", json: [
            "rateLimitResetCredits": ["availableCount": 1],
        ], now: now).mergingMetadata(from: codex)
        assert(newCredit.creditExpiry == nil && newCredit.resetOptions.first?.remainingCount == 1)
        let oldCache = AccountQuota(windows: [], resetCredits: 0, creditExpiry: codex.creditExpiry, resetOptions: codex.resetOptions)
        assert(oldCache.currentCredits(at: now).resetOptions.isEmpty)
        let partiallyExpired = ultra.currentCredits(at: now.addingTimeInterval(8 * 86_400))
        assert(partiallyExpired.resetCredits == 1 && partiallyExpired.resetOptions.first?.buttonTitle == "1 fable")
        assert(partiallyExpired.creditExpiry == ultra.resetOptions.last?.expiresAt)

        // From the command line, the longest limit that a credit clears decides: a used-up 5h limit comes back by itself, a used credit does not
        let (full, fable) = (ultra.resetOptions[0], ultra.resetOptions[1])
        assert(resetCreditLimit(for: full, in: ultra.windows) == ultra.windows[0])
        assert(resetCreditLimit(for: fable, in: ultra.windows) == ultra.windows[1])
        // Without the weekly limit in the answer, nothing is known about it
        assert(resetCreditLimit(for: full, in: [ultra.windows[1]]) == nil)
        // Codex: only the weekly limit. "5h" and "Daily" come back soon, and "Monthly" can be the spending limit of the workspace, which a credit does not clear
        let codexRows = ["5h", "Daily", "Monthly", "Review Weekly"].map { QuotaWindow(label: $0, remaining: 0, reset: nil, duration: nil) }
        assert(resetCreditLimit(for: codex.resetOptions[0], in: codexRows) == nil)
        assert(resetCreditLimit(for: codex.resetOptions[0], in: codexRows + [ultra.windows[0]]) == ultra.windows[0])

        // Codex answers HTTP 200 also when it used no credit
        assert((try? codexResetMessage(["code": "reset", "windows_reset": 2])) == "Reset 2 quota windows.")
        assert((try? codexResetMessage(["code": "reset", "windowsReset": 1])) == "Reset 1 quota window.")
        for (code, alreadyUsed) in [("nothing_to_reset", false), ("no_credit", false), ("already_redeemed", true), ("something_new", nil), (nil, nil)] as [(String?, Bool?)] {
            do {
                _ = try codexResetMessage(code.map { ["code": $0, "windows_reset": 0] })
                assertionFailure("\(code ?? "no answer") passed as a reset")
            } catch { assert((error as? ResetCreditNotUsed)?.alreadyUsed == alreadyUsed, code ?? "no answer") }
        }

        // Codex workspace monthly credit limit (spend_control) with no 5h/weekly windows
        let codexMonthly = AccountQuota(provider: "codex", json: [
            "plan_type": "business",
            "rate_limit": ["allowed": true, "limit_reached": false, "primary_window": NSNull(), "secondary_window": NSNull()],
            "credits": ["has_credits": true, "unlimited": false, "balance": NSNull()],
            "spend_control": [
                "reached": false,
                "individual_limit": [
                    "limit": "10000", "used": "6666.441387057304", "remaining": "3333.558612942696",
                    "used_percent": 67, "remaining_percent": 33,
                    "reset_after_seconds": 2_246_401, "reset_at": 1_798_761_601,
                ],
            ],
        ], now: now)
        assert(codexMonthly.windows == [QuotaWindow(
            label: "Monthly", remaining: 33,
            reset: Date(timeIntervalSince1970: 1_798_761_601), duration: 31 * 86_400
        )])
        assert(codexMonthly.balance == "\(6_666.0.formatted()) / \(10_000.0.formatted()) credits")
        // A non-credit unit keeps the bar but must not be labeled as credits
        let codexUSD = AccountQuota(provider: "codex", json: [
            "spend_control": ["reached": false, "individual_limit": [
                "unit": "usd", "limit": "50", "used": "10", "remaining_percent": 80, "reset_at": 1_798_761_601,
            ]],
        ], now: now)
        assert(codexUSD.windows.first?.remaining == 80 && codexUSD.balance == nil)

        // Claude usage credits (extra_usage): amounts are in cents, and the cap resets with the UTC calendar month
        let claudeCredits = AccountQuota(provider: "claude", json: [
            "five_hour": ["utilization": 28.0, "resets_at": "2026-12-06T04:00:00Z"],
            "extra_usage": ["is_enabled": true, "monthly_limit": 30_000, "used_credits": 30_016, "utilization": 100.05, "currency": "USD"],
        ], now: now)
        assert(claudeCredits.windows.last == QuotaWindow(
            label: "Extra usage", remaining: 0,
            reset: ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z")!, duration: 31 * 86_400
        ))
        assert(claudeCredits.balance == "$300.16 / $300.00 credits")
        // Without utilization the bar comes from the amounts; without a cap only the spend shows
        let claudeNoUtilization = AccountQuota(provider: "claude", json: [
            "extra_usage": ["is_enabled": true, "monthly_limit": 5_000, "used_credits": 1_234, "utilization": NSNull()],
        ], now: now)
        assert(abs((claudeNoUtilization.windows.first?.remaining ?? 0) - 75.32) < 0.001)
        let claudeNoCap = AccountQuota(provider: "claude", json: [
            "extra_usage": ["is_enabled": true, "monthly_limit": NSNull(), "used_credits": 1_234, "utilization": NSNull()],
        ], now: now)
        assert(claudeNoCap.windows.isEmpty && claudeNoCap.balance == "$12.34 credits used")
        let claudeCreditsOff = AccountQuota(provider: "claude", json: [
            "extra_usage": ["is_enabled": false, "monthly_limit": 30_000, "used_credits": 100, "utilization": 0.33],
        ], now: now)
        assert(claudeCreditsOff.windows.isEmpty && claudeCreditsOff.balance == nil)

        // A live Claude profile reporting Max 20x shows as Ultra (the stored server tier can be stale Pro)
        let upgraded = AccountQuota(provider: "claude", json: [
            "five_hour": ["utilization": 0.0],
            "claude_profile": [
                "organization": ["organization_type": "claude_max", "rate_limit_tier": "default_claude_max_20x"],
                "account": ["has_claude_max": true, "has_claude_pro": false],
            ],
        ], now: now)
        assert(upgraded.plan == "Ultra")

        // Reset credit expiry label and tiered alerts
        let hour: TimeInterval = 3600
        assert(resetExpiryInfo(now.addingTimeInterval(55 * hour), now: now)?.urgency == .relaxed)
        assert(resetExpiryInfo(now.addingTimeInterval(55 * hour), now: now)?.text == "2d 7h left")
        assert(resetExpiryInfo(now.addingTimeInterval(20 * hour), now: now)?.urgency == .soon)
        assert(resetExpiryInfo(now.addingTimeInterval(2 * hour), now: now)?.urgency == .urgent)
        let farExpiry = now.addingTimeInterval(9 * 24 * hour)
        let farFormatter = DateFormatter(); farFormatter.locale = Locale(identifier: "en_US_POSIX"); farFormatter.dateFormat = "MMM d"
        assert(resetExpiryInfo(farExpiry, now: now)?.text == "until \(farFormatter.string(from: farExpiry))")
        assert(resetExpiryInfo(farExpiry, now: now)?.urgency == .relaxed)
        assert(resetExpiryInfo(now.addingTimeInterval(-hour), now: now) == nil)
        assert(resetExpiryInfo(nil, now: now) == nil)
        assert(resetExpiryAlertToDeliver(left: 60 * hour, delivered: [], keyPrefix: "k") == nil)
        let first = resetExpiryAlertToDeliver(left: 40 * hour, delivered: [], keyPrefix: "k")
        assert(first?.key == "k|48h")
        assert(resetExpiryAlertToDeliver(left: 30 * hour, delivered: Set(first!.covered), keyPrefix: "k") == nil)
        // A credit first seen with 2h left yields one 3h alert and counts the wider tiers as delivered
        let late = resetExpiryAlertToDeliver(left: 2 * hour, delivered: [], keyPrefix: "k")
        assert(late?.key == "k|3h" && late?.covered.count == 3)
        assert(resetExpiryAlertToDeliver(left: 10 * hour, delivered: Set(first!.covered), keyPrefix: "k")?.key == "k|12h")
        assert(resetExpiryAlertToDeliver(left: -1, delivered: [], keyPrefix: "k") == nil)

        // Codex credit balance: spent only after a window is exhausted
        let creditWindow: (Double, String) -> AccountQuota = { used, balance in
            AccountQuota(provider: "codex", json: [
                "rate_limit": ["primary_window": ["limit_window_seconds": 18000, "used_percent": used]],
                "credits": ["has_credits": true, "unlimited": false, "balance": balance],
            ], now: now)
        }
        assert(creditWindow(100.0, "12.5").balance == "Using credits · 12.5")
        assert(creditWindow(40.0, "12.5").balance == "12.5 credits")
        assert(creditWindow(100.0, "0").balance == nil)

        // Kimi quota parsing
        let kimi = AccountQuota(provider: "kimi", json: [
            "limits": [
                [
                    "window": ["duration": 5, "timeUnit": "HOURS"],
                    "detail": ["used": 25, "limit": 100, "reset_at": "2026-12-06T05:00:00Z"],
                ],
            ],
            "usages": [
                "limit_month_code": ["used_ratio": 0.40],
            ],
        ], now: now)
        assert(kimi.windows.count == 2)
        assert(kimi.windows[0].label == "5h" && kimi.windows[0].remaining == 75.0)
        assert(kimi.windows[1].label == "Code Monthly" && abs((kimi.windows[1].remaining ?? 0) - 60.0) < 0.01)

        // The Kimi CLI reads `usage` as the weekly limit, next to the 5h window in `limits`
        let kimiWeekly = AccountQuota(provider: "kimi", json: [
            "usage": ["limit": "100", "used": "80", "remaining": "20", "resetTime": "2026-12-12T00:00:00Z"],
            "limits": [
                ["window": ["duration": 300, "timeUnit": "TIME_UNIT_MINUTE"], "detail": ["limit": "100", "remaining": "90", "resetTime": "2026-12-06T03:00:00Z"]],
            ],
            "usages": ["limit_month_total": ["used_ratio": 0.4]],
        ], now: now)
        assert(kimiWeekly.windows.map(\.label) == ["5h", "Weekly", "Monthly"] && kimiWeekly.windows.map(\.remaining) == [90, 20, 60])
        assert(AccountQuota(provider: "kimi", json: ["usage": ["limit": "100"]], now: now).windows.first?.remaining == 100) // zero use is left out

        // Copilot reports its reset as a plain date
        let copilot = AccountQuota(provider: "copilot", json: [
            "quota_reset_date": "2027-01-01",
            "quota_snapshots": ["premium_interactions": ["percent_remaining": 42.5]],
        ], now: now)
        assert(copilot.windows.first?.reset == ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z"))
        let copilotTimed = AccountQuota(provider: "copilot", json: [
            "quota_reset_date": "2027-01-15", "quota_reset_date_utc": "2027-01-15T14:30:00.000Z",
            "quota_snapshots": ["premium_interactions": ["percent_remaining": 42.5]],
        ], now: now)
        assert(copilotTimed.windows.first?.reset == ISO8601DateFormatter().date(from: "2027-01-15T14:30:00Z"))

        // Grok / xAI quota parsing
        let grok = AccountQuota(provider: "grok", json: [
            "weekly": ["used_percent": 30.0, "reset_at": "2026-12-12T00:00:00Z"],
            "monthly": ["credits_used": 200, "credits_limit": 1000],
        ], now: now)
        assert(grok.windows.count == 2)
        assert(grok.windows[0].label == "Weekly" && grok.windows[0].remaining == 70.0)
        assert(grok.windows[1].label == "Monthly" && grok.windows[1].remaining == 80.0)
        // xAI answers in two views: credits for the current period, and a monthly amount that only some plans have
        let grokReset = ISO8601DateFormatter().date(from: "2026-12-12T00:00:00Z")
        let grokPeriod: [String: Any] = ["currentPeriod": ["type": "USAGE_PERIOD_TYPE_WEEKLY", "start": "2026-12-05T00:00:00Z", "end": "2026-12-12T00:00:00Z"]]
        let grokCredits = grokPeriod.merging(["creditUsagePercent": 12.5]) { $1 }
        func grokRows(_ config: [String: Any], monthlyLimit: Int) -> [QuotaWindow] {
            let month: [String: Any] = ["monthlyLimit": ["val": monthlyLimit], "used": ["val": monthlyLimit / 5], "billingPeriodEnd": "2026-12-12T00:00:00Z"]
            return AccountQuota(provider: "xai", json: ["config": config, "monthly_billing": ["config": month]], now: now).windows
        }
        let grokWeekly = QuotaWindow(label: "Weekly", remaining: 87.5, reset: grokReset, duration: 604_800)
        let grokMonthly = QuotaWindow(label: "Monthly", remaining: 80, reset: grokReset, duration: 2_592_000)
        assert(grokRows(grokCredits, monthlyLimit: 0) == [grokWeekly])
        assert(grokRows(grokCredits, monthlyLimit: 15_000) == [grokWeekly, grokMonthly])
        // The percentage is missing when only the monthly amount counts, but also when it is zero or not known
        assert(grokRows(grokPeriod, monthlyLimit: 15_000) == [grokMonthly])
        assert(grokRows(grokPeriod, monthlyLimit: 0) == [QuotaWindow(label: "Weekly", remaining: nil, reset: grokReset, duration: 604_800)])

        // Antigravity / Gemini quota parsing
        let gemini = AccountQuota(provider: "gemini", json: [
            "groups": [
                [
                    "displayName": "Gemini Pro",
                    "buckets": [
                        ["window": "5h", "remainingFraction": 0.65, "resetTime": "2026-12-06T04:00:00Z"],
                    ],
                ],
            ],
        ], now: now)
        assert(gemini.windows.count == 1)
        assert(gemini.windows[0].label == "Gemini Pro · 5h" && gemini.windows[0].remaining == 65.0)

        // Z.ai / ZCode quota parsing
        let zcode = AccountQuota(provider: "zcode", json: [
            "code": 200,
            "data": [
                "level": "pro",
                "limits": [
                    ["type": "TOKENS_LIMIT", "unit": 3, "percentage": 16, "nextResetTime": 1_796_600_000_000],
                    ["type": "TOKENS_LIMIT", "unit": 6, "percentage": 4, "nextResetTime": 1_797_000_000_000],
                    ["type": "TIME_LIMIT", "unit": 5, "percentage": 10],
                ],
            ],
        ], now: now)
        assert(zcode.plan == "Pro" && zcode.windows.count == 3)
        assert(zcode.windows[0].label == "5h" && zcode.windows[0].remaining == 84.0)
        assert(zcode.windows[1].label == "Weekly" && zcode.windows[1].remaining == 96.0)
        assert(zcode.windows[2].label == "MCP Monthly" && zcode.windows[2].remaining == 90.0)

        // Devin & OpenCode quota parsing
        let devin = AccountQuota(provider: "devin", json: ["billed_acus": 25.0, "acu_limit": 100.0, "remaining_acus": 75.0], now: now)
        assert(devin.windows.count == 1 && devin.windows[0].label == "ACU" && devin.windows[0].remaining == 75.0)
        assert(devin.balance == "75 ACUs")

        let opencode = AccountQuota(provider: "opencode", json: ["used_usd": 12.0, "limit_usd": 40.0, "balance": 28.0], now: now)
        assert(opencode.windows.count == 1 && opencode.windows[0].remaining == 70.0 && opencode.balance == "$28.00")

        // codex-lb timeframe mapping regression test
        assert(UsagePeriod.day.codexLBTimeframe == "1d")
        assert(UsagePeriod.week.codexLBTimeframe == "7d")
        assert(UsagePeriod.month.codexLBTimeframe == "30d")
        // EasyCLIProxyAPI ignores a field that it does not know and then counts its whole history
        let range = UsagePeriod.day.easyCPAQuery(ending: Date(timeIntervalSince1970: 1_800_000_000)) as? [String: String]
        assert(range == ["start": "2027-01-14T08:00:00Z", "end": "2027-01-15T08:00:00Z"])

        // Account deduplication & optimistic mutation
        let directDup = PoolAccount(
            id: "direct:1", sourceID: "direct", sourceKind: .direct, sourceName: "Direct",
            rawAccountID: "1", authIndex: nil, accountID: "acct-1", providerKind: .codex,
            displayName: "user@example.com", detailSubtitle: "Direct", note: nil,
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .available, plan: "Plus", priority: nil, routingPolicy: nil,
            securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        let lbAccount = PoolAccount(
            id: "codexlb:s1:acct-1", sourceID: "s1", sourceKind: .codexLB, sourceName: "codex-lb",
            rawAccountID: "acct-1", authIndex: nil, accountID: "acct-1", providerKind: .codex,
            displayName: "user@example.com", detailSubtitle: "codex-lb", note: nil,
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .available, plan: "Plus", priority: nil, routingPolicy: "normal",
            securityWorkAuthorized: false, limitWarmupEnabled: false, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        assert(deduplicatePoolAccounts([directDup, lbAccount], enabled: true).count == 1)
        assert(deduplicatePoolAccounts([directDup, lbAccount], enabled: true).first?.sourceKind == .codexLB)
        assert(deduplicatePoolAccounts([directDup, lbAccount], enabled: false).count == 2)
        func seat(_ kind: PoolSourceKind, _ name: String) -> PoolAccount {
            PoolAccount(
                id: "\(kind):\(name)", sourceID: "s1", sourceKind: kind, sourceName: "Test",
                rawAccountID: name, authIndex: nil, accountID: "workspace-1", providerKind: .codex,
                displayName: name, detailSubtitle: "Test", note: nil,
                disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
                state: .available, plan: "Team", priority: nil, routingPolicy: nil,
                securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
                runtimeRequests: nil, capabilities: PoolAccountCapabilities()
            )
        }
        // CLIProxyAPI shows the file name of an account without an email
        for (server, shown) in [("ops@example.com", 2), ("dev@example.com", 1), ("Alias", 1),
                                ("codex-1a2b-ops@example.com-team.json", 2), ("codex-1a2b-dev@example.com-team.json", 1)] {
            assert(deduplicatePoolAccounts([seat(.direct, "dev@example.com"), seat(.easyCLIProxyAPI, server)], enabled: true).count == shown)
        }

        let mutated = lbAccount.updating(disabled: true, state: .paused, routingPolicy: .some("burn_first"))
        assert(mutated.disabled == true && mutated.state == .paused && mutated.routingPolicy == "burn_first")

        // Local CLI JSONL usage scanner (Claude streaming dedup + Codex token_count)
        let claudeJSONL = """
        {"timestamp":"2026-12-05T22:00:00Z","message":{"id":"msg_1","model":"claude-sonnet-4-6","usage":{"input_tokens":100,"output_tokens":50,"cache_read_input_tokens":1000,"cache_creation_input_tokens":200}}}
        {"timestamp":"2026-12-05T22:00:01Z","message":{"id":"msg_1","model":"claude-sonnet-4-6","usage":{"input_tokens":100,"output_tokens":300,"cache_read_input_tokens":1000,"cache_creation_input_tokens":200}}}
        {"timestamp":"2026-12-05T23:00:00Z","message":{"id":"msg_2","model":"claude-opus-4-6","usage":{"input_tokens":500,"output_tokens":1000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
        """
        let claudeRecs = LocalUsageScanner.parseClaudeJSONL(claudeJSONL, since: now.addingTimeInterval(-86_400))
        assert(claudeRecs.count == 2)
        let claudeAgg = LocalUsageScanner.aggregate(claudeRecs)!
        assert(claudeAgg.totalRequests == 2)
        assert(claudeAgg.totalTokens == (100 + 300 + 1000 + 200) + (500 + 1000))
        assert((claudeAgg.estimatedCost ?? 0) > 0.03)

        let codexJSONL = """
        {"timestamp":"2026-12-05T22:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":12000,"cached_input_tokens":10000,"output_tokens":500,"reasoning_output_tokens":100}}}}
        """
        let codexRecs = LocalUsageScanner.parseCodexJSONL(codexJSONL, since: now.addingTimeInterval(-86_400))
        assert(codexRecs.count == 1)
        assert(codexRecs[0].inputTokens == 2000 && codexRecs[0].cacheReadTokens == 10000 && codexRecs[0].outputTokens == 500)

        let incompleteDetail = """
        {"timestamp":"2026-12-05T22:12:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":450},"last_token_usage":{}}}}
        {"timestamp":"2026-12-05T22:13:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":450},"last_token_usage":{}}}}
        {"timestamp":"2026-12-05T22:14:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":470},"last_token_usage":{"input_tokens":0,"output_tokens":0}}}}
        """
        let deltas = LocalUsageScanner.parseCodexJSONL(incompleteDetail, since: now.addingTimeInterval(-86400))
        assert(deltas.map(\.totalTokens) == [450, 20])
        // After a context-window error Codex sets its counter to the window size: up from 101,000, or down from 505,000. That is no request
        func tokenCount(_ total: Int, input: Int = 100_000, output: Int = 1_000, last: Int = 101_000) -> String {
            #"{"timestamp":"2026-12-05T22:20:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"output_tokens":\#(output),"total_tokens":\#(last)}}}}"#
        }
        for (before, last) in [(101_000, 157_400), (505_000, 0)] {
            let lines = [tokenCount(before), tokenCount(258_400, input: 0, output: 0, last: last), tokenCount(359_400)]
            let counted = LocalUsageScanner.parseCodexJSONL(lines.joined(separator: "\n"), since: now.addingTimeInterval(-86400))
            assert(counted.map(\.totalTokens) == [101_000, 101_000], "\(before)")
        }
        let mixedLogs = """
        {"timestamp":"2026-12-05T22:15:00Z","usage":{"input_tokens":1e90,"output_tokens":5}}
        {"timestamp":"2026-12-05T22:16:00Z","usage":{"input_tokens":-1,"output_tokens":50}}
        {"timestamp":"2026-12-05T22:17:00Z","usage":{"input_tokens":9223372036854775807,"output_tokens":50}}
        {"timestamp":"2026-12-05T22:18:00Z","usage":{"input_tokens":"25","output_tokens":7}}
        """
        let valid = LocalUsageScanner.parseClaudeJSONL(mixedLogs, since: now.addingTimeInterval(-86400))
        assert(valid.map(\.totalTokens) == [32])
        assert(countSum([Int.max, 1]) == nil && countSum([4, -1]) == nil)
        assert(quotaInt(NSNumber(value: true)) == nil && quotaInt(1.0) == 1)
        assert(quotaInt(1e90) == nil && quotaDate(1e90) == nil)

        // Provider status page parser
        let okStatus = Data("{\"status\":{\"indicator\":\"none\",\"description\":\"All Systems Operational\"},\"page\":{\"url\":\"https://status.claude.com\"}}".utf8)
        assert(ProviderStatusMonitor.parseStatusPage(provider: .claude, data: okStatus, fallbackPageURL: URL(string: "https://status.claude.com")!) == nil)

        let badStatus = Data("{\"status\":{\"indicator\":\"minor\",\"description\":\"Elevated API errors\"},\"page\":{\"url\":\"https://status.openai.com\"}}".utf8)
        let inc = ProviderStatusMonitor.parseStatusPage(provider: .codex, data: badStatus, fallbackPageURL: URL(string: "https://status.openai.com")!)
        assert(inc != nil && inc?.severity == .minor && inc?.description == "Elevated API errors")

        // UsagePeriod cycle & status summary formatting
        assert(UsagePeriod.day.next == .week && UsagePeriod.week.next == .month && UsagePeriod.month.next == .day)
        let summary = formatStatusSummaryReport(accounts: [lbAccount], quotas: [lbAccount.id: codex], incidentLines: ["OpenAI: Elevated API errors"], now: now)
        assert(summary.contains("PoolBar Status (1/1 active)") && summary.contains("⚠ OpenAI: Elevated API errors") && summary.contains("user@example.com"))

        // Routing, PKCE, URL, and update checks
        assert(nextRoutingPriority(after: 0) == 1)
        assert(nextRoutingPriority(after: 1) == -1)
        assert(nextCodexLBRoutingPolicy(after: "normal") == "burn_first")
        assert(nextCodexLBRoutingPolicy(after: "burn_first") == "preserve")
        let routingCycle = codexLBRoutingPolicies.map(\.policy)
        assert(routingCycle == ["normal", "burn_first", "preserve"])
        assert(zip(routingCycle, routingCycle.dropFirst() + routingCycle.prefix(1)).allSatisfy { nextCodexLBRoutingPolicy(after: $0) == $1 })

        // Card density: older settings decode as comfortable, and compact cards fill the list with whole cards.
        let legacyPrefs = try! JSONDecoder().decode(PoolPreferences.self, from: Data(#"{"themeRaw":"Dark"}"#.utf8))
        assert(legacyPrefs.cardDensity == .comfortable && legacyPrefs.theme == .dark)
        assert(try! JSONDecoder().decode(PoolPreferences.self, from: Data(#"{"cardDensityRaw":"Huge"}"#.utf8)).cardDensity == .comfortable)
        var compactPrefs = PoolPreferences()
        compactPrefs.cardDensityRaw = CardDensity.compact.rawValue
        assert(try! JSONDecoder().decode(PoolPreferences.self, from: JSONEncoder().encode(compactPrefs)).cardDensity == .compact)
        assert(visibleCardListHeight(Array(repeating: 138, count: 15), gap: 8, maxCards: 4, budget: .greatestFiniteMagnitude) == 576)
        assert(visibleCardListHeight([138, 174, 138, 138, 138], gap: 8, maxCards: 4, budget: .greatestFiniteMagnitude) == 612)
        assert(visibleCardListHeight(Array(repeating: 58, count: 15), gap: 6, maxCards: .max, budget: 576) == 9 * 58 + 8 * 6)
        assert(visibleCardListHeight(Array(repeating: 58, count: 15), gap: 6, maxCards: .max, budget: 706) == 11 * 58 + 10 * 6)
        assert(visibleCardListHeight([58, 84, 58], gap: 6, maxCards: .max, budget: 576) == 212)
        assert(visibleCardListHeight([700, 58], gap: 6, maxCards: .max, budget: 576) == 700)
        assert(visibleCardListHeight([], gap: 6, maxCards: .max, budget: 576) == 0)

        let detailNow = Date(timeIntervalSince1970: 1_800_000_000)
        let resetSoon = compactQuotaDetail(reset: detailNow.addingTimeInterval(4 * 3600 + 27 * 60), note: nil, paceText: "On pace", now: detailNow)
        assert(resetSoon?.text == "4h 27m" && resetSoon?.runsOut == nil)
        let runsOut = compactQuotaDetail(reset: detailNow.addingTimeInterval(5 * 86_400 + 3 * 3600), note: nil, paceText: "Runs out in 3d 17h", now: detailNow)
        assert(runsOut?.text == "5d 3h" && runsOut?.runsOut == "Out 3d")
        assert(compactQuotaDetail(reset: detailNow.addingTimeInterval(3600), note: nil, paceText: "Runs out in 42m", now: detailNow)?.runsOut == "Out 42m")
        assert(compactQuotaDetail(reset: detailNow.addingTimeInterval(-60), note: nil, paceText: nil, now: detailNow)?.text == "Reset due")
        assert(compactQuotaDetail(reset: nil, note: "Last 7 days", paceText: nil, now: detailNow)?.text == "Last 7 days")
        assert(compactQuotaDetail(reset: nil, note: "", paceText: nil, now: detailNow) == nil)

        // A spent weekly or monthly cap fades the windows that reset before it frees up.
        func window(_ label: String, _ remaining: Double?, resetIn: TimeInterval?) -> QuotaWindow {
            QuotaWindow(label: label, remaining: remaining, reset: resetIn.map { detailNow.addingTimeInterval($0) }, duration: nil)
        }
        let spentWeek = blockedQuotaWindows([window("5h", 100, resetIn: 4 * 3600), window("Weekly", 0, resetIn: 3 * 86_400),
                                             window("Fable / Mythos", 29, resetIn: 3 * 86_400), window("Extra usage", 80, resetIn: 9 * 86_400)], now: detailNow)
        assert(spentWeek?.labels == ["5h", "Fable / Mythos"] && spentWeek?.cap.label == "Weekly")
        assert(blockedQuotaWindows([window("5h", 90, resetIn: 3600), window("Weekly", 0.2, resetIn: 86_400), window("Fable / Mythos", 40, resetIn: 5 * 86_400)], now: detailNow)?.labels == ["5h"])
        assert(blockedQuotaWindows([window("5h", 0, resetIn: 2 * 3600), window("Weekly", 70, resetIn: 3 * 86_400)], now: detailNow) == nil)
        assert(blockedQuotaWindows([window("5h", 100, resetIn: 3600), window("Weekly", 0, resetIn: -60)], now: detailNow) == nil)
        assert(blockedQuotaWindows([window("5h", 100, resetIn: 3600), window("Weekly", nil, resetIn: 86_400)], now: detailNow) == nil)
        assert(blockedQuotaWindows([window("Weekly", 0, resetIn: 86_400), window("Fable / Mythos", 0, resetIn: 86_400)], now: detailNow)?.labels == ["Fable / Mythos"])
        let spentMonth = blockedQuotaWindows([window("5h", 90, resetIn: 3600), window("Weekly", 0, resetIn: 2 * 86_400),
                                              window("Monthly", 0, resetIn: 20 * 86_400)], now: detailNow)
        assert(spentMonth?.labels == ["5h"] && spentMonth?.cap.label == "Monthly")
        assert(blockedQuotaWindows([window("5h", 90, resetIn: 3600), window("Weekly", 40, resetIn: 3 * 86_400), window("Monthly", 0, resetIn: nil)], now: detailNow)?.labels == ["5h", "Weekly"])
        // Below the two columns: the tightest of the other windows, because order and alerts use it, then the spend cap
        assert(cardRowWindows([window("5h", 95, resetIn: 3600), window("Weekly", 91, resetIn: 86_400), window("Sonnet", 100, resetIn: 86_400),
                               window("Fable / Mythos", 7, resetIn: 86_400), window("Extra usage", 2, resetIn: 86_400)]).map(\.label) == ["Fable / Mythos", "Extra usage"])
        assert(cardRowWindows([window("5h", 95, resetIn: 3600), window("Weekly", 91, resetIn: 86_400), window("Extra usage", 0, resetIn: 86_400)]).map(\.label) == ["Extra usage"])
        assert(cardRowWindows([window("5h", 95, resetIn: 3600), window("Weekly", 91, resetIn: 86_400), window("Opus", nil, resetIn: 86_400), window("Sonnet", 100, resetIn: 86_400)]).map(\.label) == ["Sonnet"])
        // A 30-day limit next to a monthly spend limit: the spent one must stay prominent
        assert(blockedQuotaWindows([window("Monthly", 90, resetIn: 86_400), window("Monthly", 0, resetIn: 5 * 86_400)], now: detailNow) == nil)
        assert(normalizeServerURL("127.0.0.1:9317/") == "http://127.0.0.1:9317")
        // A port above 65535 cannot be reached, and probing it for Local Network access crashed the app at every launch
        assert(normalizeServerURL("10.0.0.5:83170") == nil && normalizeServerURL("10.0.0.5:0") == nil)
        assert(normalizeServerURL("10.0.0.5:65535") == "http://10.0.0.5:65535")
        let pkce = generatePKCEPair()
        assert(pkce.verifier.count == 128 && pkceChallenge(for: pkce.verifier) == pkce.challenge)
        assert(generateOAuthState().count == 43)
        let encodedQuery = buildPercentEncodedQuery([
            ("redirect_uri", "http://localhost:54545/callback"),
            ("scope", "org:create_api_key user:profile"),
        ])
        assert(encodedQuery == "redirect_uri=http%3A%2F%2Flocalhost%3A54545%2Fcallback&scope=org%3Acreate_api_key%20user%3Aprofile")
        assert(isNewerVersion("v0.3.2", than: "0.3.1"))
        assert(isAppUpdateAsset("PoolBar-0.3.2.dmg"))
        assert(!isAppUpdateAsset("SHA256SUMS"))
        assert(normalizeServerURL("https://user:secret@example.com/cpa/") == "https://example.com/cpa")
        let sums = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  dist/PoolBar-0.3.2.dmg\n"
        assert(sha256Checksum(forAsset: "PoolBar-0.3.2.dmg", inChecksums: sums) == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        assert(sha256Checksum(forAsset: "PoolBar-0.3.3.dmg", inChecksums: sums) == nil)
        let appleSig = CodeSignatureSummary(
            identifier: "io.smlee.poolbar", teamIdentifier: "TEAMID123",
            certificateFingerprints: ["leaf", CodeSignatureSummary.appleRootCASHA256],
            leafCommonName: "Developer ID Application: PoolBar (TEAMID123)",
            certificateChainValidated: true
        )
        let otherAppleSig = CodeSignatureSummary(
            identifier: "io.smlee.poolbar", teamIdentifier: "OTHERTEAM1",
            certificateFingerprints: ["otherleaf", CodeSignatureSummary.appleRootCASHA256],
            leafCommonName: "Developer ID Application: Other (OTHERTEAM1)",
            certificateChainValidated: true
        )
        let selfSig = CodeSignatureSummary(
            identifier: "io.smlee.poolbar", teamIdentifier: nil,
            certificateFingerprints: ["selfleaf"], leafCommonName: "PoolBar Local Signing",
            certificateChainValidated: false
        )
        assert(validateUpdateSignature(downloaded: appleSig, current: nil) == .trusted)
        assert(validateUpdateSignature(downloaded: selfSig, current: nil) != .trusted)
        assert(validateUpdateSignature(downloaded: selfSig, current: selfSig) == .trusted)
        assert(validateUpdateSignature(downloaded: otherAppleSig, current: appleSig) != .trusted)
        let adHocSig = CodeSignatureSummary(
            identifier: "io.smlee.poolbar", teamIdentifier: nil,
            certificateFingerprints: [], leafCommonName: nil,
            certificateChainValidated: false
        )
        func installMode(_ signature: CodeSignatureSummary?, path: String = "/Applications/PoolBar.app",
                         writable: Bool = true) -> UpdateInstallMode {
            UpdateInstallMode(current: signature, bundlePath: path, parentWritable: writable)
        }
        assert(installMode(selfSig, path: "/project/build/PoolBar.app") == .localBuild)
        assert(installMode(selfSig) == .localBuild)
        assert(installMode(adHocSig) == .inApp)
        assert(installMode(appleSig) == .inApp)
        assert(installMode(nil) == .releasePage)
        assert(installMode(adHocSig, writable: false) == .releasePage)
        assert(installMode(adHocSig, path: "/Volumes/PoolBar/PoolBar.app") == .releasePage)
        assert(installMode(adHocSig, path: "/tmp/AppTranslocation/PoolBar.app") == .releasePage)
        assert(installMode(selfSig, writable: false) == .releasePage)
        assert(installMode(selfSig, path: "/Volumes/PoolBar/PoolBar.app") == .releasePage)
        assert(validateUpdateSignature(downloaded: adHocSig, current: adHocSig) == .trusted)
        assert(validateUpdateSignature(downloaded: adHocSig, current: nil) == .unsigned)
        // A locally signed copy takes a release only when the same certificate signs it again.
        assert(validateUpdateSignature(downloaded: adHocSig, current: selfSig) == .needsLocalSignature)
        func selfSigned(_ name: String) -> CodeSignatureSummary {
            CodeSignatureSummary(identifier: "io.smlee.poolbar", teamIdentifier: nil, certificateFingerprints: ["otherselfleaf"],
                                 leafCommonName: name, certificateChainValidated: false)
        }
        assert(validateUpdateSignature(downloaded: selfSigned("PoolBar Local Signing"), current: selfSig) != .trusted)
        assert(validateUpdateSignature(downloaded: adHocSig, current: selfSigned("Someone Else")) == .unsigned)
        assert(validateUpdateSignature(downloaded: adHocSig, current: appleSig) == .unsigned)
        assert(validateUpdateSignature(downloaded: appleSig, current: adHocSig) == .trusted)
        assert(validateUpdateSignature(downloaded: selfSig, current: adHocSig) != .trusted)
        let embeddedRootSpoofSig = CodeSignatureSummary(
            identifier: "io.smlee.poolbar", teamIdentifier: "EVILTEAM1",
            certificateFingerprints: ["evil-leaf", CodeSignatureSummary.appleRootCASHA256],
            leafCommonName: "Developer ID Application: Evil (EVILTEAM1)",
            certificateChainValidated: false
        )
        assert(validateUpdateSignature(downloaded: embeddedRootSpoofSig, current: nil) != .trusted)

        // OpenCode Go, OpenRouter, DeepSeek provider normalization & quota parsing
        assert(ProviderKind(rawProvider: "opencode-go") == .opencode)
        assert(ProviderKind(rawProvider: "openai-codex") == .codex)
        assert(ProviderKind(rawProvider: "openrouter") == .openrouter)
        assert(ProviderKind(rawProvider: "deepseek") == .deepseek)

        let openCodeGo = AccountQuota(provider: "opencode", json: [
            "usage": [
                "rolling": ["status": "ok", "percent": 2, "resetsAt": "2026-12-06T12:00:00Z"],
                "weekly": ["status": "ok", "percent": 11, "resetsAt": "2026-12-10T00:00:00Z"],
                "monthly": ["status": "ok", "percent": 5, "resetsAt": "2027-01-01T00:00:00Z"],
            ],
        ], now: now)
        assert(openCodeGo.windows.count == 3)
        assert(openCodeGo.windows[0].label == "5h" && openCodeGo.windows[0].remaining == 98)
        assert(openCodeGo.windows[1].label == "Weekly" && openCodeGo.windows[1].remaining == 89)
        assert(openCodeGo.windows[2].label == "Monthly" && openCodeGo.windows[2].remaining == 95)
        assert(openCodeGo.plan == "Go")

        let openRouter = AccountQuota(provider: "openrouter", json: [
            "data": [
                "is_free_tier": true,
                "usage": 0.19,
                "free_model_daily_requests": ["used": 10, "limit": 50, "remaining": 40],
            ],
        ], now: now)
        assert(openRouter.windows.first?.label == "Daily Free" && openRouter.windows.first?.remaining == 80)
        assert(openRouter.plan == "Free" && openRouter.balance == "40/50 free req")

        let deepSeek = AccountQuota(provider: "deepseek", json: [
            "is_available": true,
            "balance_infos": [["currency": "USD", "total_balance": "12.50"]],
        ], now: now)
        assert(deepSeek.windows.first?.remaining == 100 && deepSeek.balance == "$12.50 USD")
        // One balance per currency: an empty one that comes first does not hide the money in the other.
        let twoCurrencies = AccountQuota(provider: "deepseek", json: [
            "is_available": true,
            "balance_infos": [["currency": "USD", "total_balance": "0.00"], ["currency": "CNY", "total_balance": "110.00"]],
        ], now: now)
        assert(twoCurrencies.windows.first?.remaining == 100 && twoCurrencies.balance == "¥110.00 CNY")
        let noMoney = AccountQuota(provider: "deepseek", json: [
            "is_available": false,
            "balance_infos": [["currency": "USD", "total_balance": "0.00"], ["currency": "CNY", "total_balance": "0.00"]],
        ], now: now)
        assert(noMoney.windows.first?.remaining == 0 && noMoney.balance == "$0.00 USD")

        let resumedCopy = LocalUsageScanner.parseClaudeJSONL(claudeJSONL, since: now.addingTimeInterval(-86_400))
        assert(LocalUsageScanner.deduplicated(claudeRecs + resumedCopy).count == 2)

        let codexRepeat = """
        {"timestamp":"2026-12-05T22:10:00Z","type":"turn_context","payload":{"model":"gpt-5.1-codex"}}
        {"timestamp":"2026-12-05T22:11:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":1500},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":500,"reasoning_output_tokens":300}}}}
        {"timestamp":"2026-12-05T22:11:05Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":1500},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":500,"reasoning_output_tokens":300}}}}
        {"timestamp":"2026-12-05T22:12:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":2100}}}}
        """
        let repeatRecs = LocalUsageScanner.parseCodexJSONL(codexRepeat, since: now.addingTimeInterval(-86_400))
        assert(repeatRecs.count == 2)
        assert(repeatRecs[0].model == "gpt-5.1-codex" && repeatRecs[0].inputTokens == 800 && repeatRecs[0].cacheReadTokens == 200 && repeatRecs[0].outputTokens == 500)
        assert(repeatRecs[1].inputTokens == 600 && repeatRecs[1].outputTokens == 0)

        let fm = FileManager.default
        let tmpHome = fm.temporaryDirectory.appendingPathComponent("poolbar-tests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmpHome) }
        let claudeDir = tmpHome.appendingPathComponent(".claude/projects/-tmp-demo")
        let claudeProfileDir = tmpHome.appendingPathComponent(".claude-work/projects/-tmp-demo")
        let codexDir = tmpHome.appendingPathComponent(".codex/sessions/2026/12/05")
        for dir in [claudeDir, claudeProfileDir, codexDir, tmpHome.appendingPathComponent(".config/claude-alt/projects")] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        fm.createFile(atPath: tmpHome.appendingPathComponent(".claude.json").path, contents: Data("{}".utf8))
        let roots = LocalUsageRoots.discover(home: tmpHome, environment: [:])
        assert(roots.claudeProjects.map { $0.deletingLastPathComponent().lastPathComponent } == [".claude", ".claude-work", "claude-alt"])
        assert(roots.codexSessions.map { $0.deletingLastPathComponent().lastPathComponent } == [".codex"])

        func appendText(_ text: String, to url: URL) {
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        }
        let msgA1 = #"{"timestamp":"2026-12-05T22:00:00Z","message":{"id":"msg_a","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
        let msgA2 = #"{"timestamp":"2026-12-05T22:00:01Z","message":{"id":"msg_a","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":50,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
        let msgB = #"{"timestamp":"2026-12-05T23:00:00Z","message":{"id":"msg_b","role":"assistant","model":"claude-opus-4-6","usage":{"input_tokens":100,"output_tokens":20,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
        let msgC = #"{"timestamp":"2026-12-05T23:30:00Z","message":{"id":"msg_c","role":"assistant","model":"claude-haiku-4-5","usage":{"input_tokens":7,"output_tokens":3,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
        let claudeFile = claudeDir.appendingPathComponent("s1.jsonl")
        appendText(msgA1 + "\n" + msgA2 + "\n", to: claudeFile)
        appendText(msgA2 + "\n", to: claudeProfileDir.appendingPathComponent("s2.jsonl"))
        let index = LocalUsageIndex()
        let scan1 = await index.overview(period: .week, now: now, roots: roots)
        assert(scan1?.totalRequests == 1 && scan1?.totalTokens == 60)
        appendText(msgB + "\n" + String(msgC.prefix(40)), to: claudeFile)
        let scan2 = await index.overview(period: .week, now: now, roots: roots)
        assert(scan2?.totalRequests == 2 && scan2?.totalTokens == 180)
        appendText(String(msgC.dropFirst(40)) + "\n", to: claudeFile)
        let scan3 = await index.overview(period: .week, now: now, roots: roots)
        assert(scan3?.totalRequests == 3 && scan3?.totalTokens == 190)
        let rollout = codexDir.appendingPathComponent("rollout-1.jsonl")
        appendText(codexRepeat + "\n", to: rollout)
        let scan4 = await index.overview(period: .week, now: now, roots: roots)
        assert(scan4?.totalRequests == 5)
        try? (msgB + "\n").write(to: claudeFile, atomically: false, encoding: .utf8)
        let scan5 = await index.overview(period: .week, now: now, roots: roots)
        assert(scan5?.totalRequests == 4)
        try? fm.removeItem(at: rollout)
        let scan6 = await index.overview(period: .week, now: now, roots: roots)
        assert(scan6?.totalRequests == 2 && scan6?.totalTokens == 180)
        // A 1-hour cache write costs twice the input price
        let hourWrite = #"{"timestamp":"2026-12-05T22:00:00Z","message":{"id":"m","model":"claude-opus-5-6","usage":{"cache_creation_input_tokens":3000000,"cache_creation":{"ephemeral_5m_input_tokens":1000000,"ephemeral_1h_input_tokens":2000000}}}}"#
        assert(LocalUsageScanner.claudeRecord(fromLine: Data(hourWrite.utf8), decoder: JSONDecoder())?.estimatedCostUSD == 5 + 2 * 8)
        appendText(hourWrite + "\n", to: claudeFile)
        let scan7 = await index.overview(period: .week, now: now, roots: roots)
        assert(abs((scan7?.estimatedCost ?? 0) - (scan6?.estimatedCost ?? 0) - 21) < 0.0001)
        // A fork or a sub-agent copies the turns of its parent under new times. Only its own turns are new
        let forkRoot = tmpHome.appendingPathComponent("fork")
        try? fm.createDirectory(at: forkRoot, withIntermediateDirectories: true)
        appendText([
            #"{"timestamp":"2026-12-05T22:20:00Z","type":"session_meta","payload":{"id":"01a2a4c0-9142-7612-9759-1e6a5000c853","forked_from_id":"01a2a4c0-6657-7b60-a2b7-7787de64e87f"}}"#,
            #"{"timestamp":"2026-12-05T22:20:00Z","type":"session_meta","payload":{"id":"01a2a4c0-6657-7b60-a2b7-7787de64e87f"}}"#,
            #"{"timestamp":"2026-12-05T22:20:00Z","type":"turn_context","payload":{"turn_id":"01a2a4c0-66ab-73b0-b937-21308d517629","model":"gpt-5.2-codex"}}"#,
            tokenCount(101_000), tokenCount(202_000),
            #"{"timestamp":"2026-12-05T22:20:00Z","type":"turn_context","payload":{"turn_id":"01a2a4c0-9706-7c20-88ce-d54628314738","model":"gpt-5.2-codex"}}"#,
            tokenCount(303_000), "",
        ].joined(separator: "\n"), to: forkRoot.appendingPathComponent("rollout-2.jsonl"))
        let forked = await LocalUsageIndex().overview(period: .week, now: now, roots: LocalUsageRoots(claudeProjects: [], codexSessions: [forkRoot], ompHome: nil))
        assert(forked?.totalRequests == 1 && forked?.totalTokens == 101_000)
        // The log folder can be a symlink, and Codex moves archived threads to a folder of their own
        let movedHome = tmpHome.appendingPathComponent("moved")
        let archive = movedHome.appendingPathComponent(".codex/archived_sessions")
        for dir in [archive, movedHome.appendingPathComponent(".claude")] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        appendText(codexRepeat + "\n", to: archive.appendingPathComponent("rollout-1.jsonl"))
        let archivedOnly = await index.overview(period: .week, now: now, roots: .discover(home: movedHome, environment: [:]))
        assert(archivedOnly?.totalRequests == 2)
        try? fm.createSymbolicLink(at: movedHome.appendingPathComponent(".claude/projects"), withDestinationURL: tmpHome.appendingPathComponent(".claude/projects"))
        let linked = await index.overview(period: .week, now: now, roots: .discover(home: movedHome, environment: [:]))
        assert(linked?.totalRequests == 4)

        // Keep the inode while replacing the log between scans. Both equal-size and
        // longer rewrites must discard the old cursor, records and Codex totals.
        do {
            let isolated = LocalUsageRoots(claudeProjects: [], codexSessions: [codexDir], ompHome: nil)
            let rewritten = LocalUsageIndex()
            fm.createFile(atPath: rollout.path, contents: nil)
            func replaceRollout(_ totals: [Int], tick: Double) throws {
                let handle = try FileHandle(forWritingTo: rollout)
                defer { try? handle.close() }
                try handle.truncate(atOffset: 0)
                for total in totals {
                    let line = #"{"timestamp":"2026-12-05T23:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)}}}}"#
                    try handle.write(contentsOf: Data((line + "\n").utf8))
                }
                try fm.setAttributes([.modificationDate: now.addingTimeInterval(tick)], ofItemAtPath: rollout.path)
            }
            try replaceRollout([700], tick: 1)
            let first = await rewritten.overview(period: .day, now: now, roots: isolated)
            assert(first?.totalTokens == 700)
            try replaceRollout([500], tick: 2)
            let sameSize = await rewritten.overview(period: .day, now: now, roots: isolated)
            assert(sameSize?.totalTokens == 500)
            try replaceRollout([100, 150], tick: 3)
            let longer = await rewritten.overview(period: .day, now: now, roots: isolated)
            assert(longer?.totalTokens == 150 && longer?.totalRequests == 2)
            // The logs only hold answered requests, so they cannot give an error rate
            assert(longer?.reportsOutcomes == false)
            let early = await rewritten.overview(period: .day, now: now.addingTimeInterval(-7200), roots: isolated)
            assert(early == nil)
            let current = await rewritten.overview(period: .day, now: now, roots: isolated)
            assert(current == longer)
            let edges = UsageOverview(totalRequests: 2, successCount: 2, failureCount: 0, canceledCount: 0,
                                      totalTokens: 18, estimatedCost: nil, pricedRequests: nil,
                                      timeline: [(now.addingTimeInterval(-86400), 7), (now, 11), (now.addingTimeInterval(1), 99)])
            let bins = edges.tokenSeries(period: .day, now: now)
            assert(bins.first == 7 && bins.last == 11 && bins.reduce(0, +) == 18)
        } catch { assertionFailure("Log rewrite: \(error)") }

        let linesFile = tmpHome.appendingPathComponent("lines.jsonl")
        try? "short\nmiddle\npartial".write(to: linesFile, atomically: false, encoding: .utf8)
        var seenLines: [String] = []
        let linesEnd = LocalUsageIndex.readLines(path: linesFile.path, from: 0) { seenLines.append(String(decoding: $0, as: UTF8.self)) }
        assert(seenLines == ["short", "middle"] && linesEnd == 13)
        var resumedLines: [String] = []
        _ = LocalUsageIndex.readLines(path: linesFile.path, from: 6) { resumedLines.append(String(decoding: $0, as: UTF8.self)) }
        assert(resumedLines == ["middle"])
        let hugeFile = tmpHome.appendingPathComponent("huge.jsonl")
        try? (String(repeating: "x", count: 9 << 20) + "\nnext\n").write(to: hugeFile, atomically: false, encoding: .utf8)
        var keptLengths: [Int] = []
        _ = LocalUsageIndex.readLines(path: hugeFile.path, from: 0) { keptLengths.append($0.count) }
        assert(keptLengths == [9 << 20, 4])
        var droppedLengths: [Int] = []
        let hugeEnd = LocalUsageIndex.readLines(path: hugeFile.path, from: 0, keepLongLine: { _ in false }) { droppedLengths.append($0.count) }
        assert(droppedLengths == [4] && hugeEnd == UInt64((9 << 20) + 6))
        var cappedLengths: [Int] = []
        _ = LocalUsageIndex.readLines(path: hugeFile.path, from: 0, maxLineBytes: 1 << 20) { cappedLengths.append($0.count) }
        assert(cappedLengths == [4])

        let personal = DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-personal")
        let team = DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-team")
        assert(!directAccountMatches(existing: personal, incoming: team))
        assert(directAccountMatches(existing: personal, incoming: DirectAccountRecord(provider: .codex, email: "renamed@example.com", accountID: "acct-personal")))
        // Members of one ChatGPT workspace share its account ID
        let member = DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-team", cachedPlan: "Team")
        assert(!directAccountMatches(existing: member, incoming: DirectAccountRecord(provider: .codex, email: "ops@example.com", accountID: "acct-team", cachedPlan: "Team")))
        assert(directAccountMatches(existing: member, incoming: DirectAccountRecord(provider: .codex, email: "Dev@example.com", accountID: "acct-team", cachedPlan: "Team")))
        assert(directAccountMatches(existing: member, incoming: DirectAccountRecord(provider: .codex, email: "codex-local", accountID: "acct-team")))
        assert(directAccountMatches(existing: DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-plus", cachedPlan: "Plus"),
                                    incoming: DirectAccountRecord(provider: .codex, email: "renamed@example.com", accountID: "acct-plus", cachedPlan: "Plus")))
        let ompOld = DirectAccountRecord(provider: .claude, email: "claude · 1a2b", accountID: "key:1a2b3c4d", importSource: "omp:7")
        let ompRotated = DirectAccountRecord(provider: .claude, email: "claude · 9f8e", accountID: "key:9f8e7d6c", importSource: "omp:7")
        assert(directAccountMatches(existing: ompOld, incoming: ompRotated))
        assert(!directAccountMatches(existing: ompOld, incoming: DirectAccountRecord(provider: .claude, email: "claude · 5555", accountID: "key:55555555", importSource: "omp:8")))
        let legacyOMP = DirectAccountRecord(provider: .claude, email: "claude · 1a2b", accountID: "key:1a2b3c4d", note: "Imported from OMP", importSource: legacyImportSource(note: "Imported from OMP"))
        assert(legacyOMP.importSource == "omp" && directAccountMatches(existing: legacyOMP, incoming: ompRotated))
        assert(legacyImportSource(note: "Imported from Codex CLI") == "codex-cli" && legacyImportSource(note: "Work account") == nil)
        let orgA = DirectAccountRecord(provider: .claude, email: "dev@example.com", organizationID: "org-a")
        let orgB = DirectAccountRecord(provider: .claude, email: "dev@example.com", organizationID: "org-b")
        assert(!directAccountMatches(existing: orgA, incoming: orgB))
        assert(directAccountMatches(existing: orgA, incoming: DirectAccountRecord(provider: .claude, email: "dev@example.com", importSource: "claude-cli")))

        let staleTokens = DirectOAuthTokens(accessToken: "a1", refreshToken: "r1", expiresAt: now.addingTimeInterval(60))
        let freshTokens = DirectOAuthTokens(accessToken: "a2", refreshToken: "r2", expiresAt: now.addingTimeInterval(3_600))
        assert(DirectProviderService.sharedTokenDecision(current: staleTokens, isShared: true, latest: freshTokens, forceRefresh: false, now: now) == .adopt(freshTokens))
        assert(DirectProviderService.sharedTokenDecision(current: staleTokens, isShared: true, latest: staleTokens, forceRefresh: false, now: now) == .useCurrent)
        assert(DirectProviderService.sharedTokenDecision(current: staleTokens, isShared: true, latest: staleTokens, forceRefresh: true, now: now) == .expired)
        assert(DirectProviderService.sharedTokenDecision(current: staleTokens, isShared: true, latest: nil, forceRefresh: false, now: now.addingTimeInterval(120)) == .expired)
        assert(DirectProviderService.sharedTokenDecision(current: staleTokens, isShared: false, latest: nil, forceRefresh: true, now: now) == .refreshSelf)

        // An imported account follows the same account's copy in another local tool when the import hides its own tool's copy
        let hermesBound = DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-team", organizationID: "org-1", note: "Imported from Codex CLI", importSource: "hermes:default:openai-codex")
        let cliCopy = (record: DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-team", importSource: "codex-cli"), tokens: freshTokens)
        let followed = DirectProviderService.sharedLocalCredential(for: hermesBound, current: staleTokens, local: [cliCopy])
        assert(followed.isShared && followed.latest == freshTokens && followed.source == "codex-cli")
        let hermesCopy = (record: DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-team", importSource: "hermes:default:openai-codex"), tokens: staleTokens)
        assert(DirectProviderService.sharedLocalCredential(for: hermesBound, current: staleTokens, local: [hermesCopy, cliCopy]).source == "hermes:default:openai-codex")
        let otherAccount = (record: DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-personal", importSource: "codex-cli"), tokens: freshTokens)
        assert(!DirectProviderService.sharedLocalCredential(for: hermesBound, current: staleTokens, local: [otherAccount]).isShared)
        let ownSignIn = DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-team")
        assert(!DirectProviderService.sharedLocalCredential(for: ownSignIn, current: staleTokens, local: [cliCopy]).isShared)

        let jwtBody = base64URLEncode(Data(#"{"exp":1796600000}"#.utf8))
        assert(jwtExpiry("header.\(jwtBody).sig") == Date(timeIntervalSince1970: 1_796_600_000))
        assert(joinServerURL(URL(string: "https://lb.example.com/cpa")!, "/api/rpc/get_core_status")?.absoluteString == "https://lb.example.com/cpa/api/rpc/get_core_status")
        assert(joinServerURL(URL(string: "http://127.0.0.1:2455")!, "/api/dashboard/overview?timeframe=1d")?.absoluteString == "http://127.0.0.1:2455/api/dashboard/overview?timeframe=1d")
        assert(buildPercentEncodedQuery([("refresh_token", "ab+c/d=e&f g")]) == "refresh_token=ab%2Bc%2Fd%3De%26f%20g")

        // One alert for each limit and reset time. A new 5h limit next to it, or a reset time that moves by a second around half past, does not repeat it
        var shownAlerts: [String: Double] = [:]
        let halfPast = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3_600).rounded(.down) * 3_600 + 72 * 3_600 + 1_800)
        func weeklyAlert(_ left: Double, reset: Date? = nil, fiveHours: Double = 80, at time: Date? = nil) -> String? {
            lowQuotaAlertToDeliver(accountID: "acct", windows: [
                QuotaWindow(label: "5h", remaining: fiveHours, reset: (time ?? now).addingTimeInterval(3_600), duration: 18_000),
                QuotaWindow(label: "Weekly", remaining: left, reset: reset ?? halfPast, duration: 604_800),
            ], shown: &shownAlerts, now: time ?? now)?.key
        }
        assert(weeklyAlert(31) == nil && weeklyAlert(20) == "low30|acct|Weekly" && weeklyAlert(20, fiveHours: 95) == nil)
        assert(weeklyAlert(19, reset: halfPast.addingTimeInterval(-1)) == nil && weeklyAlert(19, reset: halfPast.addingTimeInterval(1)) == nil)
        assert(weeklyAlert(9) == "low10|acct|Weekly" && weeklyAlert(8) == nil && weeklyAlert(15) == nil)
        assert(weeklyAlert(60) == nil && shownAlerts.isEmpty && weeklyAlert(5) == "low10|acct|Weekly" && weeklyAlert(20) == nil)
        assert(weeklyAlert(20, reset: halfPast.addingTimeInterval(604_800), at: halfPast.addingTimeInterval(60)) == "low30|acct|Weekly")
        // A balance has no reset time. It can alert again on the next day
        func balanceAlert(_ time: Date) -> String? {
            lowQuotaAlertToDeliver(accountID: "acct", windows: [QuotaWindow(label: "Balance", remaining: 12, reset: nil, duration: nil)], shown: &shownAlerts, now: time)?.key
        }
        let midnight = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400)
        assert(balanceAlert(midnight) == "low30|acct|Balance" && balanceAlert(midnight.addingTimeInterval(86_399)) == nil && balanceAlert(midnight.addingTimeInterval(86_400)) != nil)

        for raw in ["2026-12-11T14:59:59Z", "2026-12-11T14:59:59.943648+00:00", "2026-12-11T23:59:59.5-05:00", "2024-02-29T00:00:00Z", "1999-12-31T23:59:59.123Z"] {
            let expected = ISO8601DateFormatter.fractional.date(from: raw) ?? ISO8601DateFormatter.standard.date(from: raw)
            let fast = parseInternetDateTime(raw)
            assert(expected != nil && fast != nil && abs(fast!.timeIntervalSince(expected!)) < 0.001)
        }
        assert(parseInternetDateTime("2026-12-11T14:59:59+0900") == parseInternetDateTime("2026-12-11T14:59:59+09:00"))
        assert(parseInternetDateTime("2023-02-29T00:00:00Z") == nil && parseInternetDateTime("2026-12-11 14:59:59Z") == nil)

        // Menu bar label ignores auto-import notes & OpenCode Go billing-reset deduplication
        let ocA = PoolAccount(
            id: "direct:oc-a", sourceID: "direct", sourceKind: .direct, sourceName: "Direct",
            rawAccountID: "oc-a", authIndex: nil, accountID: "key:aaaa1111", providerKind: .opencode,
            displayName: "opencode-go · aaaa", detailSubtitle: "Imported from OMP", note: "Imported from OMP",
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .available, plan: "Go", priority: nil, routingPolicy: nil,
            securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        let ocB = PoolAccount(
            id: "direct:oc-b", sourceID: "direct", sourceKind: .direct, sourceName: "Direct",
            rawAccountID: "oc-b", authIndex: nil, accountID: "key:bbbb2222", providerKind: .opencode,
            displayName: "opencode-go · bbbb", detailSubtitle: "Imported from OpenCode", note: "Imported from OpenCode",
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .available, plan: "Go", priority: nil, routingPolicy: nil,
            securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        let ocC = PoolAccount(
            id: "direct:oc-c", sourceID: "direct", sourceKind: .direct, sourceName: "Direct",
            rawAccountID: "oc-c", authIndex: nil, accountID: "key:cccc3333", providerKind: .opencode,
            displayName: "opencode-go · cccc", detailSubtitle: "Imported from OMP", note: "My Alias",
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .available, plan: "Go", priority: nil, routingPolicy: nil,
            securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        assert(menuBarDisplayLabel(for: ocA) == "go·aaaa")
        assert(menuBarDisplayLabel(for: ocC) == "My Alias")
        let sameMonthly = AccountQuota(windows: [QuotaWindow(label: "Monthly", remaining: 96, reset: Date(timeIntervalSince1970: 1_800_000_000), duration: 2_592_000)], plan: "Go", balance: nil)
        let diffMonthly = AccountQuota(windows: [QuotaWindow(label: "Monthly", remaining: 95, reset: Date(timeIntervalSince1970: 1_800_100_000), duration: 2_592_000)], plan: "Go", balance: nil)
        let ocDeduped = deduplicatePoolAccounts([ocA, ocB, ocC], quotas: [ocA.id: sameMonthly, ocB.id: sameMonthly, ocC.id: diffMonthly], enabled: true)
        assert(ocDeduped.count == 2 && ocDeduped.map(\.id) == [ocA.id, ocC.id])

        assert(isLocalNetworkHost("192.168.1.50") && isLocalNetworkHost("10.0.0.5") && isLocalNetworkHost("172.20.1.1"))
        assert(isLocalNetworkHost("nas.local") && isLocalNetworkHost("fe80::1") && isLocalNetworkHost("169.254.10.2"))
        assert(!isLocalNetworkHost("127.0.0.1") && !isLocalNetworkHost("172.32.0.1") && !isLocalNetworkHost("api.github.com") && !isLocalNetworkHost("8.8.8.8"))
        let offlineError = URLError(.notConnectedToInternet)
        assert(isLocalNetworkAccessDenied(offlineError, host: "192.168.1.50") && !isLocalNetworkAccessDenied(offlineError, host: "api.github.com"))
        assert(!isLocalNetworkAccessDenied(URLError(.timedOut), host: "192.168.1.50"))
        assert(isLocalNetworkBlockedError(SourceError.localNetworkBlocked("192.168.1.50")) && !isLocalNetworkBlockedError(SourceError.invalidURL))

        assert(inferDirectAuthMethod(for: DirectAccountRecord(provider: .claude, email: "a@example.com")) == "OAuth")
        assert(inferDirectAuthMethod(for: DirectAccountRecord(provider: .opencode, email: "opencode-go · abcd")) == "API Key")
        assert(inferDirectAuthMethod(for: DirectAccountRecord(provider: .devin, email: "a@example.com", note: "Synced from OMP")) == "OAuth")
        assert(inferDirectAuthMethod(for: DirectAccountRecord(provider: .devin, email: "a@example.com", note: "My Custom Note", importSource: "omp:devin:secret:1234")) == "OAuth")
        assert(inferDirectAuthMethod(for: DirectAccountRecord(provider: .devin, email: "a@example.com", note: "Windsurf API key")) == "API Key")

        // v0.5.8 regression tests:
        // 1. ProviderStatusMonitor URL scheme validation, operational indicator, and blank description fallback
        let fallbackStatusURL = URL(string: "https://status.claude.com")!
        let badURLStatus = Data("{\"status\":{\"indicator\":\"major\",\"description\":\"   \"},\"page\":{\"url\":\"javascript:alert(1)\"}}".utf8)
        let parsedBad = ProviderStatusMonitor.parseStatusPage(provider: .claude, data: badURLStatus, fallbackPageURL: fallbackStatusURL)
        assert(parsedBad?.pageURL == fallbackStatusURL)
        assert(parsedBad?.description == "Service disruption")
        let operationalStatus = Data("{\"status\":{\"indicator\":\"operational\",\"description\":\"All Systems Operational\"}}".utf8)
        assert(ProviderStatusMonitor.parseStatusPage(provider: .claude, data: operationalStatus, fallbackPageURL: fallbackStatusURL) == nil)

        // 2. QuotaWindow.pace() reports early depletion even before 5% elapsed
        let earlyDepleted = QuotaWindow(label: "Weekly", remaining: 0, reset: now.addingTimeInterval(604_800 - 120), duration: 604_800)
        assert(earlyDepleted.pace(now: now)?.text == "Empty until reset")

        // 3. LocalTokenRecord pricing: mini models before flagship + Opus 4.7
        assert(LocalTokenRecord.pricePerMillion(model: "gpt-5-mini").0 == 1.1)
        assert(LocalTokenRecord.pricePerMillion(model: "codex-mini-latest").0 == 1.1)
        assert(LocalTokenRecord.pricePerMillion(model: "o3-mini").0 == 1.1)
        assert(LocalTokenRecord.pricePerMillion(model: "claude-opus-4-7").0 == 5.0)
        // Input, output, cache read and cache write from the official price lists of 2026-12-22
        let prices: [(String, (Double, Double, Double, Double))] = [
            ("claude-fable-5-2", (8, 40, 0.2, 10)), ("claude-mythos-5-1", (10, 50, 0.25, 12.5)), ("claude-fable-5", (10, 50, 1, 12.5)),
            ("claude-opus-5-6", (4, 20, 0.2, 5)), ("claude-opus-5.5", (4, 20, 0.2, 5)), ("claude-opus-5", (5, 25, 0.5, 6.25)),
            ("claude-opus-4-8", (5, 25, 0.5, 6.25)), ("claude-opus-4-5-20251101", (5, 25, 0.5, 6.25)),
            ("claude-opus-4-1-20250805", (15, 75, 1.5, 18.75)), ("claude-opus-4-20250514", (15, 75, 1.5, 18.75)),
            ("claude-sonnet-5-6", (2, 10, 0.1, 2.5)), ("claude-sonnet-5", (2, 10, 0.2, 2.5)), ("claude-sonnet-4-6", (3, 15, 0.3, 3.75)),
            ("claude-haiku-5-5", (0.1, 0.5, 0.01, 0.125)), ("claude-haiku-4-5-20251001", (1, 5, 0.1, 1.25)),
            ("gpt-6.3-astra", (8, 40, 0.4, 10)), ("gpt-6-astra", (10, 50, 1, 12.5)),
            ("gpt-6.2-sol", (2, 10, 0.1, 2.5)), ("gpt-6-sol", (2, 10, 0.2, 2.5)), ("gpt-5.6-sol", (5, 30, 0.5, 6.25)),
            ("gpt-6.1-terra", (1, 5, 0.05, 1.25)), ("gpt-5.6-terra", (2, 12, 0.2, 2.5)),
            ("gpt-6-luna", (0.1, 0.5, 0.01, 0.125)), ("gpt-5.6-luna", (0.2, 1.2, 0.02, 0.25)),
            ("gpt-5.5", (5, 30, 0.5, 5)), ("gpt-5.4", (2.5, 15, 0.25, 2.5)), ("gpt-5.4-mini", (0.75, 4.5, 0.075, 0.75)),
            ("gpt-5.3-codex", (1.75, 14, 0.175, 1.75)), ("gpt-5.1", (1.25, 10, 0.125, 1.25)), ("gpt-5-codex", (1.25, 10, 0.125, 1.25)),
            // A version after the list gets the newest known price of its family
            ("claude-opus-6", (4, 20, 0.2, 5)), ("gpt-7-sol", (2, 10, 0.1, 2.5)),
            // A date, a region or "[1m]" is not part of the version
            ("gpt-5-2025-08-07", (1.25, 10, 0.125, 1.25)), ("gpt-5-mini-2025-08-07", (1.1, 4.4, 0.275, 1.1)),
            ("gpt-6-astra-2026-08-11", (10, 50, 1, 12.5)), ("claude-fable-5[1m]", (10, 50, 1, 12.5)),
            ("claude-3-5-sonnet-20241022", (3, 15, 0.3, 3.75)), ("claude-4.5-opus", (5, 25, 0.5, 6.25)),
            ("arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.claude-opus-4-5-20251101-v1:0", (5, 25, 0.5, 6.25)),
        ]
        for (model, price) in prices { assert(LocalTokenRecord.pricePerMillion(model: model) == price, model) }
        // Codex counts cache writes as input tokens
        var codexWrite = LocalUsageScanner.CodexParseState()
        codexWrite.activeModel = "gpt-6.2-sol"
        let written = codexWrite.consume(["timestamp": "2026-12-05T22:10:00Z", "type": "event_msg", "payload": ["type": "token_count", "info": [
            "last_token_usage": ["input_tokens": 1_000_000, "cached_input_tokens": 400_000, "cache_write_input_tokens": 600_000, "output_tokens": 0],
        ]]])
        assert(written?.totalTokens == 1_000_000 && written?.cacheWriteTokens == 600_000)

        // 4. LocalUsageScanner empty message.id falls back to requestId + a repeated Codex total is ignored, a lower one starts again
        let claudeEmptyMsgID: [String: Any] = [
            "timestamp": "2026-12-07T00:00:00Z",
            "requestId": "req-fallback-1",
            "message": ["id": "", "model": "claude-sonnet-4-5", "usage": ["input_tokens": 100, "output_tokens": 50]],
        ]
        assert(LocalUsageScanner.claudeRecord(from: claudeEmptyMsgID)?.dedupKey == "claude:req-fallback-1")
        var codexState = LocalUsageScanner.CodexParseState()
        let ev1: [String: Any] = ["type": "event_msg", "timestamp": 1_800_000_000, "payload": ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 500], "last_token_usage": ["input_tokens": 300, "output_tokens": 200]]]]
        let ev2: [String: Any] = ["type": "event_msg", "timestamp": 1_800_000_010, "payload": ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 400], "last_token_usage": ["input_tokens": 100, "output_tokens": 100]]]]
        let rec1 = codexState.consume(ev1)
        assert(rec1 != nil && rec1?.dedupKey?.contains("|500") == true && rec1?.dedupKey != "codex:|500")
        assert(codexState.consume(ev1) == nil)
        assert(codexState.consume(ev2)?.totalTokens == 200 && codexState.consume(ev2) == nil)

        // 5. Deduplication: disabled server account must not hide active Direct account; aliased codex-lb matches by email in detailSubtitle
        let directActive = PoolAccount(
            id: "direct:codex-1", sourceID: "direct", sourceKind: .direct, sourceName: "Direct",
            rawAccountID: "codex-1", authIndex: nil, accountID: nil, providerKind: .codex,
            displayName: "dev@example.com", detailSubtitle: "Direct OAuth", note: nil,
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .available, plan: "Plus", priority: nil, routingPolicy: nil,
            securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        let serverPaused = PoolAccount(
            id: "codexlb:s1:a1", sourceID: "s1", sourceKind: .codexLB, sourceName: "codex-lb",
            rawAccountID: "a1", authIndex: nil, accountID: "a1", providerKind: .codex,
            displayName: "dev@example.com", detailSubtitle: "a1", note: nil,
            disabled: true, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .paused, plan: "Plus", priority: nil, routingPolicy: nil,
            securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        assert(deduplicatePoolAccounts([directActive, serverPaused], enabled: true).count == 2)
        let serverAliased = PoolAccount(
            id: "codexlb:s1:a2", sourceID: "s1", sourceKind: .codexLB, sourceName: "codex-lb",
            rawAccountID: "a2", authIndex: nil, accountID: "a2", providerKind: .codex,
            displayName: "My Work Alias", detailSubtitle: "dev@example.com", note: "My Work Alias",
            disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
            state: .available, plan: "Plus", priority: nil, routingPolicy: nil,
            securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
            runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        assert(deduplicatePoolAccounts([directActive, serverAliased], enabled: true).count == 1)
        let offline = SourceHealth(sourceID: "s1", name: "Server", kind: .codexLB, ok: false, summary: "", error: "Offline")
        let connected = [directActive, serverAliased]
        assert(deduplicatePoolAccounts(connected, sourceHealth: ["s1": offline], enabled: true) == connected)
        assert(!serverAliased.isActive(sourceHealth: ["s1": offline]))
        assert(formatStatusSummaryReport(accounts: connected, quotas: [:], sourceHealth: ["s1": offline]).contains("1/2 active"))
        for state in [PoolAccountState.unavailable, .reauthRequired, .cooling, .quotaExceeded, .unknown] {
            let inactive = serverAliased.updating(state: state)
            assert(deduplicatePoolAccounts([directActive, inactive], enabled: true).count == 2)
        }

        // 6. sharedTokenDecision must not adopt an already-expired token
        let curTok = DirectOAuthTokens(accessToken: "old", expiresAt: now.addingTimeInterval(-60))
        let expLatest = DirectOAuthTokens(accessToken: "newer-but-expired", expiresAt: now.addingTimeInterval(-10))
        assert(DirectProviderService.sharedTokenDecision(current: curTok, isShared: true, latest: expLatest, forceRefresh: false, now: now) == .expired)

        // 7. No alert for a limit that has already reset
        var noAlerts: [String: Double] = [:]
        let expiredZero = QuotaWindow(label: "5h", remaining: 0, reset: now.addingTimeInterval(-60), duration: 18_000)
        assert(lowQuotaAlertToDeliver(accountID: "acct", windows: [expiredZero], shown: &noAlerts, now: now) == nil)
        // A spent Claude credit cap is overflow money, not plan quota: the Weekly window still drives the alert
        let spentCredits = lowQuotaAlertToDeliver(accountID: "acct", windows: [
            QuotaWindow(label: "5h", remaining: 74, reset: now.addingTimeInterval(3_600), duration: 18_000),
            QuotaWindow(label: "Weekly", remaining: 29, reset: now.addingTimeInterval(86_400), duration: 604_800),
            QuotaWindow(label: "Extra usage", remaining: 0, reset: now.addingTimeInterval(20 * 86_400), duration: 31 * 86_400),
        ], shown: &noAlerts, now: now)
        assert(spentCredits?.remaining == 29 && spentCredits?.key == "low30|acct|Weekly" && spentCredits?.window.label == "Weekly")

        // 8. v0.5.9: EasyCLIProxyAPI embedded quota/model_quotas parser & Codable round-trip
        let futureResetSec = Int(now.addingTimeInterval(3600 * 48).timeIntervalSince1970)
        let pastResetSec = Int(now.addingTimeInterval(-3600).timeIntervalSince1970)
        let cpaFileSample: [String: Any] = [
            "quota": [
                "observed_at": ISO8601DateFormatter.standard.string(from: now.addingTimeInterval(-10)),
                "signals": [
                    "Anthropic-Ratelimit-Unified-7d-Utilization": "0.64",
                    "Anthropic-Ratelimit-Unified-7d-Reset": "\(futureResetSec)",
                    "Anthropic-Ratelimit-Unified-7d-Status": "allowed",
                ],
            ],
            "model_quotas": [
                "claude-mythos-5-2": [
                    "observed_at": ISO8601DateFormatter.standard.string(from: now.addingTimeInterval(-5)),
                    "signals": [
                        "Anthropic-Ratelimit-Unified-7d-Utilization": "0.64",
                        "Anthropic-Ratelimit-Unified-7d-Reset": "\(futureResetSec)",
                        "Anthropic-Ratelimit-Unified-7d_oi-Utilization": "1.0",
                        "Anthropic-Ratelimit-Unified-7d_oi-Reset": "\(futureResetSec)",
                        "Anthropic-Ratelimit-Unified-7d_oi-Status": "rejected",
                    ],
                ],
                "claude-haiku-5-5": [
                    "observed_at": ISO8601DateFormatter.standard.string(from: now.addingTimeInterval(-300)),
                    "signals": [
                        "Anthropic-Ratelimit-Unified-5h-Utilization": "0.90",
                        "Anthropic-Ratelimit-Unified-5h-Reset": "\(pastResetSec)",
                        "Anthropic-Ratelimit-Unified-7d-Utilization": "0.33",
                        "Anthropic-Ratelimit-Unified-7d-Reset": "\(futureResetSec)",
                    ],
                ],
            ],
        ]
        let embedded = parseEasyCPAEmbeddedQuota(from: cpaFileSample, plan: "Ultra", now: now)
        assert(embedded != nil && embedded?.plan == "Ultra")
        assert(embedded?.windows.map(\.label) == ["5h", "Weekly", "Fable / Mythos"])
        assert(embedded?.windows[0].remaining == 100) // past 5h reset -> refreshed
        assert(abs((embedded?.windows[1].remaining ?? 0) - 36.0) < 0.01) // newer 0.64 beats older 0.33
        assert(embedded?.windows[2].remaining == 0) // 7d_oi at 1.0 -> 0%
        let overLimit = parseEasyCPAEmbeddedQuota(from: ["quota": ["signals": [
            "anthropic-ratelimit-unified-5h-utilization": "1.02", "anthropic-ratelimit-unified-5h-reset": "\(futureResetSec)",
        ]]], plan: nil, now: now)
        assert(overLimit?.windows.first?.remaining == 0) // 102% used, not 1.02%
        let prevWithReset = AccountQuota(
            windows: [],
            plan: "Ultra",
            resetCredits: 1,
            creditExpiry: now.addingTimeInterval(86_400),
            resetOptions: [QuotaResetOption(id: "g1", buttonTitle: "1 full", shortTitle: "Full", detailText: "Clears Weekly", remainingCount: 1, expiresAt: nil, kind: .claudeGrant(grantID: "g1", organizationID: "org1", clears: ["seven_day"], label: "Full"))]
        )
        let mergedEmbedded = embedded!.mergingMetadata(from: prevWithReset)
        assert(mergedEmbedded.resetOptions.count == 1 && mergedEmbedded.resetCredits == 1 && mergedEmbedded.windows.count == 3)
        // Traffic headers carry a few windows and no balance, so the rest of the last direct answer stays
        let liveAnswer = AccountQuota(windows: [
            QuotaWindow(label: "Weekly", remaining: 40, reset: nil, duration: 604_800),
            QuotaWindow(label: "Opus", remaining: 70, reset: nil, duration: 604_800),
        ], plan: "Ultra", balance: "$12.34 / $50.00 credits")
        let withHeaders = embedded!.mergingMetadata(from: liveAnswer, partial: true)
        assert(withHeaders.windows.map(\.label) == ["Weekly", "Opus", "5h", "Fable / Mythos"])
        assert(abs(withHeaders.windows[0].remaining! - 36) < 0.01 && withHeaders.windows[1].remaining == 70)
        assert(withHeaders.balance == liveAnswer.balance)
        // A direct answer without a balance means the credits were turned off
        let creditsOff = AccountQuota(windows: liveAnswer.windows, plan: nil, balance: nil).mergingMetadata(from: liveAnswer)
        assert(creditsOff.balance == nil && creditsOff.plan == "Ultra")
        let encodedQuota = try! JSONEncoder().encode(["k": mergedEmbedded])
        let decodedQuota = try! JSONDecoder().decode([String: AccountQuota].self, from: encodedQuota)
        assert(decodedQuota["k"] == mergedEmbedded)
        assert(formatPlanName("default_claude_ai") == nil)
        assert(formatPlanName("default_claude_max_20x") == "Ultra")
        assert(formatPlanName("claude_pro") == "Pro")

        // Sub2API parsing (untested against a live server)
        do {
            let cfg = PoolServerSourceConfig(kind: .sub2api, name: "s2a", baseURL: "http://x", enabled: true)
            let env = try unwrapSub2APIEnvelope(["code": 0, "data": ["items": [["id": 7, "name": "a", "platform": "anthropic", "type": "oauth", "status": "active", "schedulable": true]], "total": 1]])
            let rows = sub2apiItems(env)
            assert(rows.count == 1)
            let acct = parseSub2APIAccount(rows[0], config: cfg)!
            assert(acct.state == .available && acct.providerKind == .claude && acct.rawAccountID == "7")
            let future = ISO8601DateFormatter().string(from: Date().addingTimeInterval(600))
            let cool = parseSub2APIAccount(["id": 8, "name": "b", "platform": "openai", "status": "active", "rate_limit_reset_at": future], config: cfg)!
            assert(cool.state == .cooling && cool.inCooldown)
            let off = parseSub2APIAccount(["id": 9, "platform": "openai", "schedulable": false], config: cfg)!
            assert(off.disabled && off.state == .paused)
            // The server takes a failed account out of routing itself. That is not a pause.
            for (message, state) in [("Access forbidden (403)", .unavailable), ("token refresh failed: invalid_grant", .reauthRequired)] as [(String, PoolAccountState)] {
                let failed = parseSub2APIAccount(["id": 10, "platform": "anthropic", "status": "error", "error_message": message, "schedulable": false], config: cfg)!
                assert(!failed.disabled && failed.state == state)
            }
            // The list holds the Codex windows that the server saw last. A window that has ended is empty again.
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            let codex = sub2apiQuota(from: ["extra": ["codex_5h_used_percent": 70, "codex_5h_reset_at": "2027-01-15T07:00:00Z",
                                                      "codex_7d_used_percent": 40.5, "codex_7d_reset_at": "2027-01-18T08:00:00Z"]], provider: .codex, now: start)
            assert(codex?.windows.map(\.label) == ["5h", "Weekly"] && codex?.windows.map(\.remaining) == [100, 59.5])
            assert(codex?.windows.map(\.reset) == [nil, start.addingTimeInterval(3 * 86_400)])
            var threw = false
            do { _ = try unwrapSub2APIEnvelope(["code": 1, "message": "bad"]) } catch { threw = true }
            assert(threw)
        } catch { assertionFailure("sub2api envelope: \(error)") }
        // codex reset credit expiry comes from the earliest available credit
        do {
            let soon = Date().addingTimeInterval(86_400)
            let later = Date().addingTimeInterval(5 * 86_400)
            let f = ISO8601DateFormatter()
            let opt = parseCodexResetOption(["credits": [["status": "available", "expires_at": f.string(from: later)], ["status": "available", "expires_at": f.string(from: soon)]]])
            assert(opt?.remainingCount == 2)
            assert(abs((opt?.expiresAt ?? .distantPast).timeIntervalSince(soon)) < 2)
        }
        // Agent skill installer: universal copy, relative links, foreign folders left alone, clean uninstall
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("poolbar-skill-test-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: root) }
            let home = root.appendingPathComponent("home", isDirectory: true)
            let bundled = root.appendingPathComponent("bundle/poolbar", isDirectory: true)
            try fm.createDirectory(at: bundled, withIntermediateDirectories: true)
            try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
            func skill(_ version: Int, _ body: String = "# PoolBar\n") -> String {
                "---\nname: poolbar\ndescription: test\nmetadata:\n  author: PoolBar\n  version: \"\(version)\"\n---\n\n\(body)"
            }
            let skillText = skill(1)
            try skillText.write(to: bundled.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

            let claude = AgentSkillInstaller.target(id: "claude")!
            assert(claude.id == "claude-code")
            assert(AgentSkillInstaller.isDetected(claude, home: home))
            assert(!AgentSkillInstaller.isDetected(AgentSkillInstaller.target(id: "hermes")!, home: home))
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).universal == .notInstalled)

            let devin = AgentSkillInstaller.target(id: "devin")!
            try AgentSkillInstaller.install(targets: [claude, devin], home: home, bundled: bundled)
            let canonical = AgentSkillInstaller.canonicalDirectory(home: home)
            assert(fm.fileExists(atPath: canonical.appendingPathComponent("SKILL.md").path))
            let claudeLink = AgentSkillInstaller.linkLocation(for: claude, home: home)
            let claudeTarget = try fm.destinationOfSymbolicLink(atPath: claudeLink.path)
            assert(claudeTarget == "../../.agents/skills/poolbar")
            let devinTarget = try fm.destinationOfSymbolicLink(atPath: AgentSkillInstaller.linkLocation(for: devin, home: home).path)
            assert(devinTarget == "../../../.agents/skills/poolbar")
            let linkedText = try String(contentsOf: claudeLink.appendingPathComponent("SKILL.md"), encoding: .utf8)
            assert(linkedText == skillText)
            let report = AgentSkillInstaller.report(home: home, bundled: bundled)
            assert(report.universal == .installed)
            assert(report.targets.first { $0.id == "claude-code" }?.state == .installed)
            assert(report.targets.first { $0.id == "hermes" }?.state == .notInstalled)

            // Same version with different text (local edits) is not an update.
            let bundledSkill = bundled.appendingPathComponent("SKILL.md")
            try skill(1, "Edited locally.\n").write(to: canonical.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).universal == .installed)
            let skillCheck1 = try AgentSkillInstaller.updateInstalled(home: home, bundled: bundled).isEmpty
            assert(skillCheck1)

            // A higher bundled version marks the install outdated; update refreshes it and links follow.
            try skill(2, "# PoolBar v2\n").write(to: bundledSkill, atomically: true, encoding: .utf8)
            let outdated = AgentSkillInstaller.report(home: home, bundled: bundled)
            assert(outdated.universal == .outdated)
            assert(outdated.installedVersion == 1 && outdated.bundledVersion == 2)
            assert(outdated.targets.first { $0.id == "claude-code" }?.state == .outdated)
            let updateLines = try AgentSkillInstaller.updateInstalled(home: home, bundled: bundled)
            assert(updateLines.count == 1)
            let skillCheck2 = try String(contentsOf: claudeLink.appendingPathComponent("SKILL.md"), encoding: .utf8) == skill(2, "# PoolBar v2\n")
            assert(skillCheck2)
            assert((try? fm.destinationOfSymbolicLink(atPath: claudeLink.path)) == "../../.agents/skills/poolbar")
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).universal == .installed)
            let skillCheck3 = try AgentSkillInstaller.updateInstalled(home: home, bundled: bundled).isEmpty
            assert(skillCheck3)

            // A newer installed skill (for example from `npx skills`) is never downgraded.
            try skill(3, "# From GitHub\n").write(to: canonical.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).universal == .installed)
            let skillCheck4 = try AgentSkillInstaller.updateInstalled(home: home, bundled: bundled).isEmpty
            assert(skillCheck4)
            // Changing only links keeps the universal copy as it is.
            try AgentSkillInstaller.install(targets: [claude], home: home, bundled: bundled, refreshUniversal: false)
            let skillCheck5 = try String(contentsOf: canonical.appendingPathComponent("SKILL.md"), encoding: .utf8) == skill(3, "# From GitHub\n")
            assert(skillCheck5)
            try AgentSkillInstaller.install(targets: [claude], home: home, bundled: bundled)
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).universal == .installed)

            // An agent folder holding a real (copied) older PoolBar skill is refreshed in place.
            let goose = AgentSkillInstaller.target(id: "goose")!
            let gooseLocation = AgentSkillInstaller.linkLocation(for: goose, home: home)
            try fm.createDirectory(at: gooseLocation, withIntermediateDirectories: true)
            try skill(1).write(to: gooseLocation.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).targets.first { $0.id == "goose" }?.state == .outdated)
            let skillCheck6 = try AgentSkillInstaller.updateInstalled(home: home, bundled: bundled).count == 1
            assert(skillCheck6)
            assert((try? fm.destinationOfSymbolicLink(atPath: gooseLocation.path)) == nil)
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).targets.first { $0.id == "goose" }?.state == .installed)
            try fm.removeItem(at: gooseLocation)

            // Links from 0.7.0–0.7.2 for agents that read ~/.agents/skills themselves (Pi, Factory Droid,
            // Kilo Code) are removed; `npx skills -g` never links them either.
            let legacyLinks = AgentSkillInstaller.legacyLinkPaths.map { home.appendingPathComponent($0).appendingPathComponent("poolbar") }
            for old in legacyLinks {
                try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: old.path, withDestinationPath: AgentSkillInstaller.relativePath(from: old.deletingLastPathComponent(), to: canonical))
            }
            let foreignOld = home.appendingPathComponent(".factory/skills/other")
            try fm.createDirectory(at: foreignOld, withIntermediateDirectories: true)
            let migrated = try AgentSkillInstaller.updateInstalled(home: home, bundled: bundled)
            assert(migrated.filter { $0.hasPrefix("Removed old link") }.count == 3)
            assert(legacyLinks.allSatisfy { (try? fm.destinationOfSymbolicLink(atPath: $0.path)) == nil })
            assert(fm.fileExists(atPath: foreignOld.path))
            let migratedAgain = try AgentSkillInstaller.updateInstalled(home: home, bundled: bundled)
            assert(migratedAgain.isEmpty)
            // An explicit install also drops them.
            let oldPi = legacyLinks[0]
            try fm.createSymbolicLink(atPath: oldPi.path, withDestinationPath: AgentSkillInstaller.relativePath(from: oldPi.deletingLastPathComponent(), to: canonical))
            try AgentSkillInstaller.install(targets: [claude], home: home, bundled: bundled)
            assert((try? fm.destinationOfSymbolicLink(atPath: oldPi.path)) == nil)

            // Same split as `npx skills add -g`: universal agents need no link, the rest link here.
            for id in ["pi", "cursor", "opencode", "gemini-cli", "copilot", "amp", "droid", "kilo", "codex"] {
                assert(AgentSkillInstaller.target(id: id) == nil && AgentSkillInstaller.isUniversalAgent(id: id))
            }
            let expectedLinks = [
                "claude-code": ".claude/skills", "devin": ".config/devin/skills", "goose": ".config/goose/skills",
                "qwen-code": ".qwen/skills", "kiro-cli": ".kiro/skills", "zcode": ".zcode/skills", "hermes": ".hermes/skills",
            ]
            assert(Dictionary(uniqueKeysWithValues: AgentSkillInstaller.linkTargets.map { ($0.id, $0.skillsPath) }) == expectedLinks)

            // Updating never installs: an empty home stays empty.
            let emptyHome = root.appendingPathComponent("empty-home", isDirectory: true)
            try fm.createDirectory(at: emptyHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
            let skillCheck7 = try AgentSkillInstaller.updateInstalled(home: emptyHome, bundled: bundled).isEmpty
            assert(skillCheck7)
            assert(!fm.fileExists(atPath: AgentSkillInstaller.canonicalDirectory(home: emptyHome).path))
            assert(!fm.fileExists(atPath: AgentSkillInstaller.linkLocation(for: claude, home: emptyHome).path))

            // Someone else's "poolbar" skill folder is never replaced.
            let hermes = AgentSkillInstaller.target(id: "hermes")!
            let hermesLocation = AgentSkillInstaller.linkLocation(for: hermes, home: home)
            try fm.createDirectory(at: hermesLocation, withIntermediateDirectories: true)
            try "---\nname: other\n---\n".write(to: hermesLocation.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            var blocked = false
            do { try AgentSkillInstaller.install(targets: [hermes], home: home, bundled: bundled) } catch { blocked = true }
            assert(blocked)
            assert(AgentSkillInstaller.report(home: home, bundled: bundled).targets.first { $0.id == "hermes" }?.state == .foreign)

            // The same when the folder is a symlink to that other skill.
            let gooseLink = AgentSkillInstaller.linkLocation(for: goose, home: home)
            try? fm.removeItem(at: gooseLink)
            try fm.createSymbolicLink(at: gooseLink, withDestinationURL: hermesLocation)
            blocked = false
            do { try AgentSkillInstaller.install(targets: [goose], home: home, bundled: bundled) } catch { blocked = true }
            assert(blocked)

            // ~/.claude can be a symlink into a dotfiles folder: the link must work from its real place.
            let dotfilesHome = root.appendingPathComponent("dotfiles-home", isDirectory: true)
            try fm.createDirectory(at: dotfilesHome.appendingPathComponent("dotfiles/claude"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: dotfilesHome.appendingPathComponent(".claude").path, withDestinationPath: "dotfiles/claude")
            try AgentSkillInstaller.install(targets: [claude], home: dotfilesHome, bundled: bundled)
            assert(AgentSkillInstaller.skillText(in: AgentSkillInstaller.linkLocation(for: claude, home: dotfilesHome)) != nil)
            assert(AgentSkillInstaller.report(home: dotfilesHome, bundled: bundled).targets.first { $0.id == "claude-code" }?.state == .installed)
            assert(AgentSkillInstaller.removeLink(for: claude, home: dotfilesHome))

            // ~/.claude/skills can be ~/.agents/skills itself: the universal copy must stay.
            let sharedHome = root.appendingPathComponent("shared-home", isDirectory: true)
            let sharedCopy = AgentSkillInstaller.canonicalDirectory(home: sharedHome)
            try fm.createDirectory(at: sharedCopy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: sharedHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: sharedHome.appendingPathComponent(".claude/skills").path, withDestinationPath: "../.agents/skills")
            try AgentSkillInstaller.install(targets: [claude], home: sharedHome, bundled: bundled)
            assert(AgentSkillInstaller.skillText(in: sharedCopy) != nil)
            assert(!AgentSkillInstaller.removeLink(for: claude, home: sharedHome) && AgentSkillInstaller.skillText(in: sharedCopy) != nil)

            AgentSkillInstaller.uninstall(home: home)
            assert(!fm.fileExists(atPath: canonical.path))
            assert((try? fm.destinationOfSymbolicLink(atPath: claudeLink.path)) == nil)
            assert(fm.fileExists(atPath: hermesLocation.appendingPathComponent("SKILL.md").path))

            assert(AgentSkillInstaller.skillVersion(skill(7)) == 7)
            assert(AgentSkillInstaller.skillVersion("---\nname: poolbar\n---\n") == nil)
            assert(AgentSkillInstaller.skillVersion("---\nname: poolbar\nmetadata:\n  version: '4'\n---\n") == 4)
            assert(AgentSkillInstaller.freshness(installed: skill(1), shipped: skill(2)) == .outdated)
            assert(AgentSkillInstaller.freshness(installed: "---\nname: poolbar\n---\nold", shipped: skill(1)) == .outdated)
            // The command is this app's own link in ~/.local/bin, or the link that Homebrew makes to the same launcher
            let launcher = root.appendingPathComponent("PoolBar.app/Contents/Resources/poolbar"), brewed = root.appendingPathComponent("homebrew/bin/poolbar")
            func commandLink(_ launcher: URL) -> String? { AgentSkillInstaller.commandLink(home: home, homebrew: [brewed.path], launcher: launcher)?.path }
            try fm.createDirectory(at: brewed.deletingLastPathComponent(), withIntermediateDirectories: true)
            assert(commandLink(launcher) == nil)
            try fm.createSymbolicLink(at: brewed, withDestinationURL: launcher)
            assert(commandLink(launcher) == brewed.path && commandLink(root.appendingPathComponent("Other.app/poolbar")) == nil)
            try AgentSkillInstaller.installCommandLink(home: home, launcher: launcher)
            assert(commandLink(launcher) == AgentSkillInstaller.commandLinkLocation(home: home).path)
            // Another author can use this name too. That skill is not PoolBar's to replace or remove
            assert(AgentSkillInstaller.isPoolBarSkill(skill(1)) && !AgentSkillInstaller.isPoolBarSkill("---\nname: poolbar\ndescription: x\n---\nbody"))
            assert(!AgentSkillInstaller.isPoolBarSkill("# name: poolbar"))
            assert(AgentSkillInstaller.relativePath(from: URL(fileURLWithPath: "/h/.config/devin/skills"), to: URL(fileURLWithPath: "/h/.agents/skills/poolbar")) == "../../../.agents/skills/poolbar")
        } catch { assertionFailure("agent skill installer: \(error)") }

        // The shipped SKILL.md is pinned to its version: editing the skill without bumping
        // `metadata.version` would leave installed copies stale, so this fails until both change.
        do {
            let repoSkill = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("skills/poolbar/SKILL.md")
            let data = try Data(contentsOf: repoSkill)
            let text = String(decoding: data, as: UTF8.self)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let pinned: [Int: String] = [
                3: "37b171e8f0cc7b8108b68d80f526f54d37b545ab5cb29ad9771f5ad349338274",
                4: "57b657548ab4bdfd41e1b858da6b1c562797001c4ac16c86f7b40b88616983db",
            ]
            let version = AgentSkillInstaller.skillVersion(text)
            assert(AgentSkillInstaller.isPoolBarSkill(text))
            assert(version.flatMap { pinned[$0] } == digest,
                   "skills/poolbar/SKILL.md changed: bump metadata.version and pin the new SHA-256 (\(digest)) here")
        } catch { assertionFailure("bundled skill: \(error)") }

        // A status page that cannot be read says nothing about a known incident
        func incident(_ provider: ProviderKind) -> ProviderIncident {
            ProviderIncident(provider: provider, severity: .major, description: "Down", pageURL: URL(string: "https://example.com")!)
        }
        assert(ProviderStatusMonitor.incidents(
            after: [.claude: .failed, .codex: .operational, .copilot: .incident(incident(.copilot))],
            known: [.claude: incident(.claude), .codex: incident(.codex)]
        ) == [.claude: incident(.claude), .copilot: incident(.copilot)])

        print("PoolBarTests passed")
    }

    @MainActor
    static func gatewayTests(home: String) async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func fetch(_ kind: PoolSourceKind, _ path: String = "proxy", key: String? = "sample-key") async throws -> ServerSourceSnapshot {
            let url = "https://fixture.invalid/" + path
            let config = PoolServerSourceConfig(id: "test", kind: kind, name: "Test", baseURL: url)
            let session = URLSessionConfiguration.ephemeral
            session.protocolClasses = [GatewayProtocol.self]
            return try await GatewaySourceClient(config: config, key: key)
                .fetchSnapshot(period: .day, now: now, configuration: session)
        }
        assert(PoolSourceKind.liteLLM.normalizedEndpoint("http://example.org") == nil)
        assert(PoolSourceKind.openCodex.normalizedEndpoint("http://127.0.0.1:10100/") == "http://127.0.0.1:10100")
        assert(PoolSourceKind.omniRoute.normalizedEndpoint("https://example.org?sample=1") == nil)
        assert(PoolSourceKind.ccSwitch.normalizedEndpoint("https://example.org") == nil)
        // Auto-Detect finds 127.0.0.1, so a server saved as localhost must not be added a second time
        for saved in ["http://localhost:9317", "http://LOCALHOST:9317/", "127.0.0.1:9317"] {
            assert(PoolSourceKind.easyCLIProxyAPI.isSameServer(saved, "http://127.0.0.1:9317"), saved)
        }
        for other in ["http://localhost:2455", "http://localhost.example.com:9317", "https://127.0.0.1:9317", "http://127.0.0.1:9317/cpa"] {
            assert(!PoolSourceKind.easyCLIProxyAPI.isSameServer(other, "http://127.0.0.1:9317"), other)
        }
        let lite = try await fetch(.liteLLM)
        let account = lite.accounts[0]
        let budget = lite.quotas[account.id]!.windows[0]
        assert(account.state == .available && budget.remaining == 65 && budget.reset != nil)
        assert(!account.capabilities.canPauseResume && !account.capabilities.canReauth && !account.capabilities.canEditNote)
        let encoded = try JSONEncoder().encode(lite.accounts)
        assert(!String(decoding: encoded, as: UTF8.self).contains("sample-key"))
        assert(lite.quotas[account.id]!.windows.map(\.remaining) == [65, 75])
        assert(lite.quotas[account.id]!.windows[1].reset == quotaDate("2027-01-16T00:00:00Z"))
        assert(lite.overview == nil && lite.gatewayUsage?.includedInOverview == false && lite.gatewayUsage?.total.requests == nil)
        assert(lite.gatewayUsage?.rows.first?.label == "model-a" && lite.gatewayUsage?.total.tokens == 50)
        assert(lite.gatewayUsage?.scope.contains("2027-01-15 UTC") == true)
        let spendOnly = try await fetch(.liteLLM, "spend")
        assert(spendOnly.gatewayUsage == lite.gatewayUsage && spendOnly.accounts.isEmpty && spendOnly.overview == nil)
        let expired = try await fetch(.liteLLM, "expired")
        assert(expired.gatewayUsage == nil)
        assert(expired.accounts[0].state == .unavailable && expired.quotas.values.first?.windows.isEmpty == true)
        let omni = try await fetch(.omniRoute)
        assert(omni.accounts.count == 2 && omni.accounts[0].state == .quotaExceeded)
        assert(omni.quotas[omni.accounts[0].id]?.windows.map(\.remaining) == [50, 0])
        assert(omni.accounts[1].providerKind == .claude)
        assert(omni.quotas[omni.accounts[1].id]?.windows.map(\.remaining) == [25, 80])
        assert(omni.usageByAccount.count == 1 && omni.usageByAccount[omni.accounts[0].id]?.failures == 1)
        assert(omni.overview?.errorRate == 20 && omni.overview?.totalTokens == 150 && omni.gatewayUsage?.rows.count == 3)
        assert(omni.gatewayUsage?.scope.contains("top models") == true)
        let keyOnly = try await fetch(.omniRoute, "self")
        assert(keyOnly.accounts.count == 1 && keyOnly.usageByAccount.count == 1 && keyOnly.overview == omni.overview)
        let truncated = try await fetch(.omniRoute, "retention")
        assert(truncated.gatewayUsage == nil && truncated.overview == nil)
        let empty = try await fetch(.omniRoute, "empty")
        assert(empty.accounts.isEmpty && empty.overview == nil)
        let nine = try await fetch(.nineRouter)
        assert(nine.accounts.isEmpty && nine.overview?.totalRequests == 3 && nine.overview?.totalTokens == 360)
        let accountRows = nine.gatewayUsage!.rows.filter { $0.dimension == .account }
        assert(accountRows.count == 1 && accountRows[0].metrics.tokens == 360 && accountRows[0].metrics.costUSD == 0.75)
        assert(nine.gatewayUsage?.rows.count == 3 && nine.overview?.timeline.count == 24)
        assert(nine.overview?.tokenSeries(period: .day, now: now).last == 360)
        let ocx = try await fetch(.openCodex)
        assert(ocx.accounts.map(\.state) == [.available, .paused, .reauthRequired, .unknown, .quotaExceeded])
        assert(ocx.accounts[1].disabled && ocx.accounts[2].requiresLogin && ocx.accounts[0].providerKind == .codex)
        assert(!ocx.accounts.contains(where: { $0.capabilities.canPauseResume }) && ocx.usageByAccount.isEmpty)
        let windows = ocx.quotas[ocx.accounts[0].id]!.windows
        assert(windows.map(\.label) == ["5h", "Weekly"] && windows.map(\.remaining) == [80, 60])
        assert(windows[0].duration == 18000 && windows[0].reset != nil)
        assert(ocx.quotas[ocx.accounts[3].id]!.windows.isEmpty && ocx.quotas[ocx.accounts[4].id]?.windows.first?.remaining == 0)
        assert(ocx.gatewayUsage?.rows.count == 4 && ocx.gatewayUsage?.rows[1].label == "main (ambiguous)")
        assert(ocx.overview?.timeline.last?.tokens == 800)
        let quotaOnly = try await fetch(.openCodex, "pool")
        assert(quotaOnly.accounts.map(\.id) == ocx.accounts.map(\.id) && quotaOnly.quotas == ocx.quotas)
        assert(quotaOnly.overview == nil && quotaOnly.gatewayUsage == nil)
        let data = try JSONEncoder().encode([omni, nine, lite, ocx].compactMap(\.gatewayUsage))
        assert(!String(decoding: data, as: UTF8.self).contains("sample-key"))
        assert(ocx.overview?.estimatedCost == 0.5 && ocx.overview?.pricedRequests == 4)
        let combined = UsageOverview.merge([nine.overview!, ocx.overview!])
        assert(combined?.totalTokens == 1160 && combined?.reportsOutcomes == false)
        for (kind, path) in [(PoolSourceKind.omniRoute, "denied"), (.nineRouter, "invalid"), (.openCodex, "partial")] {
            do {
                _ = try await fetch(kind, path)
                assertionFailure("Invalid report accepted")
            } catch let error as SourceError {
                assert(!error.localizedDescription.contains("sample-key"))
            }
        }
        do {
            _ = try await fetch(.liteLLM, key: nil)
            assertionFailure("Missing key accepted")
        } catch SourceError.authFailed {}

        // A partial chart or an incomplete response must never turn into a full report.
        let gateway = GatewaySourceClient(config: .init(kind: .nineRouter, name: "9router", baseURL: "https://fixture.invalid"), key: nil)
        let stats = ["totalRequests": 7, "totalPromptTokens": 700, "totalCompletionTokens": 70]
        let daily: [[String: Any]] = (1...7).map { ["label": "Jan \($0)", "requests": 1, "tokens": 110] }
        let (seven, dailyReport) = try gateway.nineUsage(stats, chart: daily, period: .week, now: now)
        assert(seven.timeline.isEmpty && dailyReport.rows.count == 7 && dailyReport.rows.last?.metrics.tokens == 110)
        let (_, partialChart) = try gateway.nineUsage(stats, chart: Array(daily.dropLast()), period: .week, now: now)
        assert(partialChart.rows.isEmpty && partialChart.total.tokens == 770)
        let mismatched = ["totalRequests": 7, "totalPromptTokens": 701, "totalCompletionTokens": 70]
        let (_, mismatchedChart) = try gateway.nineUsage(mismatched, chart: daily, period: .week, now: now)
        assert(mismatchedChart.rows.isEmpty && mismatchedChart.total.tokens == 771)
        assert(gateway.liteRange(.week, now: now).start == "2027-01-09")
        assert(gateway.liteRange(.month, now: now).start == "2026-12-17")
        assert(gateway.liteUsage([[:], [:]], period: .day, now: now) == nil)
        var usageResponse: [String: Any] = ["since": 1799913600000, "until": 1800000000000, "customWindow": true,
                                            "summary": ["requests": 1, "totalTokens": 2]]
        let chart: [String: Any] = ["start": 1799917200, "end": 1800003600, "buckets": 24, "bucketSeconds": 3600,
                                    "metric": "total", "aggregation": "sum", "series": [["points": Array(repeating: 1, count: 24)]],
                                    "truncated": true]
        let (summaryOnly, _) = try gateway.openCodexUsage(usageResponse, chart: chart, period: .day, now: now)
        assert(summaryOnly.timeline.isEmpty && summaryOnly.totalTokens == 2)
        usageResponse["usageIncomplete"] = true
        assert((try? gateway.openCodexUsage(usageResponse, chart: nil, period: .day, now: now)) == nil)
        usageResponse["usageIncomplete"] = nil
        assert((try? gateway.openCodexUsage(usageResponse, chart: nil, period: .week, now: now)) == nil)

        let file = URL(fileURLWithPath: home).appendingPathComponent("cc-switch.db")
        var db: OpaquePointer?
        assert(sqlite3_open(file.path, &db) == SQLITE_OK)
        let setup = """
        CREATE TABLE proxy_request_logs (created_at INTEGER, app_type TEXT, input_tokens INTEGER,
            output_tokens INTEGER, cache_read_tokens INTEGER, cache_creation_tokens INTEGER,
            status_code INTEGER, total_cost_usd TEXT, data_source TEXT, input_token_semantics INTEGER);
        INSERT INTO proxy_request_logs VALUES
            (1799999950,'codex',100,10,20,10,200,'0.1','proxy',1),
            (1799999951,'claude',100,10,20,10,503,'0.2','proxy',2),
            (1799999952,'gemini',100,10,20,10,200,'0.3','proxy',0),
            (1799999953,'codex',999,0,0,0,200,'0.5','codex_session',1),
            (1800000001,'codex',999,0,0,0,200,'0.5','proxy',1),
            (1799900000,'codex',30,0,0,0,200,'0.5','proxy',1);
        """
        assert(sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK)
        assert(sqlite3_close(db) == SQLITE_OK)
        let original = try Data(contentsOf: file)
        let config = PoolServerSourceConfig(id: "local", kind: .ccSwitch, name: "Local", baseURL: file.path)
        let client = GatewaySourceClient(config: config, key: nil)
        let day = try await client.fetchSnapshot(period: .day, now: now)
        assert(day.accounts.isEmpty && day.overview?.totalRequests == 3 && day.overview?.totalTokens == 370)
        assert(day.overview?.reportsOutcomes == true && day.overview?.failureCount == 1)
        let week = try await client.fetchSnapshot(period: .week, now: now)
        assert(week.overview?.totalTokens == 400)
        assert((try? Data(contentsOf: file)) == original)
        assert(CCSwitchUsage.detect(path: file.path) == nil)
        assert(day.gatewayUsage?.rows.count == 3 && day.overview?.timeline.count == 1)
        assert(sqlite3_open(file.path, &db) == SQLITE_OK)
        let updates = """
        ALTER TABLE proxy_request_logs ADD COLUMN provider_id TEXT DEFAULT 'same';
        ALTER TABLE proxy_request_logs ADD COLUMN model TEXT DEFAULT 'model-a';
        CREATE TABLE providers (id TEXT, app_type TEXT, name TEXT);
        INSERT INTO providers VALUES ('same','codex','OpenAI'), ('same','claude','Claude'), ('same','claude','Other');
        UPDATE proxy_request_logs SET model='model-b' WHERE app_type='claude';
        """
        assert(sqlite3_exec(db, updates, nil, nil, nil) == SQLITE_OK)
        assert(sqlite3_close(db) == SQLITE_OK)
        assert(CCSwitchUsage.detect(path: file.path)?.kind == .ccSwitch)
        let modern = try await client.fetchSnapshot(period: .day, now: now)
        assert(modern.overview == day.overview && modern.gatewayUsage?.rows.count == 5)
        let groups = modern.gatewayUsage!.rows
        assert(groups.first(where: { $0.label == "codex · OpenAI" })?.metrics.tokens == 110)
        assert(groups.first(where: { $0.label == "model-a" })?.metrics.tokens == 230)
        assert(groups.first(where: { $0.label == "model-b" })?.metrics.failures == 1)
        assert(sqlite3_open(file.path, &db) == SQLITE_OK)
        let current = "UPDATE proxy_request_logs SET created_at = \(Int(Date().timeIntervalSince1970) - 60) WHERE data_source='proxy'"
        assert(sqlite3_exec(db, current, nil, nil, nil) == SQLITE_OK)
        assert(sqlite3_close(db) == SQLITE_OK)
        let defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain) }
        var fixture = defaults
        fixture["poolbar.serverSources.v1"] = try JSONEncoder().encode([config])
        UserDefaults.standard.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        let store = PoolBarStore(mode: .cliUsage)
        await store.refresh(usagePeriod: .day)
        assert(store.sourceHealth[config.id]?.ok == true && store.overview != nil && !store.overviewIsLocalCLI)
        assert(store.accounts.isEmpty && store.gatewayReports.count == 1)
        let restored = PoolBarStore(mode: .cliUsage)
        assert(restored.gatewayReports == store.gatewayReports)
        assert(PoolBarStore().gatewayReports.isEmpty)
        var moved = config
        moved.baseURL = file.path + ".missing"
        fixture["poolbar.serverSources.v1"] = try JSONEncoder().encode([moved])
        UserDefaults.standard.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        let changed = PoolBarStore(mode: .cliUsage)
        assert(changed.overview == nil && changed.gatewayReports.isEmpty)
        await changed.refresh(usagePeriod: .day)
        assert(changed.sourceHealth[config.id]?.ok == false && !FileManager.default.fileExists(atPath: moved.baseURL))
        // Restore a successful snapshot before running the CLI cache checks in a separate process.
        fixture["poolbar.serverSources.v1"] = try JSONEncoder().encode([config])
        UserDefaults.standard.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        await store.refresh(usagePeriod: .day)
        assert(store.gatewayReports.first?.total.requests == 5)
        print("Read-only gateway tests passed")
    }

    @MainActor
    static func runtimeCacheTests() async throws {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        guard let home = ProcessInfo.processInfo.environment["POOLBAR_TEST_CACHE_HOME"], !home.isEmpty,
              support.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path + "/")
        else { fatalError("Expected an isolated cache home") }

        // A blank URL fails before any network I/O and exercises the offline fallback.
        let gatewayChild = CommandLine.arguments.contains("--gateway-cache")
        let server = gatewayChild
            ? PoolServerSourceConfig(id: "local", kind: .ccSwitch, name: "Local",
                                     baseURL: URL(fileURLWithPath: home).appendingPathComponent("cc-switch.db").path)
            : PoolServerSourceConfig(id: "fixture", kind: .easyCLIProxyAPI, name: "Test", baseURL: "")
        var preferences = PoolPreferences()
        preferences.periodRaw = UsagePeriod.week.rawValue
        preferences.localUsageScan = false
        preferences.providerStatusAlerts = false
        let encoder = JSONEncoder()
        UserDefaults.standard.setVolatileDomain([
            "poolbar.preferences.v1": try encoder.encode(preferences),
            "poolbar.serverSources.v1": try encoder.encode([server]),
            "poolbar.directAccounts.v1": try encoder.encode([DirectAccountRecord]())
        ], forName: UserDefaults.argumentDomain)
        if CommandLine.arguments.count > 2 {
            exit(await PoolBarCLI.run(arguments: Array(CommandLine.arguments.dropFirst().filter { $0 != "--gateway-cache" })))
        }

        func cachedAccount(_ index: String, _ state: PoolAccountState) -> PoolAccount {
            PoolAccount(
                id: "cpa:fixture:\(index)", sourceID: server.id, sourceKind: server.kind, sourceName: server.name,
                rawAccountID: index, authIndex: index, accountID: nil, providerKind: .codex,
                displayName: "Test \(index)", detailSubtitle: "", note: nil,
                disabled: false, requiresLogin: false, inCooldown: false, cooldownCount: 0,
                state: state, plan: nil, priority: nil, routingPolicy: nil,
                securityWorkAuthorized: false, limitWarmupEnabled: nil, quotaPlugin: nil,
                runtimeRequests: nil, capabilities: PoolAccountCapabilities()
            )
        }
        let account = cachedAccount("1", .quotaExceeded)
        // Plan limits are fine and only the paid overflow is spent, so this one needs no attention.
        let overflow = cachedAccount("2", .available)
        let overflowQuota = AccountQuota(windows: [
            QuotaWindow(label: "Weekly", remaining: 80, reset: nil, duration: 604_800),
            QuotaWindow(label: "Extra usage", remaining: 0, reset: nil, duration: nil),
        ] + ["Opus", "Sonnet", "Cowork", "Apps"].map { QuotaWindow(label: $0, remaining: 70, reset: nil, duration: nil) })
        let hour = Date(timeIntervalSince1970: 1_800_000_000)
        let overview = UsageOverview(totalRequests: 3, successCount: 3, failureCount: 0, canceledCount: 0,
                                     totalTokens: 50301, estimatedCost: 1.59, pricedRequests: 3,
                                     timeline: [(hour, 100), (hour.addingTimeInterval(1_800), 200), (hour.addingTimeInterval(3_600), 50001)])
        let usage = AccountUsage(requests: 3, failures: 0, tokens: overview.totalTokens)
        let cache = PoolBarRuntimeCache(
            fetchedAt: Date(), usagePeriodRaw: UsagePeriod.day.rawValue, accounts: [account, overflow],
            quotas: [overflow.id: overflowQuota], quotaErrors: [], accountUsage: [account.id: usage],
            overview: overview, overviewIsLocalCLI: false, sourceHealth: [:], providerIncidents: [:],
            usageFetchedAt: Date().addingTimeInterval(-7_200)
        )
        let url = support.appendingPathComponent("PoolBar/runtime-cache.json")
        let original = try encoder.encode(cache)
        assert(writeUserOnlyAtomically(original, to: url))

        func output(_ arguments: [String]) throws -> Data {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--runtime-cache"] + arguments
            let output = Pipe()
            child.standardOutput = output
            try child.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            assert(child.terminationStatus == 0)
            return data
        }
        func cli(_ arguments: String..., live: Bool = false) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: output(arguments + ["--json"] + (live ? [] : ["--cached"]))) as! [String: Any]
        }
        let day = try cli("usage", "--days", "1")
        assert(day["period_mismatch"] as? Bool == false)
        assert(day["overview_is_local_cli"] as? Bool == false)
        assert((day["overview"] as? [String: Any])?["total_tokens"] as? Int == overview.totalTokens)
        // One point an hour: a point a minute made a week of usage 350 KB of JSON
        let points = (day["overview"] as? [String: Any])?["timeline"] as? [[String: Any]]
        assert(points?.map { $0["tokens"] as? Int } == [300, 50001] && points?.first?["date"] as? String == "2027-01-15T08:00:00Z")
        // The totals cover every provider, so they are no answer for one
        let codexOnly = try cli("usage", "--days", "1", "--provider", "codex")
        assert(codexOnly["overview"] == nil && (codexOnly["account_usage"] as? [[String: Any]])?.count == 1)
        assert((day["account_usage"] as? [[String: Any]])?.first?["tokens"] as? Int == usage.tokens)
        let week = try cli("usage", "--days", "7")
        assert(week["period_mismatch"] as? Bool == true && week["overview"] == nil)
        assert((week["account_usage"] as? [[String: Any]])?.isEmpty == true)
        let status = try cli("status")
        let summary = status["summary"] as! [String: Any]
        assert(summary["active_accounts"] as? Int == 1 && summary["attention_accounts"] as? Int == 1)
        assert(summary["low_quota_accounts"] as? Int == 1)
        // The table shows every limit: the last one can be the one that is used up
        let table = try String(decoding: output(["status", "--cached"]), as: UTF8.self)
        assert(["7d 80%", "Extra usage 0%", "Opus 70%", "Sonnet 70%", "Cowork 70%", "Apps 70%"].allSatisfy(table.contains), table)
        // Usage totals can be older than the limits
        func age(_ answer: [String: Any]) -> Double? { (answer["cache"] as? [String: Any])?["age_seconds"] as? Double }
        assert((age(status) ?? 9_999) < 60 && (age(day) ?? 0) >= 7_200)
        let totals = try String(decoding: output(["usage", "--days", "1", "--cached"]), as: UTF8.self)
        assert(totals.components(separatedBy: "\n")[0].hasSuffix("$1.59 · cache 2h 0m old"), totals)
        assert((try? Data(contentsOf: url)) == original)

        let app = PoolBarStore()
        assert(app.overview == nil && app.accountUsage.isEmpty)
        let store = PoolBarStore(mode: .cliUsage)
        assert(store.overview == overview && store.runtimeUsagePeriod == .day)
        let edited = PoolBarStore(mode: .cli)
        edited.serverSources[0].enabled = false
        assert(edited.accounts.isEmpty && edited.accountUsage.isEmpty && edited.overview == nil)
        let watch = PoolBarStore(mode: .watch)
        assert(!watch.watchSettingsChanged && watch.accounts == [account, overflow])
        var defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults["poolbar.serverSources.v1"] = try encoder.encode([PoolServerSourceConfig]())
        UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        let removed = PoolBarStore(mode: .cli)
        assert(removed.accounts.isEmpty && removed.fetchedAt == .distantPast && removed.overview == nil)
        // A removed server leaves no password and no session behind
        let secrets = [EasyCLIProxyAPIClient.passwordKey(for: server.id), EasyCLIProxyAPIClient.sessionCookieKey(for: server.id)]
        for key in secrets { PoolBarKeychain.save("[]", account: key) }
        removed.removeServerSource(id: server.id)
        assert(secrets.allSatisfy { PoolBarKeychain.read(account: $0) == nil })
        assert(watch.watchSettingsChanged)
        await watch.refresh()
        assert((try? Data(contentsOf: url)) == original)
        let reloadedWatch = PoolBarStore(mode: .watch)
        assert(!reloadedWatch.watchSettingsChanged && reloadedWatch.accounts.isEmpty)
        await store.refresh(usagePeriod: .day)
        assert(store.sourceHealth[server.id]?.ok == false && store.accountUsage[account.id] == usage)
        // The refresh is new but the quotas are not
        let offline = try cli("status")
        assert((offline["accounts"] as? [[String: Any]])?.map { $0["quota_error"] as? Bool } == [true, true])
        let offlineText = try String(decoding: output(["status", "--cached"]), as: UTF8.self)
        assert(offlineText.components(separatedBy: "(not updated)").count == 3)
        await store.refresh(usagePeriod: .month)
        assert(store.runtimeUsagePeriod == .month && store.accountUsage.isEmpty && store.overview == nil)
        let saved = try JSONDecoder().decode(PoolBarRuntimeCache.self, from: Data(contentsOf: url))
        assert(saved.usagePeriod == .month && saved.accountUsage.isEmpty && saved.overview == nil)
        // A background completion in the original process must not undo the later refresh.
        assert(!cache.save(to: url, supplement: true))
        let afterLateWrite = try JSONDecoder().decode(PoolBarRuntimeCache.self, from: Data(contentsOf: url))
        assert(afterLateWrite == saved)
        assert(saved.save(to: url, supplement: true))

        // Without --cached, `health` checks the sources again when the cache is old
        let oldHealth = SourceHealth(sourceID: server.id, name: server.name, kind: server.kind, ok: true, summary: "", error: nil)
        let oldCache = PoolBarRuntimeCache(
            fetchedAt: Date().addingTimeInterval(-3_600), usagePeriodRaw: UsagePeriod.day.rawValue, accounts: [], quotas: [:], quotaErrors: [],
            accountUsage: [:], overview: nil, overviewIsLocalCLI: false, sourceHealth: [server.id: oldHealth], providerIncidents: [:]
        )
        let oldData = try encoder.encode(oldCache)
        assert(writeUserOnlyAtomically(oldData, to: url))
        let health = try cli("health", live: true)
        assert((health["sources"] as? [[String: Any]])?.first?["ok"] as? Bool == false)

        // `skill uninstall --agent` takes the skill from that agent only
        let skillHome = AgentSkillInstaller.defaultHome
        guard skillHome.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        else { fatalError("Expected an isolated home") }
        let skillCopy = AgentSkillInstaller.canonicalDirectory(home: skillHome)
        let skillLink = AgentSkillInstaller.linkLocation(for: AgentSkillInstaller.target(id: "claude")!, home: skillHome)
        for folder in [skillCopy, skillLink.deletingLastPathComponent()] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let ownSkill = "---\nname: poolbar\nmetadata:\n  author: PoolBar\n  version: \"2\"\n---\n"
        try (ownSkill + "edited").write(to: skillCopy.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: skillLink, withDestinationURL: skillCopy)
        _ = try output(["skill", "uninstall", "--agent", "claude"])
        assert(!fm.fileExists(atPath: skillLink.path) && fm.fileExists(atPath: skillCopy.path))
        // `skill install --agent` links that agent. Only `skill install` alone replaces the user's edits
        let shippedSkill = Bundle.main.resourceURL!.appendingPathComponent("skills/poolbar")
        let ownsShippedSkill = !fm.fileExists(atPath: shippedSkill.path)
        if ownsShippedSkill {
            try fm.createDirectory(at: shippedSkill, withIntermediateDirectories: true)
            try ownSkill.write(to: shippedSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        defer { if ownsShippedSkill { try? fm.removeItem(at: shippedSkill.deletingLastPathComponent()) } }
        for (arguments, edited) in [(["--agent", "claude"], true), (["--universal-only"], false)] {
            try (ownSkill.replacingOccurrences(of: "\"2\"", with: "\"99\"") + "edited").write(to: skillCopy.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            _ = try output(["skill", "install"] + arguments)
            assert(AgentSkillInstaller.skillText(in: skillCopy)?.hasSuffix("edited") == edited && fm.fileExists(atPath: skillLink.path), "\(arguments)")
        }

        var slow = server
        slow.baseURL = "https://poolbar.invalid"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlowUsageProtocol.self]
        let client = try EasyCLIProxyAPIClient(config: slow, sessionConfiguration: config)
        defer { client.invalidate() }
        let snapshot = try await client.fetchSnapshot(period: .day, includeQuotas: false, waitForUsage: true)
        assert(snapshot.accounts.first?.state == .quotaExceeded)
        assert(snapshot.overview?.totalTokens == overview.totalTokens && snapshot.usageByAccount[account.id] == usage)

        config.protocolClasses = [OldTrafficProtocol.self]
        let proxied = try EasyCLIProxyAPIClient(config: slow, sessionConfiguration: config)
        defer { proxied.invalidate() }
        let beforeProbe = try await proxied.fetchSnapshot(period: .day, includeQuotas: false)
        assert(beforeProbe.quotas.values.first?.windows.first?.remaining == 80 && beforeProbe.partialQuotaIDs.count == 1)
        let probe = try await proxied.fetchSnapshot(period: .day, includeQuotas: true)
        assert(probe.quotas.values.first?.windows.first?.remaining == 5 && probe.partialQuotaIDs.isEmpty)
        // The next tick reads the same old traffic headers, which must not roll the direct answer back
        let afterProbe = try await proxied.fetchSnapshot(period: .day, includeQuotas: false, since: probe.quotas.compactMapValues(\.readAt))
        assert(afterProbe.quotas.isEmpty)
        // One rate-limited account must not keep the accounts behind it from their direct answers
        OldTrafficProtocol.indexes = ["1", "2", "3"]
        OldTrafficProtocol.limited = "2"
        let limited = try EasyCLIProxyAPIClient(config: slow, sessionConfiguration: config)
        defer { limited.invalidate() }
        limited.claudeBackoff = 0
        _ = try await limited.fetchSnapshot(period: .day, includeQuotas: true)
        let secondRound = try await limited.fetchSnapshot(period: .day, includeQuotas: true)
        assert(secondRound.accounts.map { secondRound.quotas[$0.id]?.windows.first?.remaining } == [5, 80, 5])
        OldTrafficProtocol.indexes = ["1"]
        OldTrafficProtocol.provider = "xai"
        let xai = try await proxied.fetchSnapshot(period: .day, includeQuotas: true)
        assert(xai.quotas.values.first?.windows.map(\.label) == ["Weekly", "Monthly"])
        // An answer without limits is still an answer. The old numbers stay, but they must not look new
        OldTrafficProtocol.answer = "{}"
        let nothing = try await proxied.fetchSnapshot(period: .day, includeQuotas: true, since: xai.quotas.compactMapValues(\.readAt))
        assert(nothing.quotas.values.first?.windows.isEmpty == true && nothing.partialQuotaIDs.isEmpty && nothing.liveQuotasFetched)
        assert(nothing.quotas.values.first?.leavesOldLimits(of: xai.quotas.values.first) == true)
        assert(nothing.quotas.values.first?.leavesOldLimits(of: nil) == false && xai.quotas.values.first?.leavesOldLimits(of: xai.quotas.values.first) == false)
        OldTrafficProtocol.answer = nil
        // CLIProxyAPI puts the ChatGPT workspace and plan in `id_token`, and says itself when an account needs a new sign-in
        OldTrafficProtocol.provider = "codex"
        OldTrafficProtocol.fields = ["id_token": ["chatgpt_account_id": "workspace-1", "plan_type": "team"], "quota_plugin_id": "sample",
                                     "status": "error", "status_message": "unauthorized", "requires_sign_in": true]
        let codex = try await proxied.fetchSnapshot(period: .day, includeQuotas: true).accounts[0]
        assert(codex.accountID == "workspace-1" && codex.plan == "Team" && codex.state == .reauthRequired)
        assert(OldTrafficProtocol.header["ChatGPT-Account-Id"] == "workspace-1")
        // A server passes on what Codex says about a reset credit: HTTP 200 also means "no credit used"
        func reset(_ kind: QuotaResetKind) -> QuotaResetOption {
            QuotaResetOption(id: "", buttonTitle: "", shortTitle: "", detailText: "", remainingCount: 1, expiresAt: nil, kind: kind)
        }
        func assertNotUsed(_ request: () async throws -> String) async {
            do {
                let message = try await request()
                assertionFailure(message)
            } catch { assert(error is ResetCreditNotUsed, error.localizedDescription) }
        }
        OldTrafficProtocol.answer = #"{"code":"nothing_to_reset","windows_reset":0}"#
        await assertNotUsed { try await proxied.consumeQuotaReset(for: codex, option: reset(.codexCredit(creditID: "c")), requestID: "r") }
        // Before that, `poolbar reset` reads this account alone. A rate limit of another one does not matter, and an answer without limits is no answer
        OldTrafficProtocol.indexes = ["1", "2"]
        OldTrafficProtocol.limited = "1"
        OldTrafficProtocol.asked = []
        OldTrafficProtocol.answer = #"{"rate_limit":{"secondary_window":{"used_percent":99.5,"limit_window_seconds":604800,"reset_at":1830000000}}}"#
        let live = try await proxied.liveQuota(accountID: "cpa:fixture:2")
        assert(live.account.authIndex == "2" && live.quota.windows.map(\.remaining) == [0.5] && OldTrafficProtocol.asked == ["2"])
        OldTrafficProtocol.answer = "{}"
        let unlimited = try await proxied.liveQuota(accountID: "cpa:fixture:2").quota
        assert(unlimited.windows.isEmpty && unlimited.resetOptions.isEmpty)
        let gone = try? await proxied.liveQuota(accountID: "cpa:fixture:3")
        assert(gone == nil)
        (OldTrafficProtocol.indexes, OldTrafficProtocol.limited, OldTrafficProtocol.answer) = (["1"], "", nil)
        // A quota plugin answers for a provider that PoolBar cannot ask itself
        OldTrafficProtocol.provider = "sample"
        let plugin = try await proxied.fetchSnapshot(period: .day, includeQuotas: true)
        assert(plugin.quotas.values.first?.windows.map(\.remaining) == [40])

        config.protocolClasses = [CodexLBProtocol.self]
        let lbConfig = PoolServerSourceConfig(id: "lb", kind: .codexLB, name: "Test", baseURL: "https://poolbar.invalid")
        let lb = try CodexLBClient(config: lbConfig, sessionConfiguration: config)
        defer { lb.invalidate() }
        for (metrics, expected) in [(#""errorRate":0.25"#, [150, 50, 0]), (#""errorRate":0.25,"errorCount":50,"cancelledCount":20"#, [130, 50, 20])] {
            CodexLBProtocol.metrics = metrics
            let total = try await lb.fetchSnapshot(period: .day).overview
            assert(total.map { [$0.successCount, $0.failureCount, $0.canceledCount] } == expected)
        }
        // codex-lb looks for a credit before it asks Codex, and says so with HTTP 409
        for id in ["1", "2"] { await assertNotUsed { try await lb.consumeResetCredit(cachedAccount(id, .available), redeemRequestID: "r") } }
        CodexLBProtocol.accounts = #"[{"accountId":"1","status":"active"},{"accountId":"2","status":"active"}]"#
        let one = try await lb.fetchSnapshot(period: .day, creditsOnlyFor: "codexlb:lb:2")
        assert(one.quotas["codexlb:lb:2"]?.resetCredits == 3 && CodexLBProtocol.probed == ["2"])
        CodexLBProtocol.accounts = "[]"
        // Without a dashboard password there is nothing to sign in to, and Test must not ask for one
        for (role, expected) in [("", "(admin)"), (#","role":"guest""#, "(guest)")] {
            CodexLBProtocol.role = role
            let open = try await lb.testConnection()
            assert(open.summary.contains(expected))
        }
        // A new sign-in that the server refuses must not look complete, with or without a pasted callback
        let signIn = try await lb.startOAuth(account: account)
        assert(signIn.authURL.absoluteString == "https://example.com/device" && signIn.userCode == "AB-12")
        for callback in ["", "http://localhost:1455/auth/callback?code=a&state=b"] {
            do {
                try await lb.finishOAuth(signIn, callback: callback)
                assertionFailure("Refused sign-in accepted")
            } catch { assert(error.localizedDescription.contains("Another account")) }
        }

        // An address copied from the browser still has the page, query or fragment behind the server root
        config.protocolClasses = [GatewayProtocol.self]
        let prober = DirectProviderService(sessionConfiguration: config)
        for page in ["", "/dashboard", "/accounts/1?tab=usage", "/#/accounts"] {
            let found = await prober.probeServerURL("https://fixture.invalid/lb" + page)
            assert(found?.kind == .codexLB && found?.baseURL == "https://fixture.invalid/lb", page)
        }
        let unknown = await prober.probeServerURL("https://fixture.invalid/other/page")
        assert(unknown == nil)
        // Sub2API cannot be detected, so a server above its address is another one and must not get its key
        let probing = PoolBarStore(mode: .cli, directService: prober)
        for (chosen, expected) in [(.sub2api, nil), (.easyCLIProxyAPI, .codexLB)] as [(PoolSourceKind, PoolSourceKind?)] {
            let found = await probing.probeServer(rawURL: "https://fixture.invalid/lb/sub2api", kind: chosen)
            assert(found?.kind == expected, chosen.displayName)
        }

        // A rate-limited direct account is online and waits for the next 5-minute poll. A network failure is retried on the next tick.
        config.protocolClasses = [DirectFailureProtocol.self]
        let service = DirectProviderService(sessionConfiguration: config)
        let record = DirectAccountRecord(provider: .kimi, email: "a@example.com")
        service.saveTokens(DirectOAuthTokens(accessToken: "fixture"), for: record.id)
        defaults["poolbar.directAccounts.v1"] = try encoder.encode([record])
        UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        for (offline, expected) in [(false, 1), (true, 2)] {
            DirectFailureProtocol.offline = offline
            DirectFailureProtocol.requests = 0
            let direct = PoolBarStore(mode: .cli, directService: service)
            await direct.refresh()
            await direct.refresh()
            assert(direct.quotaErrors.count == 1 && DirectFailureProtocol.requests == expected)
            assert(direct.sourceHealth["direct"]?.ok == !offline)
        }
        try await directAccountStateTests(service: service, home: URL(fileURLWithPath: home))
        try await resetCommandTests(home: URL(fileURLWithPath: home))
        try await pauseResumeCommandTests(home: URL(fileURLWithPath: home))
        try await sharedCacheTests(cache: url)
        defaults["poolbar.directAccounts.v1"] = try encoder.encode([DirectAccountRecord]())
        UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)

        try await gatewayTests(home: home)
        let gatewayDay = try cli("--gateway-cache", "usage", "--days", "1")
        let reports = gatewayDay["gateway_reports"] as! [[String: Any]]
        assert(reports.count == 1 && reports[0]["kind"] as? String == "cc-switch")
        assert((reports[0]["total"] as? [String: Any])?["requests"] as? Int == 5)
        assert((reports[0]["rows"] as? [[String: Any]])?.count == 5)
        assert((gatewayDay["account_usage"] as? [[String: Any]])?.isEmpty == true)
        let gatewayWeek = try cli("--gateway-cache", "usage", "--days", "7")
        assert((gatewayWeek["gateway_reports"] as? [[String: Any]])?.isEmpty == true)
        print("Runtime cache and CLI tests passed")
    }

    /// `poolbar reset` uses one credit, only for a yes to what it showed, and only when the limit is at least 99 % used at this moment.
    @MainActor
    static func resetCommandTests(home: URL) async throws {
        typealias Provider = ResetCreditProtocol
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Provider.self]
        let service = DirectProviderService(sessionConfiguration: config)
        let claude = DirectAccountRecord(provider: .claude, email: "dev@example.com")
        let codex = DirectAccountRecord(provider: .codex, email: "Dev@example.com")
        for record in [claude, codex] { service.saveTokens(DirectOAuthTokens(accessToken: "fixture"), for: record.id) }
        func setAccounts(_ records: [DirectAccountRecord]) throws {
            var defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            defaults["poolbar.directAccounts.v1"] = try JSONEncoder().encode(records)
            UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        }
        defer { try? setAccounts([]) }

        /// The exit code, the JSON answer, and how many requests asked for a credit.
        func reset(_ arguments: String...) async throws -> (code: Int32, json: [String: Any], requests: Int) {
            let before = Provider.requests.count
            let file = home.appendingPathComponent("reset-output")
            fflush(stdout)
            let screen = [dup(STDOUT_FILENO), dup(STDERR_FILENO)]
            let output = open(file.path, O_CREAT | O_TRUNC | O_WRONLY, 0o600), errors = open("/dev/null", O_WRONLY)
            dup2(output, STDOUT_FILENO)
            dup2(errors, STDERR_FILENO)
            let code = await PoolBarCLI.run(arguments: ["poolbar", "reset", "--json"] + arguments, store: PoolBarStore(mode: .cli, directService: service))
            fflush(stdout)
            dup2(screen[0], STDOUT_FILENO)
            dup2(screen[1], STDERR_FILENO)
            for descriptor in screen + [output, errors] { close(descriptor) }
            let json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any] ?? [:]
            assert(json.isEmpty == (code == 2), "\(arguments)")
            return (code, json, Provider.requests.count - before)
        }
        func assertRefused(_ answer: (code: Int32, json: [String: Any], requests: Int), _ reason: String, line: UInt = #line) {
            let message = answer.json["message"] as? String ?? ""
            assert(answer.code == 1 && answer.requests == 0 && answer.json["result"] as? String == "refused" && message.contains(reason), message, line: line)
        }
        let requestLog = home.appendingPathComponent("Library/Application Support/PoolBar/reset-requests")
        func anHourLater() throws {
            for file in try FileManager.default.contentsOfDirectory(at: requestLog, includingPropertiesForKeys: nil) {
                try "\(Date().timeIntervalSince1970 - 3_601)".write(to: file, atomically: false, encoding: .utf8)
            }
        }
        let codexID = "direct:\(codex.id)", claudeID = "direct:\(claude.id)"
        try setAccounts([claude, codex])

        // A full 5h limit is no reason, and 98.9 % is not 99 %
        Provider.used = ["5h": 100, "Weekly": 98.9, "Fable / Mythos": 100]
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "Weekly is 98.9% used")
        assertRefused(try await reset("--account", claudeID, "--credit", "full", "--yes"), "Weekly is 98.9% used")
        // The menu shows a limit without a number as full when Codex says that a limit is reached. Here only a number counts
        Provider.used = ["5h": 100]
        Provider.limitReached = true
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "how much")
        Provider.limitReached = false
        Provider.used = ["5h": 3, "Weekly": 99, "Fable / Mythos": 40]
        // codex-lb keeps the last numbers when it cannot ask Codex, also after the limit has reset by itself
        let weekEnd = Provider.weekEnd
        for (end, reason) in [(Int(Date().timeIntervalSince1970) - 60, "has reset by itself"), (nil, "when Weekly resets")] {
            Provider.weekEnd = end
            assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), reason)
        }
        Provider.weekEnd = weekEnd

        // At 99 % it only shows what would happen, and it asks only the provider of this account
        Provider.paths = []
        let preview = try await reset("--account", "dev@example.com", "--provider", "codex")
        assert(preview.code == 0 && preview.requests == 0 && preview.json["result"] as? String == "preview")
        assert((preview.json["message"] as? String)?.contains("poolbar reset --account \(codexID) --credit quota --yes") == true)
        assert((preview.json["reset_option"] as? [String: Any])?["remaining_count"] as? Int == 2 && (preview.json["limit"] as? [String: Any])?["label"] as? String == "Weekly")
        assert(Provider.paths == ["/backend-api/wham/usage", "/backend-api/wham/rate-limit-reset-credits"])
        // A yes counts only for the account and the credit that were shown
        assertRefused(try await reset("--account", codexID, "--yes"), "--credit")
        assertRefused(try await reset("--account", "dev@example.com", "--provider", "codex", "--credit", "quota", "--yes"), "--credit")
        let spent = try await reset("--account", codexID, "--credit", "quota", "--yes")
        assert(spent.code == 0 && spent.requests == 1 && spent.json["result"] as? String == "used")
        assert(spent.json["message"] as? String == "Reset 2 quota windows." && (spent.json["account"] as? [String: Any])?["id"] as? String == codexID)
        assert(Provider.requests.last?.credit == "credit-1" && Provider.requests.last.flatMap { UUID(uuidString: $0.id) } != nil)
        // The numbers from before the request must not look like the result
        assert(spent.json["reset_option"] == nil && spent.json["limit"] == nil)
        // The provider can show old numbers for a while, so the same account waits an hour
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "once an hour")
        assertRefused(try await reset("--account", codexID), "once an hour")

        // The same address at two providers, and two kinds of credit: never pick one
        assertRefused(try await reset("--account", "dev@example.com"), claudeID)
        assertRefused(try await reset("--account", claudeID), "full, fable")
        assertRefused(try await reset("--account", claudeID, "--credit", "weekly", "--yes"), "full, fable")
        assertRefused(try await reset("--account", claudeID, "--credit", "fable", "--yes"), "Fable / Mythos is 40% used")
        assertRefused(try await reset("--account", "nobody@example.com"), "nobody@example.com")
        let full = try await reset("--account", claudeID, "--credit", "full", "--yes")
        assert(full.code == 0 && full.requests == 1 && full.json["result"] as? String == "used" && Provider.requests.last?.credit == "grant-full")

        // A refusal by the provider uses no credit. After any other answer nobody knows, and a second request could use a second credit
        for (code, status, result) in [("nothing_to_reset", 200, "not_used"), ("already_redeemed", 200, "not_used"), ("reset", 429, "not_used"),
                                       ("something_new", 200, "unknown"), ("reset", 500, "unknown")] {
            try anHourLater()
            (Provider.code, Provider.consumeStatus) = (code, status)
            let answer = try await reset("--account", codexID, "--credit", "quota", "--yes")
            assert(answer.code == 1 && answer.requests == 1 && answer.json["result"] as? String == result, "\(code) \(status)")
            let next = try await reset("--account", codexID)
            assert(next.code == (result == "not_used" ? 0 : 1), "\(code) \(status)")
        }
        (Provider.code, Provider.consumeStatus) = ("reset", 200)
        try anHourLater()

        // Another run waits for its answer right now, or the time of the request cannot be written down
        let log = requestLog.appendingPathComponent(shortSHA256Hex(codexID, length: 32))
        let busy = open(log.path, O_RDWR | O_EXLOCK)
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "Another")
        close(busy)
        try FileManager.default.removeItem(at: log)
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: false)
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "write")
        try FileManager.default.removeItem(at: log)

        // Without an answer from the provider, the numbers in the cache do not count
        Provider.credits = nil
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "nothing about reset credits")
        Provider.credits = []
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "no reset credit")
        Provider.credits = ["credit-1", "credit-2"]
        Provider.status = 401
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "HTTP 401")
        Provider.status = 200
        Provider.offline = true
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "could not read")
        Provider.offline = false

        // The menu hides an account that a server has too. By name, that is still not one account
        var defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let servers = defaults["poolbar.serverSources.v1"]
        let server = PoolServerSourceConfig(id: "lb", kind: .codexLB, name: "Team LB", baseURL: "http://127.0.0.1:9")
        defaults["poolbar.serverSources.v1"] = try JSONEncoder().encode([server])
        UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        let shared = PoolAccount(
            id: "codexlb:lb:1", sourceID: server.id, sourceKind: .codexLB, sourceName: server.name, rawAccountID: "1", authIndex: nil, accountID: nil,
            providerKind: .codex, displayName: "dev@example.com", detailSubtitle: "", note: nil, disabled: false, requiresLogin: false, inCooldown: false,
            cooldownCount: 0, state: .available, plan: nil, priority: nil, routingPolicy: nil, securityWorkAuthorized: false, limitWarmupEnabled: nil,
            quotaPlugin: nil, runtimeRequests: nil, capabilities: PoolAccountCapabilities()
        )
        let health = SourceHealth(sourceID: server.id, name: server.name, kind: server.kind, ok: true, summary: "", error: nil)
        let cache = PoolBarRuntimeCache(
            fetchedAt: Date(), usagePeriodRaw: UsagePeriod.day.rawValue, accounts: [shared], quotas: [:], quotaErrors: [], accountUsage: [:],
            overview: nil, overviewIsLocalCLI: false, sourceHealth: [server.id: health], providerIncidents: [:]
        )
        let cacheFile = home.appendingPathComponent("Library/Application Support/PoolBar/runtime-cache.json")
        let cacheData = try JSONEncoder().encode(cache)
        assert(writeUserOnlyAtomically(cacheData, to: cacheFile))
        assert(PoolBarStore(mode: .cli, directService: service).visibleAccounts.map(\.id).sorted() == ["codexlb:lb:1", claudeID])
        assertRefused(try await reset("--account", "dev@example.com", "--provider", "codex"), codexID)
        // A server that does not answer refuses too
        assertRefused(try await reset("--account", shared.id, "--credit", "quota", "--yes"), "could not read")
        defaults["poolbar.serverSources.v1"] = servers
        UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)

        var paused = codex
        paused.disabled = true
        try setAccounts([claude, paused])
        assertRefused(try await reset("--account", codexID, "--credit", "quota", "--yes"), "paused")
        try setAccounts([claude, codex])

        for arguments in [["--yes"], ["--account", codexID, "--cached"], ["--account", codexID, "--yes", "status"]] {
            let before = Provider.requests.count
            let screen = dup(STDERR_FILENO), errors = open("/dev/null", O_WRONLY)
            dup2(errors, STDERR_FILENO)
            let code = await PoolBarCLI.run(arguments: ["poolbar", "reset"] + arguments, store: PoolBarStore(mode: .cli, directService: service))
            dup2(screen, STDERR_FILENO)
            close(screen)
            close(errors)
            assert(code == 2 && Provider.requests.count == before, "\(arguments)")
        }

        // In the app, Retry asks for the same credit again, also when it is no longer in the list. Another one would be a second credit
        let store = PoolBarStore(mode: .cli, directService: service)
        await store.refresh(forceQuotas: true)
        let account = store.accounts.first { $0.id == codexID }!, option = store.quotas[codexID]!.resetOptions[0]
        Provider.consumeStatus = 500
        _ = try? await store.consumeQuotaReset(account, option: option, requestID: "same")
        (Provider.code, Provider.consumeStatus, Provider.credits) = ("already_redeemed", 200, ["credit-2"])
        do {
            let message = try await store.consumeQuotaReset(account, option: option, requestID: "same")
            assertionFailure(message)
        } catch { assert((error as? ResetCreditNotUsed)?.alreadyUsed == true) }
        assert(Provider.requests.suffix(2).allSatisfy { $0.id == "same" && $0.credit == "credit-1" })
        // The menu offered this credit from old numbers, so they are read again
        assert(store.quotas[codexID]?.resetCredits == 1)
        // The button stays off until the new numbers are there. The old ones still offer the used credit
        (Provider.code, Provider.holdsNext) = ("reset", true)
        let next = store.quotas[codexID]!.resetOptions[0]
        let use = Task { try await store.consumeQuotaReset(account, option: next, requestID: "next") }
        while Provider.holdsNext { try await Task.sleep(for: .milliseconds(5)) }
        assert(Provider.requests.last?.id == "next" && store.mutatingAccounts[codexID] == .resetCredit)
        Provider.held = false
        _ = try await use.value
        assert(store.mutatingAccounts[codexID] == nil)
        print("Reset command tests passed")
    }

    /// `poolbar pause` and `poolbar resume` set one state, preview without --yes, read live state, and verify on the server.
    @MainActor
    static func pauseResumeCommandTests(home: URL) async throws {
        typealias Provider = PauseResumeProtocol
        let fm = FileManager.default
        let lbID = "lb-test"
        let server = PoolServerSourceConfig(id: lbID, kind: .codexLB, name: "Team LB", baseURL: "https://poolbar.invalid")
        let claudeServer = PoolServerSourceConfig(id: "cpa-test", kind: .easyCLIProxyAPI, name: "CLIProxyAPI", baseURL: "https://poolbar.invalid")
        let savedDefaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let cacheFile = home.appendingPathComponent("Library/Application Support/PoolBar/runtime-cache.json")
        let savedCache = try? Data(contentsOf: cacheFile)
        let secret = "fixture-password-never-print"
        defer {
            UserDefaults.standard.setVolatileDomain(savedDefaults, forName: UserDefaults.argumentDomain)
            if let savedCache { assert(writeUserOnlyAtomically(savedCache, to: cacheFile)) }
            else { try? fm.removeItem(at: cacheFile) }
            PoolBarKeychain.delete(account: CodexLBClient.passwordKey(for: server.id))
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Provider.self]
        let service = DirectProviderService(sessionConfiguration: config)
        assert(PoolBarKeychain.save(secret, account: CodexLBClient.passwordKey(for: server.id)))

        let pausedID = "codexlb:\(lbID):p1"
        let activeID = "codexlb:\(lbID):a1"
        let sharedID = "codexlb:\(lbID):shared"
        let claudeID = "cpa:cpa-test:claude-shared"

        func cached(_ id: String, raw: String, provider: ProviderKind, name: String, sourceKind: PoolSourceKind,
                    sourceID: String, sourceName: String, disabled: Bool, state: PoolAccountState) -> PoolAccount {
            PoolAccount(
                id: id, sourceID: sourceID, sourceKind: sourceKind, sourceName: sourceName, rawAccountID: raw,
                authIndex: nil, accountID: nil, providerKind: provider, displayName: name, detailSubtitle: "",
                note: nil, disabled: disabled, requiresLogin: false, inCooldown: false, cooldownCount: 0,
                state: state, plan: nil, priority: nil, routingPolicy: nil, securityWorkAuthorized: false,
                limitWarmupEnabled: nil, quotaPlugin: nil, runtimeRequests: nil, capabilities: PoolAccountCapabilities()
            )
        }
        func writeCache() throws {
            let accounts = [
                cached(pausedID, raw: "p1", provider: .codex, name: "paused@example.com", sourceKind: .codexLB,
                       sourceID: lbID, sourceName: server.name, disabled: true, state: .paused),
                // The cache says paused, while the server says active: the command must read the server.
                cached(activeID, raw: "a1", provider: .codex, name: "active@example.com", sourceKind: .codexLB,
                       sourceID: lbID, sourceName: server.name, disabled: true, state: .paused),
                cached(sharedID, raw: "shared", provider: .codex, name: "shared@example.com", sourceKind: .codexLB,
                       sourceID: lbID, sourceName: server.name, disabled: true, state: .paused),
                cached(claudeID, raw: "claude-shared", provider: .claude, name: "shared@example.com", sourceKind: .easyCLIProxyAPI,
                       sourceID: claudeServer.id, sourceName: claudeServer.name, disabled: false, state: .available),
            ]
            let cache = PoolBarRuntimeCache(
                fetchedAt: Date(), usagePeriodRaw: UsagePeriod.week.rawValue, accounts: accounts, quotas: [:],
                quotaErrors: [], accountUsage: [:], overview: nil, overviewIsLocalCLI: false,
                sourceHealth: [:], providerIncidents: [:]
            )
            try fm.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cache)
            assert(writeUserOnlyAtomically(data, to: cacheFile))
        }
        var defaults = savedDefaults
        defaults["poolbar.serverSources.v1"] = try JSONEncoder().encode([server, claudeServer])
        defaults["poolbar.directAccounts.v1"] = try JSONEncoder().encode([DirectAccountRecord]())
        UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        try writeCache()

        func setFixture(role: String = "admin", mutationStatus: Int = 200, ignoreMutation: Bool = false,
                        failOverviewAfterMutation: Bool = false) {
            Provider.accounts = [
                .init(id: "p1", email: "paused@example.com", status: "paused"),
                .init(id: "a1", email: "active@example.com", status: "active"),
                .init(id: "shared", email: "shared@example.com", status: "paused"),
            ]
            Provider.role = role
            Provider.mutationStatus = mutationStatus
            Provider.ignoreMutation = ignoreMutation
            Provider.failOverviewAfterMutation = failOverviewAfterMutation
            Provider.calls = []
            Provider.mutated = false
        }

        struct Output {
            let code: Int32
            let stdout: String
            let stderr: String
            let json: [String: Any]?
        }
        var counter = 0
        func run(_ command: String, _ arguments: [String] = []) async -> Output {
            counter += 1
            let outURL = home.appendingPathComponent("pause-out-\(counter)")
            let errURL = home.appendingPathComponent("pause-err-\(counter)")
            fm.createFile(atPath: outURL.path, contents: nil)
            fm.createFile(atPath: errURL.path, contents: nil)
            let outFD = open(outURL.path, O_WRONLY | O_TRUNC), errFD = open(errURL.path, O_WRONLY | O_TRUNC)
            fflush(stdout); fflush(stderr)
            let savedOut = dup(STDOUT_FILENO), savedErr = dup(STDERR_FILENO)
            dup2(outFD, STDOUT_FILENO); dup2(errFD, STDERR_FILENO)
            let store = PoolBarStore(mode: .cli, directService: service, serverSession: { config })
            let code = await PoolBarCLI.run(arguments: ["poolbar", command] + arguments, store: store)
            fflush(stdout); fflush(stderr)
            dup2(savedOut, STDOUT_FILENO); dup2(savedErr, STDERR_FILENO)
            for fd in [outFD, errFD, savedOut, savedErr] { close(fd) }
            let stdout = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
            let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            assert(!stdout.contains(secret) && !stderr.contains(secret), "secret printed")
            return Output(code: code, stdout: stdout, stderr: stderr,
                          json: (try? JSONSerialization.jsonObject(with: Data(stdout.utf8))) as? [String: Any])
        }
        func postCount() -> Int { Provider.calls.filter { $0.method == "POST" }.count }
        func overviewCount() -> Int { Provider.calls.filter { $0.path == "/api/dashboard/overview" }.count }
        func jsonMessage(_ answer: Output) -> String { answer.json?["message"] as? String ?? "" }

        setFixture()
        // Preview by id: reads the live state, sends no change, and shows the command.
        var answer = await run("resume", ["--account", pausedID, "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "preview")
        assert(answer.json?["action"] as? String == "resume" && answer.json?["paused"] as? Bool == false)
        assert(answer.json?["was_paused"] as? Bool == true && answer.json?["verified"] == nil)
        assert(jsonMessage(answer).contains("poolbar resume --account \(pausedID) --yes"))
        assert((answer.json?["account"] as? [String: Any])?["id"] as? String == pausedID)
        assert(Provider.accounts.first { $0.id == "p1" }?.status == "paused" && postCount() == 0 && overviewCount() == 1)

        // Preview by a unique name, in text, shows the change and the command; nothing is sent.
        Provider.calls = []
        answer = await run("resume", ["--account", "paused@example.com", "--provider", "codex"])
        assert(answer.code == 0 && answer.json == nil)
        assert(answer.stdout.contains("paused → active (resume)") && answer.stdout.contains("Nothing was changed"))
        assert(answer.stdout.contains("poolbar resume --account \(pausedID) --yes") && postCount() == 0)

        // The live answer decides, not the cache: a1 is active on the server while the cache says paused.
        Provider.calls = []
        answer = await run("resume", ["--account", "active@example.com", "--provider", "codex", "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "unchanged")
        assert(answer.json?["was_paused"] as? Bool == false && postCount() == 0 && overviewCount() == 1)

        // Pause preview is the other direction, and sends nothing.
        Provider.calls = []
        answer = await run("pause", ["--account", activeID, "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "preview")
        assert(answer.json?["paused"] as? Bool == true && answer.json?["was_paused"] as? Bool == false)
        assert(jsonMessage(answer).contains("poolbar pause --account \(activeID) --yes") && postCount() == 0)

        // The same name at codex-lb and Claude never picks one; --provider narrows it.
        Provider.calls = []
        answer = await run("resume", ["--account", "shared@example.com", "--json"])
        assert(answer.code == 1 && answer.json?["result"] as? String == "refused")
        assert(jsonMessage(answer).contains("Several accounts") && jsonMessage(answer).contains(sharedID) && jsonMessage(answer).contains(claudeID))
        assert(Provider.calls.isEmpty)
        answer = await run("resume", ["--account", "shared@example.com", "--provider", "codex", "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "preview" && postCount() == 0)
        Provider.calls = []
        answer = await run("resume", ["--account", "shared@example.com", "--provider", "claude", "--json"])
        assert(answer.code == 1 && answer.json?["result"] as? String == "refused")
        assert(jsonMessage(answer).contains("only codex-lb") && Provider.calls.isEmpty)
        answer = await run("pause", ["--account", claudeID, "--json"])
        assert(answer.code == 1 && jsonMessage(answer).contains("only codex-lb"))
        answer = await run("resume", ["--account", "nobody@example.com", "--json"])
        assert(answer.code == 1 && jsonMessage(answer).contains("No account"))

        // A yes changes the state once, reads it again, and succeeds only when the server shows the wanted state.
        setFixture()
        answer = await run("pause", ["--account", activeID, "--yes", "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "changed")
        assert(answer.json?["verified"] as? Bool == true && answer.json?["was_paused"] as? Bool == false && answer.json?["paused"] as? Bool == true)
        assert(Provider.accounts.first { $0.id == "a1" }?.status == "paused")
        assert(Provider.calls.filter { $0.method == "POST" }.map(\.path) == ["/api/accounts/a1/pause"] && overviewCount() == 2)

        // Already in the state: success with no request, also with --yes.
        Provider.calls = []
        answer = await run("pause", ["--account", activeID, "--yes", "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "unchanged" && postCount() == 0 && overviewCount() == 1)

        Provider.calls = []
        answer = await run("resume", ["--account", activeID, "--yes", "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "changed" && answer.json?["verified"] as? Bool == true)
        assert(Provider.accounts.first { $0.id == "a1" }?.status == "active")
        assert(Provider.calls.filter { $0.method == "POST" }.map(\.path) == ["/api/accounts/a1/reactivate"] && overviewCount() == 2)
        Provider.calls = []
        answer = await run("resume", ["--account", activeID, "--yes", "--json"])
        assert(answer.code == 0 && answer.json?["result"] as? String == "unchanged" && postCount() == 0)

        // Text output also shows the verified change.
        setFixture()
        answer = await run("pause", ["--account", "active@example.com", "--provider", "codex", "--yes"])
        assert(answer.code == 0 && answer.json == nil)
        assert(answer.stdout.contains("active → paused (pause)") && answer.stdout.contains("Paused active@example.com. The server now shows it paused."))

        // A guest can read the account, but cannot change it.
        setFixture(role: "guest")
        answer = await run("pause", ["--account", activeID, "--yes", "--json"])
        assert(answer.code == 1 && answer.json?["result"] as? String == "refused" && jsonMessage(answer).contains("guest") && postCount() == 0)

        // A POST failure is a failure; so is a server that does not show the wanted state after the request.
        setFixture(mutationStatus: 500)
        answer = await run("resume", ["--account", pausedID, "--yes", "--json"])
        assert(answer.code == 1 && answer.json?["result"] as? String == "failed" && jsonMessage(answer).contains("HTTP 500"))
        assert(Provider.accounts.first { $0.id == "p1" }?.status == "paused" && postCount() == 1)
        setFixture(ignoreMutation: true)
        answer = await run("resume", ["--account", pausedID, "--yes", "--json"])
        assert(answer.code == 1 && answer.json?["result"] as? String == "unverified" && answer.json?["verified"] as? Bool == false)
        assert(jsonMessage(answer).contains("still shows it paused") && Provider.accounts.first { $0.id == "p1" }?.status == "paused" && postCount() == 1)

        // If the account cannot be read again after the request, the command does not claim success.
        setFixture(failOverviewAfterMutation: true)
        answer = await run("resume", ["--account", pausedID, "--yes", "--json"])
        assert(answer.code == 1 && answer.json?["result"] as? String == "unverified" && answer.json?["verified"] as? Bool == false)
        assert(jsonMessage(answer).contains("could not read") && Provider.accounts.first { $0.id == "p1" }?.status == "active" && postCount() == 1)

        // Wrong arguments exit with 2 before touching anything.
        for (command, arguments) in [("pause", []), ("resume", ["--account", "x", "--cached"]), ("pause", ["--account", "x", "--credit", "quota"])] {
            Provider.calls = []
            let invalid = await run(command, arguments)
            assert(invalid.code == 2 && invalid.json == nil && !invalid.stderr.isEmpty && Provider.calls.isEmpty, "\(command) \(arguments)")
        }
        print("Pause and resume command tests passed")
    }

    /// The app and each command are processes of their own, and they share one cache file.
    @MainActor
    static func sharedCacheTests(cache url: URL) async throws {
        func set(_ servers: [PoolServerSourceConfig], _ records: [DirectAccountRecord]) throws {
            var defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            defaults["poolbar.serverSources.v1"] = try JSONEncoder().encode(servers)
            defaults["poolbar.directAccounts.v1"] = try JSONEncoder().encode(records)
            UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        }
        defer { try? set([], []) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetCreditProtocol.self]
        let service = DirectProviderService(sessionConfiguration: config)
        func process() -> PoolBarStore { PoolBarStore(mode: .cli, directService: service, serverSession: { config }) }
        func left(_ store: PoolBarStore, _ id: String, _ label: String) -> Double? { store.quotas[id]?.windows.first { $0.label == label }?.remaining }

        // A command asks for the limits. The next tick of the app asks nothing, and must not write its older answer over the new one
        let record = DirectAccountRecord(provider: .codex, email: "dev@example.com")
        service.saveTokens(DirectOAuthTokens(accessToken: "fixture"), for: record.id)
        try set([], [record])
        let direct = "direct:\(record.id)"
        ResetCreditProtocol.used = ["5h": 3, "Weekly": 50]
        let app = process()
        await app.refresh(forceQuotas: true)
        ResetCreditProtocol.used["Weekly"] = 10
        await process().refresh(forceQuotas: true)
        await app.refresh()
        assert(left(app, direct, "Weekly") == 90 && left(process(), direct, "Weekly") == 90)
        // The same when the command asks while the app still waits for its own answer
        ResetCreditProtocol.used["Weekly"] = 100
        ResetCreditProtocol.holdsNext = true
        let early = Task { await app.refresh(forceQuotas: true) }
        while ResetCreditProtocol.holdsNext { try await Task.sleep(for: .milliseconds(5)) }
        ResetCreditProtocol.used["Weekly"] = 0
        await process().refresh(forceQuotas: true)
        ResetCreditProtocol.held = false
        await early.value
        assert(left(app, direct, "Weekly") == 100 && left(process(), direct, "Weekly") == 100)
        // A clock that was wrong left a time in the future. That must not stop the next answers
        let saved = try JSONDecoder().decode(PoolBarRuntimeCache.self, from: Data(contentsOf: url))
        var future = saved.quotas
        future[direct]!.readAt = Date().addingTimeInterval(86_400)
        func write(_ accounts: [PoolAccount], quotas: [String: AccountQuota], usage: [String: AccountUsage] = [:], overview: UsageOverview? = nil, at time: Date = Date()) throws {
            let cache = PoolBarRuntimeCache(
                fetchedAt: time, usagePeriodRaw: UsagePeriod.day.rawValue, accounts: accounts, quotas: quotas, quotaErrors: [], accountUsage: usage,
                overview: overview, overviewIsLocalCLI: false, sourceHealth: [:], providerIncidents: [:]
            )
            let data = try JSONEncoder().encode(cache)
            assert(writeUserOnlyAtomically(data, to: url))
        }
        try write(saved.accounts, quotas: future)
        ResetCreditProtocol.used["Weekly"] = 70
        await app.refresh(forceQuotas: true)
        assert(left(app, direct, "Weekly") == 30 && left(process(), direct, "Weekly") == 30)

        // On EasyCLIProxyAPI, traffic between the two answers is older than the second one, also on the ticks after that
        let server = PoolServerSourceConfig(id: "fixture", kind: .easyCLIProxyAPI, name: "Test", baseURL: "https://poolbar.invalid")
        let proxied = "cpa:fixture:1"
        config.protocolClasses = [OldTrafficProtocol.self]
        (OldTrafficProtocol.provider, OldTrafficProtocol.fields) = ("claude", [:])
        try set([server], [])
        let menu = process()
        await menu.refresh(forceQuotas: true)
        assert(left(menu, proxied, "5h") == 5)
        OldTrafficProtocol.observedAt = Date()
        OldTrafficProtocol.answer = #"{"five_hour":{"utilization":60}}"#
        await process().refresh(forceQuotas: true)
        for _ in 1...2 {
            await menu.refresh()
            assert(left(menu, proxied, "5h") == 40 && left(process(), proxied, "5h") == 40)
        }
        try write(menu.accounts, quotas: menu.quotas.mapValues { quota in
            var quota = quota
            quota.readAt = Date().addingTimeInterval(86_400)
            return quota
        })
        OldTrafficProtocol.answer = #"{"five_hour":{"utilization":65}}"#
        await menu.refresh(forceQuotas: true)
        assert(left(menu, proxied, "5h") == 35)
        OldTrafficProtocol.observedAt = Date()
        await menu.refresh()
        assert(left(menu, proxied, "5h") == 80)
        OldTrafficProtocol.answer = nil

        // The server counts for some seconds. Until then the totals of the last refresh stay, with their time
        config.protocolClasses = [SlowUsageProtocol.self]
        let hourAgo = Date().addingTimeInterval(-3_600)
        let totals = UsageOverview(totalRequests: 2, successCount: 2, failureCount: 0, canceledCount: 0, totalTokens: 20, estimatedCost: nil, pricedRequests: nil, timeline: [])
        let usage = AccountUsage(requests: 2, failures: 0, tokens: 20)
        try write(menu.accounts, quotas: [:], usage: [proxied: usage], overview: totals, at: hourAgo)
        SlowUsageProtocol.counting = true
        let waiting = process()
        let refresh = Task { await waiting.refresh(usagePeriod: .day) }
        while waiting.fetchedAt.timeIntervalSince(hourAgo) < 1 { try await Task.sleep(for: .milliseconds(20)) }
        assert(waiting.overview == totals && waiting.accountUsage[proxied] == usage)
        assert(abs(waiting.usageFetchedAt.timeIntervalSince(hourAgo)) < 1 && abs(process().usageFetchedAt.timeIntervalSince(hourAgo)) < 1)
        SlowUsageProtocol.counting = false
        await refresh.value
        while waiting.usageFetchedAt != waiting.fetchedAt { try await Task.sleep(for: .milliseconds(20)) }
        assert(waiting.overview?.totalTokens == 50301 && waiting.accountUsage[proxied]?.tokens == 50301)
        print("Shared cache tests passed")
    }

    @MainActor
    static func directAccountStateTests(service: DirectProviderService, home: URL) async throws {
        DirectFailureProtocol.offline = false
        func jwt(_ claims: [String: Any]) -> String { "h.\(base64URLEncode(try! JSONSerialization.data(withJSONObject: claims))).s" }
        func setAccounts(_ records: [DirectAccountRecord]) {
            var defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            defaults["poolbar.directAccounts.v1"] = try! JSONEncoder().encode(records)
            UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        }
        func open(_ records: [DirectAccountRecord]) -> PoolBarStore {
            setAccounts(records)
            return PoolBarStore(mode: .cli, directService: service)
        }
        defer { setAccounts([]) }
        let past = Date().addingTimeInterval(-60)

        // The provider rejects the account's own session: say so, also from the cache, until the next sign-in
        DirectFailureProtocol.status = 400
        let own = DirectAccountRecord(provider: .kimi, email: "own@example.com")
        service.saveTokens(DirectOAuthTokens(accessToken: "old", refreshToken: "rejected", expiresAt: past), for: own.id)
        let store = open([own])
        assert(store.accounts.first?.state == .available)
        DirectFailureProtocol.requests = 0
        await store.refresh()
        await store.refresh()
        assert(store.accounts.first?.state == .reauthRequired && store.accounts.first?.requiresLogin == true)
        assert(DirectFailureProtocol.requests == 1)
        // The provider answered, so the source is not offline
        assert(store.sourceHealth["direct"]?.ok == true && store.sourceHealth["direct"]?.error != nil)
        // A refresh token works once, so give up late: a reply that nobody reads signs the account out
        assert(DirectFailureProtocol.timeout == 25)
        assert(open([own]).accounts.first?.state == .reauthRequired)
        DirectFailureProtocol.status = 429
        await store.refresh(forceQuotas: true)
        assert(store.accounts.first?.state == .reauthRequired)
        store.upsertDirectAccount(DirectAccountRecord(provider: .kimi, email: "own@example.com"), tokens: DirectOAuthTokens(accessToken: "new"), triggerRefresh: false)
        await store.refresh(forceQuotas: true)
        assert(store.accounts.first?.state == .available)
        // So does an import from the local tool, but only then: a working sign-in of PoolBar stays
        let imports = DirectAccountRecord(provider: .kimi, email: "own@example.com", note: "Imported from Kimi CLI", importSource: "kimi-cli")
        store.upsertDirectAccount(imports, tokens: DirectOAuthTokens(accessToken: "tool"), triggerRefresh: false)
        assert(service.loadTokens(for: own.id)?.accessToken == "new" && store.directAccounts[0].importSource == nil)
        DirectFailureProtocol.status = 401
        await store.refresh(forceQuotas: true)
        store.upsertDirectAccount(imports, tokens: DirectOAuthTokens(accessToken: "tool"), triggerRefresh: false)
        assert(service.loadTokens(for: own.id)?.accessToken == "tool" && store.directAccounts[0].importSource == "kimi-cli")
        DirectFailureProtocol.status = 429
        await store.refresh(forceQuotas: true)
        assert(store.accounts.first?.state == .available)
        // A server problem says nothing about the session
        DirectFailureProtocol.status = 500
        await store.refresh(forceQuotas: true)
        assert(store.accounts.first?.state == .available && store.quotaErrors.count == 1)
        // Neither does a page that blocks the renewal on its way
        DirectFailureProtocol.status = 403
        let blocked = DirectAccountRecord(provider: .kimi, email: "blocked@example.com")
        service.saveTokens(DirectOAuthTokens(accessToken: "old", refreshToken: "kept", expiresAt: past), for: blocked.id)
        let behindProxy = open([blocked])
        await behindProxy.refresh()
        assert(behindProxy.accounts.first?.state == .available)
        // A renewal uses the refresh token up. Without a place for the new one the account would be signed out, so it has to wait
        DirectFailureProtocol.status = 200
        DirectFailureProtocol.body = #"{"access_token":"renewed","refresh_token":"next"}"#
        DirectFailureProtocol.requests = 0
        let storeFolder = PoolBarKeychain.storeURL.deletingLastPathComponent().path
        chflags(storeFolder, UInt32(UF_IMMUTABLE))
        let unsaved = try? await service.validTokens(for: blocked)
        chflags(storeFolder, 0)
        assert(unsaved == nil && DirectFailureProtocol.requests == 0 && service.loadTokens(for: blocked.id)?.refreshToken == "kept")
        // An account that is removed during the renewal leaves no tokens behind
        DirectFailureProtocol.meanwhile = { service.deleteTokens(for: blocked.id) }
        _ = try? await service.validTokens(for: blocked)
        DirectFailureProtocol.meanwhile = {}
        assert(DirectFailureProtocol.requests == 1 && service.loadTokens(for: blocked.id) == nil)
        DirectFailureProtocol.body = ""
        // A Z.ai key works at one of two addresses, so a "no" from one only counts when the other is up
        DirectFailureProtocol.status = 401
        let zai = DirectAccountRecord(provider: .zcode, email: "zai@example.com")
        service.saveTokens(DirectOAuthTokens(accessToken: "key"), for: zai.id)
        for (down, state) in [("api.z.ai", .available), ("", .reauthRequired)] as [(String, PoolAccountState)] {
            DirectFailureProtocol.downHost = down
            let regional = open([zai])
            await regional.refresh()
            assert(regional.accounts.first?.state == state)
        }

        // Gemini and Qwen accounts only come from an import, so there is no sign-in to offer
        let offers = open([.gemini, .qwen, .claude, .openrouter].map { DirectAccountRecord(provider: $0, email: "a@example.com") })
        assert(offers.accounts.map(\.capabilities.canReauth) == [false, false, true, true])
        // A new key under the old name replaces the rejected key
        let rejected = service.makeTokenAccount(provider: .openrouter, token: "old", label: nil).record
        let rekeyed = open([rejected])
        let newKey = service.makeTokenAccount(provider: .openrouter, token: "new", label: rekeyed.accounts[0].displayName)
        rekeyed.upsertDirectAccount(newKey.record, tokens: newKey.tokens, triggerRefresh: false)
        assert(rekeyed.directAccounts.map(\.id) == [rejected.id] && service.loadTokens(for: rejected.id)?.accessToken == "new")

        // Signing in to PoolBar ends the import, also after a relaunch reads the saved note
        let imported = DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-1", note: "Imported from Codex CLI", importSource: "codex-cli")
        let relogin = open([imported])
        relogin.upsertDirectAccount(DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-1"), tokens: DirectOAuthTokens(accessToken: "own"), triggerRefresh: false)
        assert(relogin.directAccounts.count == 1 && open(relogin.directAccounts).directAccounts[0].importSource == nil)
        var named = imported
        named.note = "Work laptop"
        let renamed = open([named])
        renamed.upsertDirectAccount(DirectAccountRecord(provider: .codex, email: "dev@example.com", accountID: "acct-1"), tokens: DirectOAuthTokens(accessToken: "own"), triggerRefresh: false)
        assert(renamed.directAccounts[0].note == "Work laptop")

        // The local tool renews an imported session. Asking PoolBar to do it is only an error once that session has expired.
        unsetenv("CODEX_HOME")
        let codexHome = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        for (expiry, renewable) in [(Date().addingTimeInterval(5 * 86_400), true), (past, false)] {
            let access = jwt(["exp": Int(expiry.timeIntervalSince1970), "email": "cli@example.com", "chatgpt_account_id": "acct-2"])
            try JSONSerialization.data(withJSONObject: ["tokens": ["access_token": access, "refresh_token": "cli"]]).write(to: codexHome.appendingPathComponent("auth.json"))
            let found = service.importLocalCLIAccounts().first { $0.record.importSource == "codex-cli" }!
            service.saveTokens(found.tokens, for: found.record.id)
            let shared = open([found.record])
            var failure: Error?
            do { try await shared.refreshToken(shared.accounts[0]) } catch { failure = error }
            assert((failure == nil) == renewable)
            await shared.refresh(forceQuotas: true)
            assert(shared.accounts[0].state == .available && shared.quotaErrors.count == 1)
            guard !renewable else { continue }
            // Also when this process has CODEX_HOME set to the folder of another account
            let otherHome = home.appendingPathComponent("other-codex")
            try FileManager.default.createDirectory(at: otherHome, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["tokens": ["access_token": jwt(["email": "b@example.com", "chatgpt_account_id": "acct-3"])]])
                .write(to: otherHome.appendingPathComponent("auth.json"))
            setenv("CODEX_HOME", otherHome.path, 1)
            DirectFailureProtocol.requests = 0
            let renewed = try? await service.validTokens(for: found.record)
            assert(renewed == nil && DirectFailureProtocol.requests == 0)
            assert(service.importLocalCLIAccounts().compactMap(\.record.accountID) == ["acct-3"])
            unsetenv("CODEX_HOME")
        }

        // One lost connection does not end a device sign-in
        DirectFailureProtocol.offline = true
        DirectFailureProtocol.status = 200
        DirectFailureProtocol.body = #"{"access_token":"device"}"#
        let device = DeviceOAuthPrompt(provider: .kimi, deviceCode: "d", userCode: "u", verificationURL: URL(string: "https://example.com")!, interval: 0, expiresIn: 5, tokenEndpoint: "https://example.com/token", clientID: "c")
        let signedIn = try? await service.pollDeviceFlow(device)
        assert(signedIn?.tokens.accessToken == "device")
        DirectFailureProtocol.body = grokBilling
        DirectFailureProtocol.queries = []
        let grok = DirectAccountRecord(provider: .grok, email: "a@example.com")
        service.saveTokens(DirectOAuthTokens(accessToken: "fixture"), for: grok.id)
        let grokQuota = try await service.fetchQuota(for: grok).0
        assert(grokQuota.windows.map(\.label) == ["Weekly", "Monthly"] && DirectFailureProtocol.queries == ["format=credits", ""])
        DirectFailureProtocol.body = ""

        // A second sign-in takes the callback port over from an abandoned one, which ends quietly
        let abandoned = try service.beginBrowserOAuth(provider: .claude)
        if abandoned.server != nil {
            let waiting = Task { try await service.completeBrowserOAuth(abandoned) }
            let second = try service.beginBrowserOAuth(provider: .claude)
            assert(second.server != nil)
            do { _ = try await waiting.value; assertionFailure() } catch { assert(error is CancellationError) }
            second.server?.closeFD()
        } else {
            print("Sign-in port test skipped: the port is in use")
        }

        // Two members of one ChatGPT workspace share its account ID, but the same member in two tools is one account
        func memberToken(_ name: String, seed: Int) -> String {
            jwt(["email": "\(name)@example.com", "seed": seed,
                 "https://api.openai.com/auth": ["chatgpt_account_id": "workspace-1", "chatgpt_user_id": "user-\(name)", "chatgpt_plan_type": "team"]])
        }
        let openCode = home.appendingPathComponent(".local/share/opencode")
        try FileManager.default.createDirectory(at: openCode, withIntermediateDirectories: true)
        for (other, count) in [("ops", 2), ("dev", 1)] {
            try JSONSerialization.data(withJSONObject: ["tokens": ["access_token": memberToken("dev", seed: 1)]]).write(to: codexHome.appendingPathComponent("auth.json"))
            try JSONSerialization.data(withJSONObject: ["openai-codex": ["access": memberToken(other, seed: 2)]]).write(to: openCode.appendingPathComponent("auth.json"))
            let team = open([])
            _ = team.importLocalCLIAccounts()
            assert(team.directAccounts.count == count && team.directAccounts[0].importSource == "codex-cli")
        }

        // One Claude login can have limits in two organizations
        let omp = home.appendingPathComponent(".omp/agent")
        try FileManager.default.createDirectory(at: omp, withIntermediateDirectories: true)
        var db: OpaquePointer?
        assert(sqlite3_open(omp.appendingPathComponent("agent.db").path, &db) == SQLITE_OK)
        let rows = ["org-1", "org-2"].map { #"('anthropic', 'oauth', '{"access":"token-\#($0)","accountId":"login-1","orgId":"\#($0)","email":"dev@example.com"}')"# }
        let created = sqlite3_exec(db, """
            CREATE TABLE auth_credentials (id INTEGER PRIMARY KEY, provider TEXT, credential_type TEXT, data TEXT, disabled_cause TEXT);
            INSERT INTO auth_credentials (provider, credential_type, data) VALUES \(rows.joined(separator: ","));
            """, nil, nil, nil)
        sqlite3_close(db)
        assert(created == SQLITE_OK)
        let organizations = open([])
        _ = organizations.importLocalCLIAccounts()
        assert(organizations.directAccounts.filter { $0.provider == .claude }.map(\.organizationID) == ["org-1", "org-2"])
        try FileManager.default.removeItem(at: omp)
    }

    /// Runs only in an isolated home (CFFIXED_USER_HOME) so it never touches real credentials.
    static func credentialStoreCrossProcessTests() {
        guard let home = ProcessInfo.processInfo.environment["POOLBAR_TEST_CREDENTIAL_HOME"], !home.isEmpty,
              PoolBarKeychain.storeURL.path.hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path)
                || PoolBarKeychain.storeURL.path.hasPrefix(home) else {
            print("Credential store tests skipped: store is not inside an isolated test home (\(PoolBarKeychain.storeURL.path))")
            exit(1)
        }
        let url = PoolBarKeychain.storeURL
        func writeExternally(_ store: [String: String]) {
            // Simulates another PoolBar process (GUI or CLI) replacing the file atomically.
            let data = try! JSONEncoder().encode(store)
            let temp = url.deletingLastPathComponent().appendingPathComponent(".external-\(UUID().uuidString)")
            try! data.write(to: temp)
            _ = rename(temp.path, url.path)
        }
        func readDisk() -> [String: String] {
            (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))) ?? [:]
        }
        assert(PoolBarKeychain.save("a1", account: "test.a"))
        assert(PoolBarKeychain.save("b1", account: "test.b"))
        assert(PoolBarKeychain.read(account: "test.b") == "b1")
        writeExternally(["test.a": "a1", "test.b": "b2-rotated-elsewhere"])
        assert(PoolBarKeychain.read(account: "test.b") == "b2-rotated-elsewhere")
        assert(PoolBarKeychain.save("a2", account: "test.a"))
        assert(readDisk() == ["test.a": "a2", "test.b": "b2-rotated-elsewhere"])
        writeExternally(["test.a": "a2", "test.b": "b3", "test.c": "c1"])
        PoolBarKeychain.delete(account: "test.a")
        assert(readDisk() == ["test.b": "b3", "test.c": "c1"])
        assert(PoolBarKeychain.read(account: "test.c") == "c1")
        print("Credential store tests passed")
    }
}
