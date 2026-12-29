<p align="center">
  <img src="assets/icon.png" width="76" alt="PoolBar app icon" />
</p>

<h1 align="center">PoolBar</h1>

<p align="center">
  <strong>Unified native macOS menu bar app for AI coding quotas, pace, local spend, outages, and reset credits</strong><br/>
  Direct OAuth · Local CLIs (Claude, Codex, OMP, Hermes, Pi, OpenCode, Devin) · EasyCLIProxyAPI (CLIProxyAPI) · codex-lb
</p>

<p align="center">
  <a href="https://github.com/sm1ee/PoolBar/releases/latest"><img src="https://img.shields.io/github/v/release/sm1ee/PoolBar?style=flat-square&label=release&color=d4a017&labelColor=1c1c1c" alt="Release" /></a>
  <img src="https://img.shields.io/badge/lang-Swift-orange?style=flat-square&logo=swift" alt="Swift" />
  <a href="https://github.com/sm1ee/PoolBar/releases/latest"><img src="https://img.shields.io/badge/platform-macOS_13+-blue?style=flat-square&logo=apple" alt="macOS 13+" /></a>
  <a href="https://github.com/sm1ee/homebrew-tap"><img src="https://img.shields.io/badge/homebrew-cask-fbb040?style=flat-square&logo=homebrew" alt="Homebrew Cask" /></a>
</p>

<p align="center">
  <strong>English</strong> ·
  <a href="docs/readme/README.ko.md">한국어</a> ·
  <a href="docs/readme/README.ja.md">日本語</a> ·
  <a href="docs/readme/README.zh-CN.md">简体中文</a> ·
  <a href="docs/readme/README.es.md">Español</a>
</p>

<p align="center">
  <img src="assets/poolbar.png" alt="PoolBar menu bar strip and popover overview" width="430">
</p>

---

## Install

### Homebrew

```bash
brew install --cask sm1ee/tap/poolbar
```

### Direct Download

Download the latest universal (`arm64` + `x86_64`) disk image from [GitHub Releases](https://github.com/sm1ee/PoolBar/releases), open `PoolBar-<version>.dmg`, and drag **PoolBar.app** into **Applications**.

> Requires **macOS 13 (Ventura)** or later. PoolBar includes built-in update checking (`Check for Updates…`) directly from GitHub Releases.

---

## Load Balancer & Proxy Support

PoolBar unifies standalone Direct accounts with pooled server backends — replacing separate [CLIProxyAPI-Statusbar](https://github.com/sm1ee/CLIProxyAPI-Statusbar) and [codex-lb-statusbar](https://github.com/sm1ee/codex-lb-statusbar) apps in one native menu bar:

| Backend | Auto-Detection & Auth | Supported Account Controls & Features |
| --- | --- | --- |
| **EasyCLIProxyAPI** (`CLIProxyAPI`) | Auto-discovers `:9317` or probes any pasted URL (including subpath proxies like `https://host/cpa`); automatic session re-login | Multi-provider pooled quotas (Claude, Codex, Copilot, Antigravity, Gemini, Grok, Kimi, Qwen, Z.ai, quota plugins), routing priority cycling (`Normal`, `Priority +1`, `Priority -1`), pause/resume, per-account cooldown resets, Claude `cedar_ember` reset credits, server OAuth re-auth, and unified usage charts |
| **[codex-lb](https://github.com/Soju06/codex-lb)** | Auto-discovers `:2455` / `:8000` or probes any pasted URL; supports **Admin**, **Guest**, and **2FA TOTP** with automatic session re-login | Pooled OpenAI/Codex `5h` & `Weekly` quotas, routing policy cycling (`Normal`, `Burn first`, `Preserve`), security-work verification badge, pause/resume, limit warm-up toggle, live rate-limit reset credit probing & redemption (`↺ N resets`), server OAuth re-auth, and usage overview |

- **1-Click Migration**: `Import Existing` automatically migrates saved server URLs and roles from `CLIProxyAPI-Statusbar` and `codex-lb-statusbar`.
- **Multiple Servers Side by Side**: Connect multiple `EasyCLIProxyAPI` and `codex-lb` instances simultaneously alongside Direct & local CLI accounts with automatic deduplication.

### Read-only sources

In **Settings → Sources → Load Balancers & Proxies → + Add Server**, choose the type manually and use **Test Connection**. Enter the server root, including any reverse-proxy prefix. Keep API keys in the dedicated field. Use HTTPS for keys outside localhost.

| Source | Input | What PoolBar reads |
| --- | --- | --- |
| [CC Switch](https://github.com/farion1231/cc-switch) | Auto-Detect or a local SQLite path, normally `~/.cc-switch/cc-switch.db` | Retained proxy requests, tokens, cost, failures, timeline, and provider and model breakdowns. Imported CLI sessions and archived daily rollups are excluded. |
| [OmniRoute](https://github.com/cheaper-inference/OmniRoute) | Port 20128 and an API key | **Allow Usage Command** exposes key limits and cached provider quotas. **QUOTA_SELF_PANEL** plus **self:usage** exposes key requests, errors, billed cost, providers, models and UTC days. Each permission works independently. |
| [9router](https://github.com/decolua/9router) | Port 20128 with direct read access to `/api/usage/stats` | Requests, tokens and cost by account, provider and model. An optional chart provides hourly data for 24h and daily data for 7 or 30 server calendar days. Dashboard login is unsupported. Keep access controls in place. |
| [LiteLLM](https://github.com/BerriAI/litellm) | Port 4000 and a virtual key | Key spend, budget windows and reset dates from `/key/info`. When available, `/key/spend/report` adds model costs and tokens for the current UTC day or the last 7 or 30 UTC dates including today. This separate report has no request count and is excluded from the combined overview. |
| [opencodex](https://github.com/lidge-jun/opencodex) | Port 10100 and a management API token | Cached account states, plans and quota windows from `/api/quota-pool`. Custom-window usage, providers, models, account log labels, daily totals and optional 24h/7d charts. Account references and historical labels are kept separate. |

Open **Gateway Usage…** from the menu bar to select a source and period, or run `poolbar usage --days 7 --json` and inspect `gateway_reports`. Each dimension describes the same traffic. Use the report total for aggregation. Check source status with `poolbar health --cached` and quotas with `poolbar status --cached`.

These experimental sources were tested with fixtures. Aggregate activity does not create accounts. If two proxies report the same traffic, enable only one for accurate totals. When outcomes are missing, the CLI omits the corresponding JSON counts and error rate.

---

## CLI & Agent JSON Output

The same `PoolBar` binary includes a CLI designed for terminals and AI agents. Every command is read-only except `poolbar pause`, `poolbar resume`, and `poolbar reset`. It shares the app's account model, quota cache, and cross-process OAuth refresh locking, so agents can make routing decisions without duplicating credentials or rotating refresh tokens behind another client's back.

Homebrew installs put `poolbar` on your PATH automatically. For a DMG install, use **Settings → Agents → Install Command**, or link it yourself:

```bash
mkdir -p ~/.local/bin
ln -sf "/Applications/PoolBar.app/Contents/Resources/poolbar" ~/.local/bin/poolbar
```

```bash
poolbar status
poolbar status --json
poolbar status --provider codex
poolbar accounts --json
poolbar usage --days 7 --json
poolbar health --json
poolbar refresh
poolbar watch --interval 30
poolbar pause --account dev@example.com
poolbar resume --account dev@example.com
poolbar reset --account dev@example.com
```

| Command | Purpose |
| --- | --- |
| `poolbar status` | Account quota table; add `--json` for agent-friendly structured output |
| `poolbar accounts` | Account inventory, state, source, routing policy, and quota windows |
| `poolbar usage --days 1\|7\|30` | Request/token/cost overview and per-account usage for the selected period |
| `poolbar health` | Direct/server connectivity plus provider incident state |
| `poolbar refresh` | Force a quota refresh and update the shared runtime cache |
| `poolbar watch` | Continuous terminal monitor; JSON mode emits newline-delimited JSON |
| `poolbar pause` / `poolbar resume` | Set one codex-lb account to paused or active; without `--yes` it only previews |
| `poolbar reset` | Use one reset credit of an account; only with `--yes`, and only when its limit is at least 99% used |

JSON output includes `cache.fetched_at`, `cache.age_seconds`, and `cache.stale` so agents can decide whether the data is fresh enough. Use `--refresh` for live data or `--cached` to guarantee a no-network read. The CLI never prints OAuth tokens, API keys, passwords, cookies, or other credential material. Apart from `poolbar pause`, `poolbar resume`, and `poolbar reset`, it is read-only for account and routing state; a live refresh may update the shared cache and, when required by the provider, rotate PoolBar's own OAuth tokens under the same cross-process lock used by the GUI.

### Pausing and resuming codex-lb accounts

`poolbar pause` and `poolbar resume` set the state of one codex-lb account; they never toggle it.

- Without `--yes` they only show what would change and the command for it, and change nothing.
- An account that already has the wanted state succeeds without a request.
- A name that matches more than one account (for example Claude and Codex accounts with the same email) is refused instead of picked. Add `--provider codex` or use the `id`.
- With `--yes` the command changes the account and then reads it from the server again. It fails with a non-zero exit code unless the server shows the wanted state. `--json` returns `result` (`preview`, `unchanged`, `changed`, `refused`, `failed`, or `unverified`), `was_paused`, `paused`, and `verified`.

```bash
poolbar resume --account dev@example.com --provider codex --json
```

### Reset credits

A used reset credit cannot be returned, and AI agents have used them up without being asked. `poolbar reset` is therefore strict:

- Without `--yes` it uses nothing. It shows the account, the credit, how much of each limit is used, when the limits reset by themselves, and the full command that would use the credit.
- `--yes` works only with the account `id` and `--credit`, so a yes always belongs to the account and the credit that you saw.
- It reads the limits of the account again each time, and refuses when it cannot. Cached numbers never decide. codex-lb is an exception: it answers with the numbers that it read last and does not say how old they are.
- It refuses while the longest limit that the credit clears is less than 99% used. A full 5h limit is not enough for a credit that also clears the weekly limit. No option turns this check off.
- It asks for a credit of the same account only once an hour, so a repeated command cannot use a second one.

```bash
poolbar reset --account dev@example.com
```

`--account` takes an `id` or a name from `poolbar status --json`; `--provider` helps when two providers share the name. `--credit` (`full`, `weekly`, `fable`, `5h`, `quota`) picks one when an account has several kinds. The answer ends with the command to run if you want to use the credit. The exit code is 0 for a preview or a used credit, 1 for a refusal or a failure, and 2 for wrong arguments. The reset buttons in the app do not have these checks; they ask you before they use a credit.

The skill below tells agents to ask you first, but that is an instruction, not a lock. To make Claude Code itself ask you before every `poolbar reset`, also in auto mode, add this rule to `~/.claude/settings.json`. It covers the usual ways to run the command, not a script that hides it.

```json
{ "permissions": { "ask": ["Bash(*poolbar reset *)"] } }
```

### Agent Skill

PoolBar ships an [Agent Skill](skills/poolbar/SKILL.md) that teaches coding agents to check quotas with `poolbar status --json` before long or expensive runs, pick the account with the most headroom, and warn about reset credits that are about to expire. It tells agents to use a reset credit only after your explicit yes, one yes per credit.

The skill goes to the universal `~/.agents/skills/poolbar`, which Codex, Cursor, OpenCode, Gemini CLI, GitHub Copilot, Amp, Cline, Warp, Pi, Factory Droid, Kilo Code, Kimi Code CLI, Zed, and OMP read directly. Agents with their own skills folder (Claude Code, Hermes, Devin, Goose, Qwen Code, Kiro, ZCode) get a symlink to it. The folders are the same ones `npx skills add -g` uses, so the app, the `poolbar` command, and `npx skills` can each manage an install made by another. Nothing is installed until you install it yourself, and a different skill that happens to be named `poolbar` is never overwritten.

**In the app:** Settings → **Agents** → tick your agents → **Install Skill**. Agents found on your Mac are pre-selected.

**From the terminal**, install for every agent found on this Mac:

```bash
poolbar skill install
```

Or only for the agents you name:

```bash
poolbar skill install --agent claude-code,hermes
```

Also put the `poolbar` command on your PATH (`~/.local/bin/poolbar`) at the same time:

```bash
poolbar skill install --link-command
```

Check what is installed, or remove it (`--agent claude-code` removes it from that agent only):

```bash
poolbar skill list
```

```bash
poolbar skill uninstall
```

**Without the app**, the same skill installs with the [skills](https://github.com/vercel-labs/skills) CLI. Keep `-g` so it goes to your user folders instead of the current project:

```bash
npx skills add sm1ee/PoolBar -g
```

#### Updates

The skill carries a version number. Once it is installed, PoolBar refreshes it at launch whenever the app ships a newer version, so an app update brings the matching skill. Updates only touch copies that already exist and never downgrade a newer skill. Turn this off in Settings → Agents, or update by hand with **Update Skill** or:

```bash
poolbar skill update
```

Installs made with `npx skills` can also be updated with:

```bash
npx skills update -g
```

---

## Supported Providers (13 Built-In)

<p align="center">
  <img src="assets/providers-grid.png" alt="13 built-in providers with official vector icons" width="696">
</p>

| Provider | Direct Sign-In | Local CLI / Harness Auto-Import | Load Balancer | Tracked Quotas & Actions |
| --- | --- | --- | --- | --- |
| **Claude (Anthropic)** | Browser OAuth (PKCE) | Claude Code, OMP, Hermes, Pi | EasyCLIProxyAPI | `Ultra` / `Max` / `Pro` / `Team` tiers, `5h`, `Weekly`, `Fable / Mythos`, direct `cedar_ember` reset credits (`1 full` / `1 fable`) |
| **Codex / ChatGPT (OpenAI)** | Browser OAuth (PKCE) | `~/.codex/auth.json`, OMP, Hermes, Pi | `codex-lb`, EasyCLIProxyAPI | `5h` / `Weekly` quotas, direct & server rate-limit reset credits (`N resets`), `Burn first` / `Preserve` routing, warmup toggle |
| **OpenCode Go** | API Key | `~/.local/share/opencode/auth.json`, OMP, Hermes, Pi | — | Live `5h` (rolling), `Weekly`, and `Monthly` limits via `/zen/go/v1/usage` with automatic billing-cycle deduplication |
| **Devin (Cognition)** | API Key | OMP (`~/.omp/agent/agent.db`), Devin CLI | — | `Daily` / `Weekly` quotas & Flow/Prompt credits synced from OMP, or ACU consumption via Devin API |
| **GitHub Copilot** | Device Flow | `~/.config/github-copilot/`, Hermes, Pi | EasyCLIProxyAPI | `Premium`, `Chat`, and `Completions` quotas |
| **Antigravity (`agy`) & Gemini** | EasyCLIProxyAPI / CLI | `~/.gemini/oauth_creds.json` | EasyCLIProxyAPI | `retrieveUserQuotaSummary` buckets & plugin quotas |
| **Grok (xAI)** | Device Flow | — | EasyCLIProxyAPI | Billing & rolling quota windows |
| **Kimi (Moonshot)** | Device Flow | `~/.kimi/` | EasyCLIProxyAPI | `5h`, `Weekly`, and `Monthly` quotas |
| **Qwen** | — | `~/.qwen/` | EasyCLIProxyAPI | Quota tracking via CLI or EasyCLIProxyAPI |
| **Z.ai / ZCode (GLM)** | API Key | `~/.agents/.glm.env`, env | EasyCLIProxyAPI | `5h`, `Weekly`, and `MCP Monthly` limits |
| **OpenRouter** | API Key | OpenCode, OMP, Hermes, Pi | — | Key credit limits, spend, and daily free-model requests |
| **DeepSeek** | API Key | OMP, Hermes, Pi | — | Live account balance (`USD` / `CNY`) |

---

## Menu Bar Modes & Navigation

<p align="center">
  <img src="assets/menubar-styles.png" alt="PoolBar menu bar display modes" width="560">
</p>

- **5 Display Styles + 1-Click Presets (`Minimal`, `Balanced`, `Power User`)** — including notch-friendly **`Compact (per provider)`** mode, **`Per account + name`** with split `5h` / `Weekly` (or `Weekly` / `Fable`) bars, stacked bottleneck tags (`5h`, `W`, `F`), and an optional live **usage sparkline**.
- **Click-to-Jump Provider Grouping** — click any provider section directly in the menu bar to open the popover anchored right beneath it with that provider's accounts pinned to the top.
- **Hover Full-Text Bubbles** — hover over any truncated account name or subtitle to see the complete identity immediately.
- **Compact Account Cards** — the list button in the popover header, or **Settings → Status Bar → Cards → `Compact`** (also set by the `Minimal` preset), cuts each popover card to two lines, so about 10 accounts fit where 4 did. `Normal` routing is hidden and `Active` status becomes a green dot, the subtitle, source, and request counts move to the tooltip, and the usage chart becomes a one-line summary. Right-click a card to change `codex-lb` routing from the **Routing** menu.
- **Blocked Limits Fade Out** — when a weekly or monthly cap is used up, the other limits that reset before it frees up (such as `5h` or `Fable / Mythos`) are dimmed, so the room left on a blocked account no longer looks usable.
- **Smart Attention Filter & Deduplication** — filter to accounts needing attention (`<30%`, exhausted, cooling, paused, or errored) with a one-click **`Show all`** banner whenever healthy accounts are hidden; automatically deduplicate accounts that appear in both Direct and a load balancer (or duplicate OpenCode Go keys sharing the same billing cycle).
- **Color Modes & Brightness** — choose `Full Color`, `Warnings Only`, `Usage Only`, or `Monochrome` plus a custom brightness slider and per-account/per-provider menu bar visibility toggles.

---

## Zero-Typing Setup & Multi-Source Management

<p align="center">
  <img src="assets/settings-sources.png" alt="PoolBar Settings — Sources tab" width="580">
</p>

- **1-Click `Auto-Detect` & `Import CLI`** — automatically discovers local logins from **Codex CLI**, **Claude Code**, **OMP (`~/.omp/agent/agent.db`)**, **Hermes (`~/.hermes/auth.json` + profiles)**, **Pi (`~/.pi/agent/auth.json`)**, **OpenCode**, **Devin CLI**, **GitHub Copilot**, **Gemini CLI**, **Kimi**, **Qwen**, and **Z.ai**, imports existing server URLs from `CLIProxyAPI-Statusbar` / `codex-lb-statusbar`, and scans local loopback ports (`:9317`, `:2455`, `:8000`) for running servers.
- **URL Auto-Probe** — paste any `EasyCLIProxyAPI` or `codex-lb` URL (including subpath proxies like `https://host/cpa`) and PoolBar detects the server type, version, and auth mode (`Admin`, `Guest`, or `2FA TOTP`) with automatic session re-login.
- **Live Popover Controls** — cycle routing priority/policy (`Normal`, `Burn first` / `Priority +1`, `Preserve` / `Priority -1`), pause/resume accounts, toggle `codex-lb` limit warm-up, reset cooldowns, redeem banked reset credits directly from the card footer (`↺ 1 full`, `↺ 1 fable`, `↺ 2 resets`), and switch usage periods (`24h` / `7d` / `30d`) in place without closing the menu.

---

## Background Usage Scanner & Live Outage Monitor

- **Incremental Local CLI, OMP & Hermes Usage Scanner** — runs completely off the main refresh path using file-offset cursors across Claude Code (`~/.claude/projects`, `~/.claude-*`, `~/.config/claude*`, `CLAUDE_CONFIG_DIR`), Codex CLI (`~/.codex*/sessions` and `archived_sessions`, `CODEX_HOME`), OMP (`~/.omp/agent/agent.db` `client_usage`), and Hermes (`~/.hermes/state.db` + profiles `sessions`), deduplicating resumed sessions and updating in ~0.3s after initial indexing.
- **Live Service Outage Monitor** — checks `status.claude.com`, `status.openai.com`, and `githubstatus.com` in the background and surfaces clickable incident banners in the popover plus native macOS notifications.
- **Global Shortcut & Alerts** — press `⌥⌘P` from anywhere (no Accessibility permission required) to toggle PoolBar; get native notifications for low quota (`<30%` / `<10%`, with the limit and its reset time), expiring reset credits, and provider incidents. If the menu bar has no room for the icon, open PoolBar again from Finder or Spotlight to get to Settings.

---

## Security & Privacy

- **Selectable Credential Storage** — OAuth tokens and dashboard passwords default to a user-only protected file (`0600`, directory `0700`, atomic writes) for compatibility with unsigned or ad-hoc builds. Settings also offers a macOS Keychain backend with explicit migration for users running a stable signed release.
- **Never Rotates Other CLIs' Tokens** — credentials imported from Codex CLI, Claude Code, OpenCode, OMP, Hermes, Pi, or Kimi are treated as shared read-only tokens and re-synced from their source files instead of rotating single-use refresh tokens behind the original CLI's back.
- **Cross-Process Token Refresh Locking** — GUI and CLI refreshes serialize PoolBar-owned OAuth refresh-token rotation through per-account `fcntl` locks and re-read the winner's credentials after waiting.
- **Verified Update Chain** — updates require a matching DMG checksum, the expected bundle identifier, strict code-signature verification, and signer continuity. A copy that `build.sh` signed with a local `PoolBar Local Signing` certificate takes the ad-hoc release after the same checksum, bundle, and signature checks, and PoolBar signs it with that certificate before it replaces the app. Apple-anchored Developer ID acceptance is based on an evaluated `SecTrust` chain to the pinned Apple root, not merely certificates embedded in the update.
- **No Other-App Keychain Access** — local CLI import reads only standard user-owned config/session files and never queries other applications' Keychain items.
- **Direct Network Only** — PoolBar communicates strictly with the providers, official status pages, and servers you configure, plus GitHub Releases for app update checks.

---

## Build from Source

```bash
chmod +x build.sh build-dmg.sh
./build.sh            # native release build -> build/PoolBar.app
./build-dmg.sh        # universal (arm64 + x86_64) DMG + SHA256SUMS -> dist/
```

Run the regression test suite. The script keeps release optimization enabled while explicitly enabling assertions, so optimized builds cannot silently skip the checks:

```bash
./test.sh
```
