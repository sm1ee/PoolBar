# PoolBar

A native macOS menu bar app for monitoring and managing all your AI subscription quotas, pace, and reset credits in one place — whether you sign in **directly with OAuth** or pool accounts through **EasyCLIProxyAPI** and **codex-lb**.

<p align="center">
  <img src="assets/poolbar.png" alt="PoolBar menu bar and popover preview" width="420">
</p>

## Why PoolBar?

Instead of running separate status bar apps for each provider or load balancer, **PoolBar** unifies every source into one lightweight native AppKit menu bar:

- **Direct Accounts (Standalone — no server required)**
  - Sign in directly via OAuth (tokens stored locally in macOS Keychain):
    - **Claude (Anthropic)** — `Ultra` / `Max` / `Pro` / `Team` tier detection, `5h`, `Weekly`, and `Fable / Mythos` 50% weekly cap, plus direct `cedar_ember` reset credits (`1 full` / `1 fable`).
    - **Codex / ChatGPT (OpenAI)** — `5h` / `Weekly` quotas and direct rate-limit reset credits (`N resets`), plus one-click import from local `~/.codex/auth.json`.
    - **GitHub Copilot** — Device Flow login or local import (`Premium`, `Chat`, `Completions`).
    - **Kimi (Moonshot)** — Device Flow login (`auth.kimi.com`) with `5h` and monthly quota windows.
    - **Grok (xAI)** — Device Flow login (`auth.x.ai`) with billing/window quota tracking.
    - **Gemini CLI / Antigravity** — one-click local import from `~/.gemini/oauth_creds.json`.
- **EasyCLIProxyAPI Integration (Optional)**
  - Connect one or more EasyCLIProxyAPI servers for pooled multi-provider accounts (Claude, Codex, Copilot, Gemini, Antigravity, Grok, Qwen, Kimi), routing priority cycling, pause/resume, cooldown resets, token refreshes, OAuth re-authentication, usage charts, and reset credit redemption.
- **codex-lb Integration (Optional)**
  - Connect one or more `codex-lb` servers (Admin, Guest, or 2FA TOTP) for pooled ChatGPT/Codex accounts, `Burn first` / `Normal` / `Preserve` routing policies, pause/reactivate, limit warm-up toggles, live reset-credit probing, OAuth re-authentication, usage charts, and reset credit redemption.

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
- **Provider-grouped per-account meters** (`Per account` / `Per account + name`) — official vector logos (`Claude`, `Codex`, `Copilot`, `Gemini`, `Antigravity`, `Grok`, `Qwen`, `Kimi`), split `5h` / `Weekly` bars (or `Weekly` / `Fable` on Claude Ultra), stacked bottleneck tags (`5h`, `W`, `F`), optional live usage **sparkline**, detailed hover tooltip, and right-click quick actions on any bar.
- **Customizable display & visibility** — `Full Color` (default: green `>=70%`, amber `30–69%`, red `<30%`), `Warnings Only`, `Usage Only`, or `Monochrome`; brightness slider; independent `5h` / `Weekly` / `Fable` toggles; per-account and per-provider hide/show; automatic deduplication when an account exists in both Direct and a load balancer.
- **Global shortcut & alerts** — toggle `⌥⌘P` to open PoolBar from anywhere (no Accessibility permission required), plus native macOS notifications for low quota (`<30%` / `<10%`) and expiring reset credits.

**Accounts & Reset Credits**
- **Instant optimistic controls** — cycle routing priority/policy (`Normal`, `Priority +1` / `Burn first`, `Priority -1` / `Preserve`), pause/resume, or clear cooldowns directly on the card with immediate visual feedback.
- **Compact footer reset credits** — redeem banked resets right from the card footer or right-click menu (`↺ 1 full`, `↺ 1 fable`, `↺ 2 resets`) with confirmation dialogs, idempotent retry, live `codex-lb` credit probing, and automatic proxy cooldown clearing.
- **1-click server management** — inline Edit, Test Connection, 2FA TOTP verification, server OAuth re-auth (`Sign In Again…`), and 1-click URL migration from existing `CLIProxyAPI-Statusbar` / `codex-lb-statusbar` setups.

**Security & Privacy**
- Direct OAuth tokens and dashboard passwords are stored exclusively in your macOS Keychain (`io.smlee.poolbar`).
- PoolBar talks only to the providers and servers you explicitly configure, plus GitHub Releases for app update checks.
