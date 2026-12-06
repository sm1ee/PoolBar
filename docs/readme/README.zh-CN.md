<p align="center">
  <img src="../../assets/icon.png" width="76" alt="PoolBar 应用图标" />
</p>

<h1 align="center">PoolBar</h1>

<p align="center">
  <strong>轻量级 macOS 原生菜单栏应用，一站式监控和管理所有 AI 编程订阅额度、消耗速率、本地花费、服务故障与重置额度</strong><br/>
  Direct OAuth · 本地 CLI (Claude, Codex, OMP, Hermes, Pi, OpenCode, Devin) · EasyCLIProxyAPI (CLIProxyAPI) · codex-lb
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
  <a href="README.ja.md">日本語</a> ·
  <strong>简体中文</strong> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <img src="../../assets/poolbar.png" alt="PoolBar 菜单栏与弹窗预览" width="430">
</p>

---

## 安装

### Homebrew

```bash
brew install --cask sm1ee/tap/poolbar
```

### 直接下载

前往 [GitHub Releases](https://github.com/sm1ee/PoolBar/releases) 下载最新的通用架构（`arm64` + `x86_64`）镜像 `PoolBar-<version>.dmg`，打开后将 **PoolBar.app** 拖入 **Applications**。

> 需要 **macOS 13 (Ventura)** 及以上版本。应用内置 `Check for Updates…` 自动检测 GitHub Releases 新版本。

---

## 负载均衡与代理支持（`EasyCLIProxyAPI` / `CLIProxyAPI` & `codex-lb`）

PoolBar 将独立的 Direct 账号与代理池后端统一至同一个原生菜单栏中，直接替代单独运行的 [CLIProxyAPI-Statusbar](https://github.com/sm1ee/CLIProxyAPI-Statusbar) 与 [codex-lb-statusbar](https://github.com/sm1ee/codex-lb-statusbar)：

| 后端服务 | 自动检测与认证 | 支持的账号控制与功能 |
| --- | --- | --- |
| **EasyCLIProxyAPI** (`CLIProxyAPI`) | 自动扫描 `:9317` 或粘贴任意 URL 自动识别（支持 `https://host/cpa` 子路径反代），会话过期自动重登 | 多服务商共享池额度（Claude, Codex, Copilot, Antigravity, Gemini, Grok, Kimi, Qwen, Z.ai, 额度插件）、路由优先级切换（`Normal`, `Priority +1`, `Priority -1`）、暂停/恢复、冷却重置（`Reset All Cooldowns`）、Claude `cedar_ember` 重置额度核销、服务端 OAuth 重新登录、统一用量图表 |
| **[codex-lb](https://github.com/Soju06/codex-lb)** | 自动扫描 `:2455` / `:8000` 或粘贴任意 URL 自动识别，支持 **Admin** / **Guest** / **2FA TOTP** 与会话自动重登 | OpenAI/Codex `5h` 与 `Weekly` 共享池额度、路由策略切换（`Normal`, `Burn first`, `Preserve`）、安全作业认证徽章、暂停/恢复、Limit warm-up 开关、实时限流重置额度探测与使用（`↺ N resets`）、服务端 OAuth 重新登录、用量统计 |

- **一键迁移**：点击 `Import Existing` 即可自动导入 `CLIProxyAPI-Statusbar` 与 `codex-lb-statusbar` 中已保存的服务器地址和角色。
- **多实例并存**：支持同时连接多个 `EasyCLIProxyAPI` 和 `codex-lb` 服务器以及 Direct / 本地 CLI 账号，并自动去重。

---

## 内置支持 13 家服务商

<p align="center">
  <img src="../../assets/providers-grid.png" alt="13 家内置服务商官方矢量图标" width="696">
</p>

| 服务商 | Direct 登录 | 本地 CLI / Agent 工具自动导入 | 负载均衡 | 监控额度与操作 |
| --- | --- | --- | --- | --- |
| **Claude (Anthropic)** | 浏览器 OAuth (PKCE) | Claude Code, OMP, Hermes, Pi | EasyCLIProxyAPI | `Ultra` / `Max` / `Pro` / `Team`、`5h`、`Weekly`、`Fable / Mythos`、`cedar_ember` 重置额度（`1 full` / `1 fable`） |
| **Codex / ChatGPT (OpenAI)** | 浏览器 OAuth (PKCE) | `~/.codex/auth.json`, OMP, Hermes, Pi | `codex-lb`, EasyCLIProxyAPI | `5h` / `Weekly` 额度、重置额度（`N resets`）、`Burn first` / `Preserve` 路由、warm-up 开关 |
| **OpenCode Go** | API Key | `~/.local/share/opencode/auth.json`, OMP, Hermes, Pi | — | 通过 `/zen/go/v1/usage` 实时获取 `5h` / `Weekly` / `Monthly` 额度，并按月结周期自动合并重复 Key |
| **Devin (Cognition)** | API Key | OMP (`~/.omp/agent/agent.db`), Devin CLI | — | 同步 OMP 中的 `Daily` / `Weekly` 与 Flow/Prompt 额度，或通过 Devin API 读取 ACU |
| **GitHub Copilot** | Device Flow | `~/.config/github-copilot/`, Hermes, Pi | EasyCLIProxyAPI | `Premium`、`Chat`、`Completions` |
| **Antigravity (`agy`) & Gemini** | EasyCLIProxyAPI / CLI | `~/.gemini/oauth_creds.json` | EasyCLIProxyAPI | `retrieveUserQuotaSummary` 与插件额度 |
| **Grok (xAI)** | Device Flow | — | EasyCLIProxyAPI | 账单与滚动窗口额度 |
| **Kimi (Moonshot)** | Device Flow | `~/.kimi/` | EasyCLIProxyAPI | `5h`、`Weekly`、`Monthly` |
| **Qwen** | — | `~/.qwen/` | EasyCLIProxyAPI | 通过 CLI 或 EasyCLIProxyAPI 监控额度 |
| **Z.ai / ZCode (GLM)** | API Key | `~/.agents/.glm.env`, 环境变量 | EasyCLIProxyAPI | `5h`、`Weekly`、`MCP Monthly` |
| **OpenRouter** | API Key | OpenCode, OMP, Hermes, Pi | — | Key 额度上限、已用金额与每日免费请求余量 |
| **DeepSeek** | API Key | OMP, Hermes, Pi | — | 实时余额（`USD` / `CNY`） |

---

## 菜单栏样式与交互

<p align="center">
  <img src="../../assets/menubar-styles.png" alt="PoolBar 菜单栏显示模式" width="560">
</p>

- **5 种显示样式 + 一键预设（`Minimal`, `Balanced`, `Power User`）** — 包含适配刘海屏的 **`Compact (per provider)`**、带分段进度条与瓶颈标签（`5h`, `W`, `F`）的 **`Per account + name`**，以及可选的实时 **用量迷你趋势图（Sparkline）**。
- **点击服务商分区直达** — 直接点击菜单栏中对应服务商区域，弹窗会自动定位在该区域正下方并将对应账号置顶。
- **悬停完整文本气泡** — 鼠标悬停在被省略的账号名称或副标题上时，立即弹出完整名称与说明。
- **智能异常筛选与去重** — 一键只看需关注账号（余量 `<30%`、耗尽、冷却、暂停或异常），并显示清晰的 **`Show all`** 提示条；自动对 Direct 与代理池之间的重叠账号去重。

---

## 零输入配置与后台用量扫描

<p align="center">
  <img src="../../assets/settings-sources.png" alt="PoolBar 设置 — Sources 界面" width="580">
</p>

- **一键 `Auto-Detect` & `Import CLI`** — 自动发现 **Codex CLI**、**Claude Code**、**OMP**、**Hermes**（含多 profile）、**Pi**、**OpenCode**、**Devin CLI**、**GitHub Copilot**、**Gemini CLI**、**Kimi**、**Qwen**、**Z.ai** 本地凭证，并扫描本地端口（`:9317`, `:2455`, `:8000`）。
- **后台增量用量扫描器** — 基于文件偏移量游标异步扫描 Claude Code、Codex CLI、OMP（`client_usage`）与 Hermes（`state.db` `sessions`）日志，首次索引后增量更新仅需约 0.3 秒，绝不阻塞刷新。
- **实时服务故障监控与快捷键** — 后台监控 `status.claude.com`、`status.openai.com`、`githubstatus.com`，异常时在弹窗顶部展示可点击横幅并发送原生通知；随时按 `⌥⌘P` 呼出（无需辅助功能权限）。

---

## 安全与隐私

- **告别更新后的钥匙串弹窗轰炸** — PoolBar 将自身 OAuth Token 与服务器密码存储在仅限当前用户可读写的 `~/Library/Application Support/PoolBar/credentials.json`（权限 `0600`，目录 `0700`），自签名版本更新时不会再反复弹出 macOS 钥匙串确认框。
- **绝不破坏其他 CLI 的登录态** — 从其他 CLI / Agent 工具导入的凭证按只读共享处理，过期时仅从源文件重新同步，绝不私自刷新一次性 refresh token 导致原工具掉线。
- **不读取其他应用的钥匙串** — 本地导入仅读取标准用户配置文件与会话数据库，从不访问其他应用的钥匙串条目。

---

## 从源码构建

```bash
chmod +x build.sh build-dmg.sh
./build.sh            # 本机架构构建 -> build/PoolBar.app
./build-dmg.sh        # 通用架构 (arm64 + x86_64) DMG + SHA256SUMS -> dist/
```
