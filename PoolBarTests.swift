import Foundation

@main
struct PoolBarTests {
    static func main() {
        // Provider & Plan mapping
        assert(ProviderKind(rawProvider: "anthropic") == .claude)
        assert(ProviderKind(rawProvider: "chatgpt") == .codex)
        assert(ProviderKind(rawProvider: "github-copilot") == .copilot)
        assert(ProviderKind(rawProvider: "xai") == .grok)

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

        // Routing, PKCE, URL, and update checks
        assert(nextRoutingPriority(after: 0) == 1)
        assert(nextRoutingPriority(after: 1) == -1)
        assert(nextCodexLBRoutingPolicy(after: "normal") == "burn_first")
        assert(nextCodexLBRoutingPolicy(after: "burn_first") == "preserve")
        assert(normalizeServerURL("127.0.0.1:9317/") == "http://127.0.0.1:9317")
        let pkce = generatePKCEPair()
        assert(!pkce.verifier.isEmpty && pkceChallenge(for: pkce.verifier) == pkce.challenge)
        assert(isNewerVersion("v0.2.0", than: "0.1.0"))
        assert(isAppUpdateAsset("PoolBar-0.1.0.dmg"))
        assert(!isAppUpdateAsset("SHA256SUMS"))
        assert(canSelfUpdate(bundlePath: "/Applications/PoolBar.app"))

        print("PoolBarTests passed")
    }
}
