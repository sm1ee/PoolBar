<p align="center">
  <img src="../../assets/icon.png" width="76" alt="PoolBar アプリアイコン" />
</p>

<h1 align="center">PoolBar</h1>

<p align="center">
  <strong>AIコーディングサブスクリプションのクォータ・消費ペース・ローカル利用量・障害状況・リセットクレジットを一元管理する macOS ネイティブメニューバーアプリ</strong><br/>
  Direct OAuth · ローカル CLI (Claude, Codex, OMP, Hermes, Pi, OpenCode, Devin) · EasyCLIProxyAPI (CLIProxyAPI) · codex-lb
</p>

<p align="center">
  <a href="https://github.com/sm1ee/PoolBar/releases/latest"><img src="https://img.shields.io/github/v/release/sm1ee/PoolBar?style=flat-square&label=release&color=d4a017&labelColor=1c1c1c" alt="Release" /></a>
  <img src="https://img.shields.io/badge/lang-Swift-orange?style=flat-square&logo=swift" alt="Swift" />
  <a href="https://github.com/sm1ee/PoolBar/releases/latest"><img src="https://img.shields.io/badge/platform-macOS_13+-blue?style=flat-square&logo=apple" alt="macOS 13+" /></a>
  <a href="https://github.com/sm1ee/homebrew-tap"><img src="https://img.shields.io/badge/homebrew-cask-fbb040?style=flat-square&logo=homebrew" alt="Homebrew Cask" /></a>
</p>

<p align="center">
  <a href="../../README.md">English</a> ·
  <a href="README.ko.md">한국어</a> ·
  <strong>日本語</strong> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <img src="../../assets/poolbar.png" alt="PoolBar メニューバーとポップオーバーのプレビュー" width="430">
</p>

---

## インストール

### Homebrew

```bash
brew install --cask sm1ee/tap/poolbar
```

### 直接ダウンロード

[GitHub Releases](https://github.com/sm1ee/PoolBar/releases) から最新のユニバーサル（`arm64` + `x86_64`）ディスクイメージ（`PoolBar-<version>.dmg`）をダウンロードし、**PoolBar.app** を **Applications** にドラッグしてください。

> **macOS 13 (Ventura)** 以降が必要です。メニュー内の `Check for Updates…` から GitHub Releases の最新バージョンを確認できます。

---

## ロードバランサー & プロキシ対応（`EasyCLIProxyAPI` / `CLIProxyAPI` & `codex-lb`）

PoolBar はスタンドアロンの Direct アカウントとプール化されたサーバーバックエンドを1つのメニューバーに統合し、[CLIProxyAPI-Statusbar](https://github.com/sm1ee/CLIProxyAPI-Statusbar) と [codex-lb-statusbar](https://github.com/sm1ee/codex-lb-statusbar) を置き換えます。

| バックエンド | 自動検出 & 認証 | 対応するアカウント操作 & 機能 |
| --- | --- | --- |
| **EasyCLIProxyAPI** (`CLIProxyAPI`) | `:9317` の自動検出または URL 貼り付けによる自動判別（`https://host/cpa` などのサブパスにも対応）、セッション切れ時の自動再ログイン | マルチプロバイダークォータ（Claude, Codex, Copilot, Antigravity, Gemini, Grok, Kimi, Qwen, Z.ai, プラグイン）、ルーティング優先度切替（`Normal`, `Priority +1`, `Priority -1`）、一時停止/再開、クールダウン解除（`Reset All Cooldowns`）、Claude `cedar_ember` リセットクレジット、サーバー OAuth 再認証、統合使用量チャート |
| **[codex-lb](https://github.com/Soju06/codex-lb)** | `:2455` / `:8000` の自動検出または URL 自動判別、**Admin** / **Guest** / **2FA TOTP** および自動再ログイン対応 | OpenAI/Codex `5h` & `Weekly` クォータ、ルーティングポリシー切替（`Normal`, `Burn first`, `Preserve`）、セキュリティ作業認証バッジ、一時停止/再開、Limit warm-up トグル、リセットクレジットのリアルタイム照会・使用（`↺ N resets`）、サーバー OAuth 再認証、使用量サマリー |

- **ワンクリック移行**: `Import Existing` で `CLIProxyAPI-Statusbar` / `codex-lb-statusbar` の設定済み URL とロールを自動移行できます。
- **複数サーバー同時接続**: 複数の `EasyCLIProxyAPI`・`codex-lb` サーバーと Direct / ローカル CLI アカウントを併用でき、重複アカウントは自動で統合されます。

---

## 対応プロバイダー（13種標準内蔵）

<p align="center">
  <img src="../../assets/providers-grid.png" alt="13種の内蔵プロバイダー公式ベクターアイコン" width="696">
</p>

| プロバイダー | Direct ログイン | ローカル CLI / ハーネス自動取り込み | ロードバランサー | 追跡クォータ & 機能 |
| --- | --- | --- | --- | --- |
| **Claude (Anthropic)** | ブラウザ OAuth (PKCE) | Claude Code, OMP, Hermes, Pi | EasyCLIProxyAPI | `Ultra` / `Max` / `Pro` / `Team`、`5h`、`Weekly`、`Fable / Mythos`、`cedar_ember` リセットクレジット（`1 full` / `1 fable`） |
| **Codex / ChatGPT (OpenAI)** | ブラウザ OAuth (PKCE) | `~/.codex/auth.json`, OMP, Hermes, Pi | `codex-lb`, EasyCLIProxyAPI | `5h` / `Weekly` クォータ、リセットクレジット（`N resets`）、`Burn first` / `Preserve`、warm-up トグル |
| **OpenCode Go** | API キー | `~/.local/share/opencode/auth.json`, OMP, Hermes, Pi | — | `/zen/go/v1/usage` による `5h` / `Weekly` / `Monthly` リアルタイム取得と課金周期ベースの重複排除 |
| **Devin (Cognition)** | API キー | OMP (`~/.omp/agent/agent.db`), Devin CLI | — | OMP からの `Daily` / `Weekly` クォータおよび Flow/Prompt クレジット同期、または Devin API ACU |
| **GitHub Copilot** | Device Flow | `~/.config/github-copilot/`, Hermes, Pi | EasyCLIProxyAPI | `Premium`, `Chat`, `Completions` |
| **Antigravity (`agy`) & Gemini** | EasyCLIProxyAPI / CLI | `~/.gemini/oauth_creds.json` | EasyCLIProxyAPI | `retrieveUserQuotaSummary` バケットおよびプラグイン |
| **Grok (xAI)** | Device Flow | — | EasyCLIProxyAPI | 課金・ローリングクォータ |
| **Kimi (Moonshot)** | Device Flow | `~/.kimi/` | EasyCLIProxyAPI | `5h`, `Weekly`, `Monthly` |
| **Qwen** | — | `~/.qwen/` | EasyCLIProxyAPI | CLI / EasyCLIProxyAPI 経由のクォータ追跡 |
| **Z.ai / ZCode (GLM)** | API キー | `~/.agents/.glm.env`, 環境変数 | EasyCLIProxyAPI | `5h`, `Weekly`, `MCP Monthly` |
| **OpenRouter** | API キー | OpenCode, OMP, Hermes, Pi | — | クレジット上限・利用額・無料枠リクエスト残数 |
| **DeepSeek** | API キー | OMP, Hermes, Pi | — | リアルタイム残高（`USD` / `CNY`） |

---

## メニューバー表示モード & ナビゲーション

<p align="center">
  <img src="../../assets/menubar-styles.png" alt="PoolBar メニューバー表示モード" width="560">
</p>

- **5種類の表示スタイル + ワンクリックプリセット（`Minimal`, `Balanced`, `Power User`）** — ノッチ対応の **`Compact (per provider)`**、分割バーとボトルネックタグ（`5h`, `W`, `F`）を備えた **`Per account + name`**、ライブ **スパークライン** をサポート。
- **クリック位置ジャンプ** — メニューバー上の任意のプロバイダー区間をクリックすると、その直下にポップオーバーが開き、該当プロバイダーのアカウントが最上部に並びます。
- **省略文字ホバーツールチップ** — 省略されたアカウント名やサブタイトルにカーソルを合わせると全文を即座にポップアップ表示します。
- **Attention フィルター & 重複排除** — 残量 30% 未満・枯渇・クールダウン・停止・エラーのアカウントだけを絞り込み、非表示の正常アカウントがある場合はワンクリックの **`Show all`** バナーを表示します。

---

## ゼロ入力セットアップ & マルチソース管理

<p align="center">
  <img src="../../assets/settings-sources.png" alt="PoolBar 設定 — Sources タブ" width="580">
</p>

- **ワンクリック `Auto-Detect` & `Import CLI`** — **Codex CLI**, **Claude Code**, **OMP**, **Hermes**（マルチプロフィール含む）, **Pi**, **OpenCode**, **Devin CLI**, **GitHub Copilot**, **Gemini CLI**, **Kimi**, **Qwen**, **Z.ai** の認証情報を自動検出し、ローカルポート（`:9317`, `:2455`, `:8000`）のサーバーも自動発見します。
- **バックグラウンド増分使用量スキャナー** — Claude Code、Codex CLI、OMP（`client_usage`）、Hermes（`state.db` `sessions`）のログをオフセット管理で非同期スキャンし、初回以降の更新は約 0.3 秒で完了します。
- **ライブ障害モニター & ショートカット** — `status.claude.com`、`status.openai.com`、`githubstatus.com` を監視し、ポップオーバー内バナーと通知でお知らせします。`⌥⌘P` でいつでも開閉可能です（アクセシビリティ権限不要）。

---

## セキュリティ & プライバシー

- **アップデート時のキーチェーン確認ダイアログを解消** — OAuth トークンとサーバーパスワードはユーザー専用権限（`0600`、ディレクトリ `0700`）の `~/Library/Application Support/PoolBar/credentials.json` に保存され、ad-hoc 署名ビルド更新のたびにキーチェーン確認が繰り返される問題を解消しています。
- **他 CLI のトークンを破壊しない** — 各種 CLI / ハーネスから取り込んだトークンは読み取り専用共有トークンとして扱い、使い捨て refresh token を勝手にローテーションせず元ファイルから再同期します。
- **他アプリのキーチェーンにアクセスしない** — 標準のユーザー所有ファイルのみを参照し、他アプリのキーチェーン項目は一切読み取りません。

---

## ソースからビルド

```bash
chmod +x build.sh build-dmg.sh
./build.sh            # ネイティブビルド -> build/PoolBar.app
./build-dmg.sh        # ユニバーサル (arm64 + x86_64) DMG + SHA256SUMS -> dist/
```
