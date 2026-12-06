# PoolBar

A native macOS menu bar app for monitoring and managing all your AI subscription quotas, pace, local spend, service outages, and reset credits in one place — whether you sign in **directly with OAuth** or pool accounts through **EasyCLIProxyAPI** and **codex-lb**.

<p align="center">
  <img src="assets/poolbar.png" alt="PoolBar menu bar and popover preview" width="420">
</p>

## Why PoolBar?

Instead of running separate status bar apps for each provider or load balancer, **PoolBar** unifies every source into one lightweight native AppKit menu bar with **zero-typing setup**:

- **Zero-Input Auto-Detect (1 Click)**
  - Click **Auto-Detect Local Tools** right from the popover or Settings to automatically import local CLI logins (**Codex CLI**, **GitHub Copilot**, **OpenCode**, **Z.ai / ZCode**, **Devin CLI**, **Gemini CLI**, **Kimi Code CLI**, **Qwen CLI**, **Claude CLI**), migrate saved URLs from `CLIProxyAPI-Statusbar` / `codex-lb-statusbar`, and discover live local `EasyCLIProxyAPI` / `codex-lb` servers.
  - Adding a remote server takes a single URL paste — PoolBar probes the endpoint and auto-detects `EasyCLIProxyAPI` vs `codex-lb`, server version, and whether authentication is required.
- **Direct Accounts (Standalone — no server required)**
  - Sign in directly via OAuth or API token (stored locally in macOS Keychain):
    - **Claude (Anthropic)** — `Ultra` / `Max` / `Pro` / `Team` tier detection, `5h`, `Weekly`, and `Fable / Mythos` 50% weekly cap, plus direct `cedar_ember` reset credits (`1 full` / `1 fable`).
    - **Codex / ChatGPT (OpenAI)** — `5h` / `Weekly` quotas and direct rate-limit reset credits (`N resets`), plus one-click import from local `~/.codex/auth.json`.
    - **GitHub Copilot** — Device Flow login or local import (`Premium`, `Chat`, `Completions`).
    - **Kimi (Moonshot)** & **Grok (xAI)** — Device Flow login, token refresh, and quota tracking.
    - **Z.ai / ZCode (GLM Coding Plan)** — `5h`, `Weekly`, and `MCP Monthly` limits via `/api/monitor/usage/quota/limit` + auto-import from `~/.zcode/v2/credentials.json` or `~/.agents/.glm.env`.
    - **Devin (Cognition / SWE-2)** — ACU consumption tracking + auto-import from `~/.local/share/devin/credentials.toml`.
    - **OpenCode** — auto-imports upstream OAuth accounts and Zen keys from `~/.local/share/opencode/auth.json`.
    - **Antigravity (`agy`) / Gemini CLI** & **Qwen CLI** — `retrieveUserQuotaSummary` quota tracking and local CLI import.
  - **Standalone Local CLI Usage & Cost Scanner**: Incrementally scans local Claude Code logs (`~/.claude/projects` plus extra profiles such as `~/.claude-*`, `~/.config/claude*`, or `CLAUDE_CONFIG_DIR`) and Codex CLI logs (`~/.codex*/sessions`, `CODEX_HOME`) in the background, de-duplicating resumed sessions, so even standalone Direct users get a full Usage summary card (estimated API-equivalent cost, tokens, requests, timeline graph) and menu bar sparkline.
- **EasyCLIProxyAPI & codex-lb Integration (Optional)**
  - Connect one or more **EasyCLIProxyAPI** and/or **`codex-lb`** servers (Admin, Guest, or 2FA TOTP) for pooled multi-provider accounts, routing priority/policy cycling, pause/resume, cooldown resets (`Reset All Cooldowns`), limit warm-up toggles, live reset-credit probing, server OAuth re-auth (`Sign In Again…`), and unified usage charts.

## Install

### Homebrew

```bash
brew install --cask sm1ee/tap/poolbar
```

### Direct Download

Download the latest universal macOS disk image from [Releases](https://github.com/sm1ee/PoolBar/releases), open `PoolBar-<version>.dmg`, and drag **PoolBar.app** into **Applications**.

Requires macOS 13 (Ventura) or later.

## Build from source

```bash
chmod +x build.sh build-dmg.sh
./build.sh            # native build -> build/PoolBar.app
./build-dmg.sh        # universal (arm64 + x86_64) DMG + SHA256SUMS -> dist/
```

## Features

**Menu Bar**
- **5 Display Styles + 1-Click Presets (`Minimal` / `Balanced` / `Power User`)** — including notch-friendly **`Compact (per provider)`** mode, `Per account + name` with official vector logos (`Claude`, `Codex`, `Copilot`, `Gemini`, `Antigravity`, `Grok`, `Qwen`, `Kimi`), split `5h` / `Weekly` (or `Weekly` / `Fable`) bars, stacked bottleneck tags (`5h`, `W`, `F`), optional live **sparkline**, detailed hover tooltip, and right-click quick actions.
- **Visibility & Deduplication** — automatic deduplication when an account exists in both Direct and a load balancer; hide/show individual accounts or whole providers; brightness slider and color modes (`Full Color`, `Warnings Only`, `Usage Only`, `Monochrome`).
- **Live Outage Monitor, Global Shortcut & Alerts** — monitors official `status.claude.com`, `status.openai.com`, and `githubstatus.com` feeds with clickable incident banners in the popover; `⌥⌘P` global shortcut (no Accessibility permission required); native macOS notifications for low quota (`<30%` / `<10%`), expiring reset credits, and provider incidents.

**Accounts & Reset Credits**
- **Instant optimistic controls** — cycle routing priority/policy (`Normal`, `Priority +1` / `Burn first`, `Priority -1` / `Preserve`), pause/resume, switch usage periods (`24h` / `7d` / `30d`) right on the Usage card, `Reset All Cooldowns`, or **`Copy Status Summary`** in one click.
- **Compact footer reset credits** — redeem banked resets right from the card footer or right-click menu (`↺ 1 full`, `↺ 1 fable`, `↺ 2 resets`) with confirmation dialogs, idempotent retry, live `codex-lb` credit probing, and automatic proxy cooldown clearing.

**Security & Privacy**
- Direct OAuth tokens and dashboard passwords are stored exclusively in your macOS Keychain (`io.smlee.poolbar`). Local CLI auto-import reads only user-owned local files and never accesses other apps' Keychain items.
- PoolBar talks only to the providers, official status pages, and servers you explicitly configure, plus GitHub Releases for app update checks.
