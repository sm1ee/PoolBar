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

## 로드밸런서 및 프록시 지원 (`EasyCLIProxyAPI` / `CLIProxyAPI` & `codex-lb`)

PoolBar는 단독 Direct 계정과 풀링된 서버 백엔드를 하나의 네이티브 메뉴바 앱으로 통합합니다. 별도의 [CLIProxyAPI-Statusbar](https://github.com/sm1ee/CLIProxyAPI-Statusbar)와 [codex-lb-statusbar](https://github.com/sm1ee/codex-lb-statusbar)를 하나로 대체할 수 있습니다.

| 백엔드 | 자동 감지 및 인증 | 지원 계정 제어 및 기능 |
| --- | --- | --- |
| **EasyCLIProxyAPI** (`CLIProxyAPI`) | `:9317` 자동 탐색 또는 URL 붙여넣기 자동 판별(`https://host/cpa` 같은 하위 경로 포함), 세션 만료 시 자동 재로그인 | 멀티 프로바이더 풀 쿼터(Claude, Codex, Copilot, Antigravity, Gemini, Grok, Kimi, Qwen, Z.ai, 쿼터 플러그인), 라우팅 우선순위 순환(`Normal`, `Priority +1`, `Priority -1`), 일시정지/재개, 쿨다운 초기화(`Reset All Cooldowns`), Claude `cedar_ember` 리셋 크레딧 사용, 서버 OAuth 재인증, 통합 사용량 차트 |
| **[codex-lb](https://github.com/Soju06/codex-lb)** | `:2455` / `:8000` 자동 탐색 또는 URL 자동 판별, **Admin** / **Guest** / **2FA TOTP** 및 세션 자동 재로그인 지원 | OpenAI/Codex `5h` · `Weekly` 풀 쿼터, 라우팅 정책 순환(`Normal`, `Burn first`, `Preserve`), 보안 작업 인증 배지, 일시정지/재개, Limit warm-up 토글, 실시간 리셋 크레딧 조회 및 사용(`↺ N resets`), 서버 OAuth 재인증, 사용량 차트 |

- **원클릭 마이그레이션**: `Import Existing`으로 기존 `CLIProxyAPI-Statusbar` / `codex-lb-statusbar`에 저장된 서버 URL과 역할을 바로 불러옵니다.
- **멀티 서버 동시 연결**: 여러 대의 `EasyCLIProxyAPI`와 `codex-lb` 서버를 Direct·로컬 CLI 계정과 함께 연결해도 동일 계정은 자동으로 중복 제거됩니다.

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
- **전역 단축키 및 알림** — 접근성 권한 없이 어디서나 `⌥⌘P`로 메뉴를 열 수 있으며, 잔여량 부족(`<30%` / `<10%`), 리셋 크레딧 만료 임박, 서비스 장애 발생 시 네이티브 알림을 보냅니다.

---

## 보안 및 프라이버시

- **업데이트 시 키체인 반복 팝업 제거** — OAuth 토큰과 서버 비밀번호는 사용자 전용 권한(`0600`, 디렉터리 `0700`)의 `~/Library/Application Support/PoolBar/credentials.json`에 저장되어, ad-hoc 서명 업데이트마다 macOS 키체인 "항상 허용" 팝업이 반복되지 않습니다.
- **타 CLI 토큰 안전 동기화** — Codex CLI, Claude Code, OpenCode, OMP, Hermes, Pi, Kimi에서 가져온 자격증명은 읽기 전용 공유 토큰으로 취급해 원본 파일에서만 재동기화하며, 일회용 refresh token을 임의로 회전해 기존 CLI를 로그아웃시키지 않습니다.
- **타 앱 키체인 미접근** — 로컬 CLI 임포트는 표준 사용자 소유 설정/세션 파일만 읽으며 다른 앱의 키체인 항목에는 절대 접근하지 않습니다.

---

## 소스에서 빌드

```bash
chmod +x build.sh build-dmg.sh
./build.sh            # 네이티브 릴리스 빌드 -> build/PoolBar.app
./build-dmg.sh        # 유니버설 (arm64 + x86_64) DMG + SHA256SUMS -> dist/
```

회귀 테스트 실행:

```bash
xcrun swiftc -O -parse-as-library \
  PoolBarCore.swift LocalUsageScanner.swift ProviderStatusMonitor.swift \
  DirectAuthService.swift SourceClients.swift PoolBarTests.swift \
  -framework AppKit -framework Security -framework CryptoKit -lsqlite3 \
  -o build/poolbar-tests && ./build/poolbar-tests
```
