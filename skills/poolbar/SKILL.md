---
name: poolbar
description: Check remaining AI subscription quota, reset times, reset credits, and load-balancer health through the PoolBar CLI. Use before long or expensive agent runs, when the user asks how much Claude, Codex, Gemini, Copilot, Devin, Kimi, or Z.ai quota is left, which account or provider has headroom, when a limit resets, whether CLIProxyAPI, codex-lb, or Sub2API is up, or how many tokens and dollars were used recently.
metadata:
  author: PoolBar
  version: "2"
---

# PoolBar quota check

PoolBar is a macOS menu bar app that tracks AI accounts across direct sign-ins, local CLIs, and load balancers (EasyCLIProxyAPI/CLIProxyAPI, codex-lb, Sub2API). Its `poolbar` command reads the same account list and quota cache as the app.

The command is read-only for accounts and routing. JSON output never contains OAuth tokens, API keys, passwords, or cookies, so it is safe to read in full.

## Find the command

1. Run `poolbar version`.
2. If that fails, try `/Applications/PoolBar.app/Contents/Resources/poolbar version`.
3. If `/Applications/PoolBar.app` exists but has no `Contents/Resources/poolbar`, that PoolBar is older than 0.7.0 and has no command line. Tell the user to update PoolBar (menu → Check for Updates…, or `brew upgrade --cask poolbar`), and stop.
4. If PoolBar is not installed at all, tell the user it can be installed with `brew install --cask sm1ee/tap/poolbar`, and stop.

Never guess quota numbers when the command is unavailable.

Use whichever path worked for every command below.

## Commands

| Need | Command |
| --- | --- |
| Quota for every account | `poolbar status --json` |
| One provider only | `poolbar status --json --provider codex` (also `claude`, `gemini`, `copilot`, `devin`, `kimi`, `zcode`, …) |
| Account states only | `poolbar accounts --json` |
| Tokens, requests, cost | `poolbar usage --days 7 --json` (`--days` is 1, 7, or 30) |
| Server and provider health | `poolbar health --json` |
| No network at all | add `--cached` (not with `refresh` or `watch`) |
| Force fresh numbers | add `--refresh` (slower; contacts providers) |

Prefer `--json` and parse it instead of the text table.

## Reading `status --json`

- `cache.fetched_at` and `cache.age_seconds` say how old the numbers are. `cache.stale` turns `true` after 5 minutes; when it is `true` and the decision matters, rerun with `--refresh`.
- `accounts[]` has one entry per account: `provider`, `name`, `plan`, `state` (`available`, `cooling`, `quota_exceeded`, `paused`, `reauth_required`, `unavailable`, `unknown`), `source_kind` (`direct`, `easycliproxyapi`, `codex-lb`, `sub2api`), and `quota_error`.
- `accounts[].windows[]` holds each limit: `label` (`5h`, `Weekly`, `Daily`, `Monthly`, `Fable / Mythos`, …), `remaining_percent` (0–100, higher is better), `reset_at` (ISO 8601), and `pace_text` (for example `Runs out in 2h 10m`).
- `accounts[].reset_options[]` lists reset credits the user can spend in the PoolBar app, with `remaining_count` and `expires_at`.
- `summary` gives totals: `active_accounts`, `low_quota_accounts`, `attention_accounts`, `online_sources`.

Fields with no value are left out of the JSON rather than set to `null` (for example `cache.fetched_at` before the first fetch, or `overview` when no usage data exists for that period), so treat a missing key as "unknown".

An account's usable headroom is its lowest `remaining_percent` across windows. `pace_text` starting with `Runs out in` means the current pace will exhaust that window before it resets.

## How to answer

- Lead with the answer: which accounts or providers have room, which are low, and when the tightest limit resets (convert `reset_at` to the user's local time or a relative time).
- Flag accounts that are not `available`, have `quota_error: true`, or belong to a source that `health` reports as not `ok`.
- If a source shows `local_network_blocked: true`, macOS is blocking PoolBar from the local network; tell the user to allow PoolBar under System Settings → Privacy & Security → Local Network.
- Mention reset credits that expire soon (`expires_at` within a day or two), since unused credits are lost.
- When choosing where to run long work, prefer the account with the most headroom on the window that will run out first.

## Limits

- The CLI cannot pause, resume, re-route, or spend reset credits. Those actions stay in the PoolBar menu bar app; tell the user where to click instead of trying to do them.
- `--refresh` may take several seconds when a load balancer is slow. Use `--cached` when a quick, approximate answer is enough.
