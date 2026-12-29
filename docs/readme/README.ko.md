<p align="center">
  <img src="../../assets/icon.png" width="76" alt="PoolBar 앱 아이콘" />
</p>

<h1 align="center">PoolBar</h1>

<p align="center">
  <strong>AI 코딩 구독 쿼터, 소진 페이스, 로컬 사용량, 장애 현황, 리셋 크레딧을 한눈에 관리하는 macOS 네이티브 메뉴바 앱</strong><br/>
  직접 OAuth 로그인 · 로컬 CLI (Claude, Codex, OMP, Hermes, Pi, OpenCode, Devin) · EasyCLIProxyAPI (CLIProxyAPI) · codex-lb
</p>

<p align="center">
  <a href="https://github.com/sm1ee/PoolBar/releases/latest"><img src="https://img.shields.io/github/v/release/sm1ee/PoolBar?style=flat-square&label=release&color=d4a017&labelColor=1c1c1c" alt="Release" /></a>
  <img src="https://img.shields.io/badge/lang-Swift-orange?style=flat-square&logo=swift" alt="Swift" />
  <a href="https://github.com/sm1ee/PoolBar/releases/latest"><img src="https://img.shields.io/badge/platform-macOS_13+-blue?style=flat-square&logo=apple" alt="macOS 13+" /></a>
  <a href="https://github.com/sm1ee/homebrew-tap"><img src="https://img.shields.io/badge/homebrew-cask-fbb040?style=flat-square&logo=homebrew" alt="Homebrew Cask" /></a>
</p>

<p align="center">
  <a href="../../README.md">English</a> ·
  <strong>한국어</strong> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <img src="../../assets/poolbar.png" alt="PoolBar 메뉴바 및 팝오버 미리보기" width="430">
</p>

---

## 설치

### Homebrew

```bash
brew install --cask sm1ee/tap/poolbar
```

### 직접 다운로드

[GitHub Releases](https://github.com/sm1ee/PoolBar/releases)에서 최신 유니버설(`arm64` + `x86_64`) 디스크 이미지(`PoolBar-<version>.dmg`)를 내려받아 **PoolBar.app**을 **응용 프로그램(Applications)** 폴더로 드래그하세요.

> **macOS 13 (Ventura)** 이상이 필요합니다. 앱 내 `Check for Updates…`로 GitHub Releases 기준 업데이트를 바로 확인할 수 있습니다.

---

## 로드밸런서 및 프록시 지원

PoolBar는 단독 Direct 계정과 풀링된 서버 백엔드를 하나의 네이티브 메뉴바 앱으로 통합합니다. 별도의 [CLIProxyAPI-Statusbar](https://github.com/sm1ee/CLIProxyAPI-Statusbar)와 [codex-lb-statusbar](https://github.com/sm1ee/codex-lb-statusbar)를 하나로 대체할 수 있습니다.

| 백엔드 | 자동 감지 및 인증 | 지원 계정 제어 및 기능 |
| --- | --- | --- |
| **EasyCLIProxyAPI** (`CLIProxyAPI`) | `:9317` 자동 탐색 또는 URL 붙여넣기 자동 판별(`https://host/cpa` 같은 하위 경로 포함), 세션 만료 시 자동 재로그인 | 멀티 프로바이더 풀 쿼터(Claude, Codex, Copilot, Antigravity, Gemini, Grok, Kimi, Qwen, Z.ai, 쿼터 플러그인), 라우팅 우선순위 순환(`Normal`, `Priority +1`, `Priority -1`), 일시정지/재개, 계정별 쿨다운 초기화, Claude `cedar_ember` 리셋 크레딧 사용, 서버 OAuth 재인증, 통합 사용량 차트 |
| **[codex-lb](https://github.com/Soju06/codex-lb)** | `:2455` / `:8000` 자동 탐색 또는 URL 자동 판별, **Admin** / **Guest** / **2FA TOTP** 및 세션 자동 재로그인 지원 | OpenAI/Codex `5h` · `Weekly` 풀 쿼터, 라우팅 정책 순환(`Normal`, `Burn first`, `Preserve`), 보안 작업 인증 배지, 일시정지/재개, Limit warm-up 토글, 실시간 리셋 크레딧 조회 및 사용(`↺ N resets`), 서버 OAuth 재인증, 사용량 차트 |

- **원클릭 마이그레이션**: `Import Existing`으로 기존 `CLIProxyAPI-Statusbar` / `codex-lb-statusbar`에 저장된 서버 URL과 역할을 바로 불러옵니다.
- **멀티 서버 동시 연결**: 여러 대의 `EasyCLIProxyAPI`와 `codex-lb` 서버를 Direct·로컬 CLI 계정과 함께 연결해도 동일 계정은 자동으로 중복 제거됩니다.

### 읽기 전용 연동

**Settings → Sources → Load Balancers & Proxies → + Add Server**에서 유형을 직접 선택하고 **Test Connection**으로 확인합니다. 서버 기본 주소에는 리버스 프록시 경로까지 포함합니다. 키는 전용 입력란에 넣고 로컬 컴퓨터 밖으로 키를 보낼 때는 HTTPS를 사용합니다.

| 소스 | 설정 | 표시 항목 |
| --- | --- | --- |
| [CC Switch](https://github.com/farion1231/cc-switch) | **Auto-Detect** 또는 로컬 DB 경로 `~/.cc-switch/cc-switch.db` | 프록시 요청 수, 토큰, 비용, 실패 건수, 차트와 공급자·모델별 내역. 가져온 CLI 세션과 일별 보관 통계는 제외합니다. |
| [OmniRoute](https://github.com/cheaper-inference/OmniRoute) | 기본 포트 20128, API 키 | **Allow Usage Command**로 키 한도와 공급자별 캐시 잔량을 조회합니다. **QUOTA_SELF_PANEL**과 **self:usage** 권한이 있으면 키별 요청·실패·비용과 공급자·모델·UTC 일자별 내역도 표시합니다. 두 조회는 각각 동작합니다. |
| [9router](https://github.com/decolua/9router) | 기본 포트 20128, `/api/usage/stats` 직접 조회 권한 | 계정·공급자·모델별 요청, 토큰, 비용. 차트 API를 사용할 수 있으면 24시간은 시간별로, 7일·30일은 서버 날짜별로 표시합니다. 대시보드 로그인은 지원하지 않습니다. 기존 접근 제한은 유지하세요. |
| [LiteLLM](https://github.com/BerriAI/litellm) | 기본 포트 4000, 가상 키 | `/key/info`에서 키 지출, 기간별 예산 잔량과 갱신 시각을 조회합니다. `/key/spend/report`가 허용되면 UTC 기준 오늘 또는 오늘을 포함한 7일·30일의 모델별 비용과 토큰을 표시합니다. 요청 수가 없고 날짜 기준이 달라 전체 합계에서 제외합니다. |
| [opencodex](https://github.com/lidge-jun/opencodex) | 기본 포트 10100, 관리 API 토큰 | `/api/quota-pool`에서 캐시된 계정 상태·플랜·잔량을 조회합니다. 기간 지정이 가능하면 공급자·모델·계정 로그 라벨·날짜별 사용량을 표시합니다. 24시간·7일 차트는 API가 지원할 때 표시합니다. 계정 참조값과 로그 라벨은 따로 관리합니다. |

메뉴 막대의 **Gateway Usage…**에서 소스와 기간을 선택하거나 `poolbar usage --days 7 --json`의 `gateway_reports`를 확인하세요. 분류별 내역은 같은 트래픽을 여러 기준으로 보여 주므로 합계에는 `total`을 사용하세요. 소스 상태는 `poolbar health --cached`, 한도는 `poolbar status --cached`에서 확인할 수 있습니다.

다섯 연동은 모의 데이터로 검증한 실험 기능입니다. 과거 통계는 계정 수에 포함하지 않습니다. 같은 요청이 두 프록시를 거치면 한 곳만 활성화해 중복 집계를 피하세요. 성공·실패 건수가 없는 통계는 CLI JSON에서 해당 건수와 오류율을 생략합니다.

---

## CLI 및 에이전트 JSON 출력

`PoolBar` 앱 바이너리에는 터미널과 AI 에이전트를 위한 CLI가 함께 들어 있습니다. `poolbar pause`, `poolbar resume`, `poolbar reset`을 뺀 모든 명령은 읽기 전용입니다. GUI와 같은 계정 모델, 쿼터 캐시, 프로세스 간 OAuth 갱신 잠금을 공유하므로 에이전트가 인증 정보를 복제하거나 refresh token 충돌을 일으키지 않고 라우팅 판단에 필요한 상태를 조회할 수 있습니다.

Homebrew로 설치하면 `poolbar` 명령이 PATH에 자동으로 잡힙니다. DMG로 설치했다면 **설정 → Agents → Install Command**를 누르거나 직접 링크하면 됩니다.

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

| 명령어 | 용도 |
| --- | --- |
| `poolbar status` | 계정 쿼터 표 출력, `--json` 추가 시 에이전트용 구조화 출력 |
| `poolbar accounts` | 계정 인벤토리, 상태, 소스, 라우팅 정책, 쿼터 윈도우 조회 |
| `poolbar usage --days 1\|7\|30` | 선택 기간의 요청/토큰/비용 개요와 계정별 사용량 조회 |
| `poolbar health` | Direct·서버 연결 상태와 프로바이더 장애 상태 조회 |
| `poolbar refresh` | 쿼터를 강제 갱신하고 공유 런타임 캐시 업데이트 |
| `poolbar watch` | 연속 터미널 모니터, JSON 모드에서는 newline-delimited JSON 출력 |
| `poolbar pause` / `poolbar resume` | codex-lb 계정 하나를 일시정지/재개 상태로 맞춤. `--yes`가 없으면 미리보기만 함 |
| `poolbar reset` | 계정의 리셋 크레딧 1개 사용. `--yes`를 붙이고 한도를 99% 이상 썼을 때만 동작 |

JSON 출력에는 `cache.fetched_at`, `cache.age_seconds`, `cache.stale`이 포함되므로 에이전트가 데이터 신선도를 스스로 판단할 수 있습니다. 최신 데이터가 필요하면 `--refresh`, 네트워크 요청을 완전히 막으려면 `--cached`를 사용하세요. CLI는 OAuth 토큰, API 키, 비밀번호, 쿠키 등 인증 정보를 절대 출력하지 않습니다. `poolbar pause`, `poolbar resume`, `poolbar reset`을 빼면 계정 상태와 라우팅은 읽기 전용이며, 라이브 새로고침은 공유 캐시를 갱신하고 필요한 경우 GUI와 같은 프로세스 간 잠금 아래에서 PoolBar 소유 OAuth 토큰만 회전할 수 있습니다.


### codex-lb 계정 일시정지·재개

`poolbar pause`와 `poolbar resume`은 codex-lb 계정 하나를 고른 상태로 맞춥니다. 상태를 뒤집지 않습니다.

- `--yes`가 없으면 무엇이 바뀔지와 실행할 명령만 보여 주고 아무것도 바꾸지 않습니다.
- 이미 그 상태인 계정은 요청 없이 성공으로 끝납니다.
- 이름이 여러 계정에 맞으면(예: Claude와 Codex에 같은 이메일 계정) 고르지 않고 거부합니다. `--provider codex`를 붙이거나 `id`를 쓰세요.
- `--yes`로 바꾼 뒤에는 서버에서 계정을 다시 읽어 확인하고, 원하는 상태가 아니면 0이 아닌 종료 코드로 끝납니다. `--json`의 `result`는 `preview`, `unchanged`, `changed`, `refused`, `failed`, `unverified` 중 하나이고 `was_paused`, `paused`, `verified`를 함께 돌려줍니다.

```bash
poolbar resume --account dev@example.com --provider codex --json
```

### 리셋 크레딧

사용한 리셋 크레딧은 되돌릴 수 없고, AI 에이전트가 묻지 않고 써 버린 사례도 있습니다. 그래서 `poolbar reset`은 엄격하게 동작합니다.

- `--yes`가 없으면 아무것도 쓰지 않습니다. 계정, 크레딧, 한도별 사용률, 한도가 저절로 리셋되는 시각, 그리고 크레딧을 쓸 때 실행할 전체 명령을 보여 줍니다.
- `--yes`는 계정 `id`와 `--credit`을 함께 넣어야 동작합니다. 그래서 허락은 항상 화면에서 본 계정과 크레딧에만 적용됩니다.
- 실행할 때마다 그 계정의 한도를 다시 읽고, 읽지 못하면 거부합니다. 캐시에 있는 값으로는 판단하지 않습니다. codex-lb는 예외입니다. 서버가 마지막으로 읽은 값을 돌려주고, 그 값이 언제 것인지는 알려 주지 않습니다.
- 크레딧이 초기화하는 한도 중 가장 긴 한도를 99% 이상 쓰지 않았으면 거부합니다. 주간 한도까지 초기화하는 크레딧은 5시간 한도만 다 썼다고 사용할 수 없습니다. 이 검사를 끄는 옵션은 없습니다.
- 같은 계정에는 한 시간에 한 번만 크레딧을 요청합니다. 그래서 명령을 다시 실행해도 두 번째 크레딧을 쓰지 않습니다.

```bash
poolbar reset --account dev@example.com
```

`--account`에는 `poolbar status --json`에 나오는 `id`나 이름을 넣습니다. 두 프로바이더에 같은 이름이 있으면 `--provider`를 함께 씁니다. 계정에 크레딧 종류가 여러 개면 `--credit`(`full`, `weekly`, `fable`, `5h`, `quota`)으로 고릅니다. 크레딧을 쓰려면 마지막 줄에 나오는 명령을 실행하세요. 종료 코드는 미리보기와 사용 완료가 0, 거부와 실패가 1, 잘못된 인자가 2입니다. 앱의 리셋 버튼에는 이 검사가 없고, 대신 크레딧을 쓰기 전에 확인 창이 나옵니다.

아래 스킬은 에이전트에게 먼저 물어보라고 지시하지만, 지시일 뿐 잠금장치는 아닙니다. Claude Code가 `poolbar reset`을 실행하기 전에 자동 모드에서도 매번 묻게 하려면 `~/.claude/settings.json`에 이 규칙을 넣으세요. 일반적인 실행 방법은 모두 걸리지만, 명령을 스크립트 안에 숨기면 걸리지 않습니다.

```json
{ "permissions": { "ask": ["Bash(*poolbar reset *)"] } }
```

### 에이전트 스킬

PoolBar에는 [에이전트 스킬](../../skills/poolbar/SKILL.md)이 함께 들어 있습니다. 코딩 에이전트가 길거나 비싼 작업 전에 `poolbar status --json`으로 쿼터를 확인하고, 여유가 가장 많은 계정을 고르고, 곧 만료되는 리셋 크레딧을 알려주도록 가르칩니다. 리셋 크레딧은 사용자가 분명히 허락한 뒤에만, 허락 한 번에 하나씩 쓰게 합니다.

스킬은 유니버설 경로 `~/.agents/skills/poolbar`에 설치되고, Codex, Cursor, OpenCode, Gemini CLI, GitHub Copilot, Amp, Cline, Warp, Pi, Factory Droid, Kilo Code, Kimi Code CLI, Zed, OMP가 여기서 바로 읽습니다. 자체 스킬 폴더를 쓰는 에이전트(Claude Code, Hermes, Devin, Goose, Qwen Code, Kiro, ZCode)에는 심볼릭 링크로 연결됩니다. 폴더 위치가 `npx skills add -g`와 같아서 앱, `poolbar` 명령, `npx skills` 중 어느 쪽으로 설치해도 다른 쪽에서 관리할 수 있습니다. 직접 설치하기 전에는 아무것도 설치되지 않고, 이름이 `poolbar`인 다른 스킬이 이미 있으면 덮어쓰지 않습니다.

**앱에서:** 설정 → **Agents** → 사용하는 에이전트 체크 → **Install Skill**. 이 Mac에서 찾은 에이전트는 미리 선택돼 있습니다.

**터미널에서** 이 Mac에서 찾은 에이전트 전부에 설치:

```bash
poolbar skill install
```

지정한 에이전트에만 설치:

```bash
poolbar skill install --agent claude-code,hermes
```

`poolbar` 명령(`~/.local/bin/poolbar`)도 PATH에 함께 설치:

```bash
poolbar skill install --link-command
```

설치 상태 확인과 제거:

```bash
poolbar skill list
```

```bash
poolbar skill uninstall
```

**앱 없이** [skills](https://github.com/vercel-labs/skills) CLI로 같은 스킬을 설치합니다. `-g`를 빼면 현재 프로젝트 폴더에 설치되니 꼭 붙이세요.

```bash
npx skills add sm1ee/PoolBar -g
```

#### 업데이트

스킬에는 버전 번호가 있습니다. 설치한 뒤에는 PoolBar가 더 새 버전의 스킬을 담고 나오면 앱이 실행될 때 자동으로 바꿔 주므로, 앱을 업데이트하면 스킬도 맞는 버전이 됩니다. 이미 설치된 복사본만 바꾸고, 더 새 버전의 스킬을 옛 버전으로 되돌리지 않습니다. 설정 → Agents에서 끌 수 있고, **Update Skill**을 누르거나 아래 명령으로 직접 업데이트할 수도 있습니다.

```bash
poolbar skill update
```

`npx skills`로 설치했다면 아래 명령으로도 업데이트됩니다.

```bash
npx skills update -g
```

---

## 지원 프로바이더 (13종 기본 내장)

<p align="center">
  <img src="../../assets/providers-grid.png" alt="13개 내장 프로바이더 공식 벡터 아이콘" width="696">
</p>

| 프로바이더 | Direct 로그인 | 로컬 CLI / 하네스 자동 임포트 | 로드밸런서 | 추적 쿼터 및 기능 |
| --- | --- | --- | --- | --- |
| **Claude (Anthropic)** | 브라우저 OAuth (PKCE) | Claude Code, OMP, Hermes, Pi | EasyCLIProxyAPI | `Ultra` / `Max` / `Pro` / `Team` 등급, `5h`, `Weekly`, `Fable / Mythos`, 직접 `cedar_ember` 리셋 크레딧(`1 full` / `1 fable`) |
| **Codex / ChatGPT (OpenAI)** | 브라우저 OAuth (PKCE) | `~/.codex/auth.json`, OMP, Hermes, Pi | `codex-lb`, EasyCLIProxyAPI | `5h` / `Weekly` 쿼터, 직접 및 서버 리셋 크레딧(`N resets`), `Burn first` / `Preserve` 라우팅, warm-up 토글 |
| **OpenCode Go** | API 키 | `~/.local/share/opencode/auth.json`, OMP, Hermes, Pi | — | `/zen/go/v1/usage` 기반 `5h`, `Weekly`, `Monthly` 실시간 쿼터 + 동일 결제 주기 키 자동 중복 제거 |
| **Devin (Cognition)** | API 키 | OMP (`~/.omp/agent/agent.db`), Devin CLI | — | OMP `usage_history`의 `Daily` / `Weekly` 쿼터 및 Flow/Prompt 크레딧 동기화, 또는 Devin API ACU 조회 |
| **GitHub Copilot** | Device Flow | `~/.config/github-copilot/`, Hermes, Pi | EasyCLIProxyAPI | `Premium`, `Chat`, `Completions` 쿼터 |
| **Antigravity (`agy`) & Gemini** | EasyCLIProxyAPI / CLI | `~/.gemini/oauth_creds.json` | EasyCLIProxyAPI | `retrieveUserQuotaSummary` 버킷 및 플러그인 쿼터 |
| **Grok (xAI)** | Device Flow | — | EasyCLIProxyAPI | 빌링 및 롤링 쿼터 윈도우 |
| **Kimi (Moonshot)** | Device Flow | `~/.kimi/` | EasyCLIProxyAPI | `5h`, `Weekly`, `Monthly` 쿼터 |
| **Qwen** | — | `~/.qwen/` | EasyCLIProxyAPI | CLI 또는 EasyCLIProxyAPI 쿼터 추적 |
| **Z.ai / ZCode (GLM)** | API 키 | `~/.agents/.glm.env`, 환경변수 | EasyCLIProxyAPI | `5h`, `Weekly`, `MCP Monthly` 한도 |
| **OpenRouter** | API 키 | OpenCode, OMP, Hermes, Pi | — | 크레딧 한도, 사용액, 일일 무료 모델 요청 잔여량 |
| **DeepSeek** | API 키 | OMP, Hermes, Pi | — | 실시간 잔액(`USD` / `CNY`) |

---

## 메뉴바 모드 및 탐색

<p align="center">
  <img src="../../assets/menubar-styles.png" alt="PoolBar 메뉴바 표시 모드" width="560">
</p>

- **5가지 표시 스타일 + 원클릭 프리셋(`Minimal`, `Balanced`, `Power User`)** — 노치 친화적인 **`Compact (per provider)`**, 분할 `5h` / `Weekly`(또는 `Weekly` / `Fable`) 막대와 병목 태그(`5h`, `W`, `F`)를 표시하는 **`Per account + name`**, 실시간 **사용량 스파크라인** 지원.
- **프로바이더 클릭 점프** — 메뉴바에서 특정 프로바이더 구간을 클릭하면 해당 위치 바로 아래에 팝오버가 열리며 그 프로바이더 계정들이 맨 위에 고정 표시됩니다.
- **말줄임 호버 버블** — 잘린 계정명이나 서브타이틀에 마우스를 올리면 전체 텍스트가 즉시 툴팁 버블로 표시됩니다.
- **간소화 계정 카드** — 팝오버 헤더의 목록 버튼을 누르거나 **Settings → Status Bar → Cards → `Compact`**(`Minimal` 프리셋도 적용)를 고르면 팝오버 카드가 두 줄로 줄어 4개가 보이던 자리에 약 10개가 들어갑니다. `Normal` 라우팅은 숨기고 `Active` 상태는 초록 점으로 바꾸며, 서브타이틀·소스·요청 수는 툴팁으로, 사용량 차트는 한 줄 요약으로 바뀝니다. `codex-lb` 라우팅은 카드를 우클릭한 뒤 **Routing** 메뉴에서 바꿉니다.
- **막힌 한도 흐리게 표시** — 주간·월간 한도를 다 쓰면, 그 한도가 풀리기 전에 리셋되는 다른 한도(`5h`, `Fable / Mythos` 등)를 흐리게 표시해 막힌 계정의 남은 양이 쓸 수 있는 것처럼 보이지 않게 합니다.
- **스마트 Attention 필터 & 중복 제거** — 잔여량 30% 미만·소진·쿨다운·일시정지·오류 계정만 필터링하며, 숨겨진 정상 계정이 있을 때 한 번에 해제하는 **`Show all`** 배너를 표시합니다.
- **색상 모드 & 밝기** — `Full Color`, `Warnings Only`, `Usage Only`, `Monochrome`, 밝기 슬라이더, 계정/프로바이더별 메뉴바 표시 숨김 토글 제공.

---

## 입력 없는 1-클릭 설정 및 멀티 소스 관리

<p align="center">
  <img src="../../assets/settings-sources.png" alt="PoolBar 설정 — Sources 탭" width="580">
</p>

- **원클릭 `Auto-Detect` & `Import CLI`** — **Codex CLI**, **Claude Code**, **OMP (`~/.omp/agent/agent.db`)**, **Hermes (`~/.hermes/auth.json` + 프로필)**, **Pi (`~/.pi/agent/auth.json`)**, **OpenCode**, **Devin CLI**, **GitHub Copilot**, **Gemini CLI**, **Kimi**, **Qwen**, **Z.ai** 자격증명을 자동 탐색하고, 로컬 포트(`:9317`, `:2455`, `:8000`)에서 실행 중인 서버도 자동 감지합니다.
- **URL 자동 프로브** — `EasyCLIProxyAPI` 또는 `codex-lb` 주소를 붙여넣기만 하면 서버 종류, 버전, 인증 방식(`Admin` / `Guest` / `2FA TOTP`)을 자동 판별합니다.
- **실시간 팝오버 제어** — 메뉴를 닫지 않고 라우팅 우선순위/정책 순환, 일시정지/재개, `codex-lb` warm-up 토글, 쿨다운 초기화, 카드 하단 리셋 크레딧 사용(`↺ 1 full`, `↺ 1 fable`, `↺ 2 resets`), 사용량 기간(`24h` / `7d` / `30d`) 전환을 즉시 처리합니다.

---

## 백그라운드 사용량 스캐너 및 장애 모니터링

- **증분 로컬 CLI · OMP · Hermes 사용량 스캐너** — 파일 오프셋 커서 기반으로 Claude Code(`~/.claude/projects`, `~/.claude-*`, `~/.config/claude*`, `CLAUDE_CONFIG_DIR`), Codex CLI(`~/.codex*/sessions`, `CODEX_HOME`), OMP(`~/.omp/agent/agent.db` `client_usage`), Hermes(`~/.hermes/state.db` + 프로필 `sessions`) 로그를 메인 새로고침과 분리된 백그라운드에서 스캔합니다(초기 색인 후 재스캔 약 0.3초).
- **실시간 서비스 장애 모니터** — `status.claude.com`, `status.openai.com`, `githubstatus.com` 상태를 백그라운드로 확인해 팝오버 상단 클릭 배너와 macOS 알림으로 안내합니다.
- **전역 단축키 및 알림** — 접근성 권한 없이 어디서나 `⌥⌘P`로 메뉴를 열 수 있으며, 잔여량 부족(`<30%` / `<10%`, 한도 이름과 리셋 시각 포함), 리셋 크레딧 만료 임박, 서비스 장애 발생 시 네이티브 알림을 보냅니다. 메뉴바에 자리가 없어 아이콘이 보이지 않으면 Finder나 Spotlight에서 PoolBar를 다시 열어 설정으로 들어갈 수 있습니다.

---

## 보안 및 프라이버시

- **선택형 자격증명 저장소** — OAuth 토큰과 서버 비밀번호는 기본적으로 사용자 전용 보호 파일(`0600`, 디렉터리 `0700`, atomic write)에 저장해 unsigned/ad-hoc 빌드와의 호환성을 유지합니다. 안정적인 서명 릴리스를 사용하는 사용자는 설정에서 macOS 키체인 백엔드로 명시적 마이그레이션할 수 있습니다.
- **타 CLI 토큰 안전 동기화** — Codex CLI, Claude Code, OpenCode, OMP, Hermes, Pi, Kimi에서 가져온 자격증명은 읽기 전용 공유 토큰으로 취급해 원본 파일에서만 재동기화하며, 일회용 refresh token을 임의로 회전해 기존 CLI를 로그아웃시키지 않습니다.
- **프로세스 간 토큰 갱신 잠금** — GUI와 CLI는 계정별 `fcntl` 잠금으로 PoolBar 소유 OAuth refresh token 회전을 직렬화하고, 대기 후에는 먼저 갱신한 프로세스의 최신 자격증명을 다시 읽습니다.
- **검증된 업데이트 체인** — 업데이트는 일치하는 DMG 체크섬, 올바른 번들 식별자, strict 코드 서명 검증, 서명자 연속성을 요구합니다. `build.sh`가 로컬 `PoolBar Local Signing` 인증서로 서명한 앱은 체크섬, 번들, 서명을 똑같이 검사한 ad-hoc 릴리스를 받고, PoolBar가 앱을 교체하기 전에 같은 인증서로 다시 서명합니다. Apple Developer ID 판정은 업데이트에 임베드된 인증서 존재 여부가 아니라 고정된 Apple 루트까지 실제 `SecTrust` 평가가 성공한 경우에만 허용합니다.
- **타 앱 키체인 미접근** — 로컬 CLI 임포트는 표준 사용자 소유 설정/세션 파일만 읽으며 다른 앱의 키체인 항목에는 절대 접근하지 않습니다.

---

## 소스에서 빌드

```bash
chmod +x build.sh build-dmg.sh
./build.sh            # 네이티브 릴리스 빌드 -> build/PoolBar.app
./build-dmg.sh        # 유니버설 (arm64 + x86_64) DMG + SHA256SUMS -> dist/
```

회귀 테스트 실행. 스크립트는 릴리스 최적화를 유지하면서 assertion을 명시적으로 켜므로 최적화 빌드에서 검사가 조용히 제거되지 않습니다:

```bash
./test.sh
```
