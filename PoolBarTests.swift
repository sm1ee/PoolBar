import Foundation

@main
struct PoolBarTests {
    static func main() {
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

        // Grok / xAI quota parsing
        let grok = AccountQuota(provider: "grok", json: [
            "weekly": ["used_percent": 30.0, "reset_at": "2026-12-12T00:00:00Z"],
            "monthly": ["credits_used": 200, "credits_limit": 1000],
        ], now: now)
        assert(grok.windows.count == 2)
        assert(grok.windows[0].label == "Weekly" && grok.windows[0].remaining == 70.0)
        assert(grok.windows[1].label == "Monthly" && grok.windows[1].remaining == 80.0)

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
        assert((claudeAgg.estimatedCost ?? 0) > 0.08)

        let codexJSONL = """
        {"timestamp":"2026-12-05T22:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":12000,"cached_input_tokens":10000,"output_tokens":500,"reasoning_output_tokens":100}}}}
        """
        let codexRecs = LocalUsageScanner.parseCodexJSONL(codexJSONL, since: now.addingTimeInterval(-86_400))
        assert(codexRecs.count == 1)
        assert(codexRecs[0].inputTokens == 2000 && codexRecs[0].cacheReadTokens == 10000 && codexRecs[0].outputTokens == 600)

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
        assert(normalizeServerURL("127.0.0.1:9317/") == "http://127.0.0.1:9317")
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
        assert(canSelfUpdate(bundlePath: "/Applications/PoolBar.app"))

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

        print("PoolBarTests passed")
    }
}
