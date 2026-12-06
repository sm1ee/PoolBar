<p align="center">
  <img src="../../assets/icon.png" width="76" alt="Icono de PoolBar" />
</p>

<h1 align="center">PoolBar</h1>

<p align="center">
  <strong>Aplicación nativa y ligera en la barra de menús de macOS para supervisar y gestionar cuotas de IA, ritmo de consumo, gasto local, incidencias y créditos de reinicio</strong><br/>
  Direct OAuth · CLIs locales (Claude, Codex, OMP, Hermes, Pi, OpenCode, Devin) · EasyCLIProxyAPI (CLIProxyAPI) · codex-lb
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
  <a href="README.zh-CN.md">简体中文</a> ·
  <strong>Español</strong>
</p>

<p align="center">
  <img src="../../assets/poolbar.png" alt="Vista previa de la barra de menús y popover de PoolBar" width="430">
</p>

---

## Instalación

### Homebrew

```bash
brew install --cask sm1ee/tap/poolbar
```

### Descarga directa

Descarga la última imagen de disco universal (`arm64` + `x86_64`) desde [GitHub Releases](https://github.com/sm1ee/PoolBar/releases), abre `PoolBar-<version>.dmg` y arrastra **PoolBar.app** a **Aplicaciones**.

> Requiere **macOS 13 (Ventura)** o posterior. PoolBar incluye comprobación de actualizaciones integrada (`Check for Updates…`) desde GitHub Releases.

---

## Soporte para balanceadores y proxies (`EasyCLIProxyAPI` / `CLIProxyAPI` y `codex-lb`)

PoolBar unifica cuentas directas y backends de pool en una sola app nativa, reemplazando las apps separadas [CLIProxyAPI-Statusbar](https://github.com/sm1ee/CLIProxyAPI-Statusbar) y [codex-lb-statusbar](https://github.com/sm1ee/codex-lb-statusbar):

| Backend | Autodetección y autenticación | Controles de cuenta y funciones soportadas |
| --- | --- | --- |
| **EasyCLIProxyAPI** (`CLIProxyAPI`) | Autodetecta `:9317` o analiza cualquier URL pegada (incluyendo subrutas como `https://host/cpa`); re-login automático de sesión | Cuotas multi-proveedor (Claude, Codex, Copilot, Antigravity, Gemini, Grok, Kimi, Qwen, Z.ai y plugins), cambio de prioridad de enrutamiento (`Normal`, `Priority +1`, `Priority -1`), pausar/reanudar, reinicio de cooldowns (`Reset All Cooldowns`), créditos de reinicio `cedar_ember` de Claude, re-autenticación OAuth y gráficos de uso unificados |
| **[codex-lb](https://github.com/Soju06/codex-lb)** | Autodetecta `:2455` / `:8000` o analiza cualquier URL; soporta **Admin**, **Guest** y **2FA TOTP** con re-login automático | Cuotas `5h` y `Weekly` de OpenAI/Codex, cambio de política (`Normal`, `Burn first`, `Preserve`), insignia de verificación, pausar/reanudar, interruptor de warm-up, consulta y canje en vivo de créditos de reinicio (`↺ N resets`), re-autenticación OAuth y resumen de uso |

- **Migración en 1 clic**: `Import Existing` importa automáticamente las URLs y roles guardados de `CLIProxyAPI-Statusbar` y `codex-lb-statusbar`.
- **Múltiples servidores a la vez**: conecta varias instancias de `EasyCLIProxyAPI` y `codex-lb` junto con cuentas directas y CLI locales con deduplicación automática.

---

## Proveedores compatibles (13 integrados)

<p align="center">
  <img src="../../assets/providers-grid.png" alt="13 proveedores integrados con iconos vectoriales oficiales" width="696">
</p>

| Proveedor | Inicio directo | Auto-importación CLI / Harness | Balanceador | Cuotas y acciones |
| --- | --- | --- | --- | --- |
| **Claude (Anthropic)** | OAuth en navegador (PKCE) | Claude Code, OMP, Hermes, Pi | EasyCLIProxyAPI | Planes `Ultra` / `Max` / `Pro` / `Team`, `5h`, `Weekly`, `Fable / Mythos`, créditos de reinicio `cedar_ember` (`1 full` / `1 fable`) |
| **Codex / ChatGPT (OpenAI)** | OAuth en navegador (PKCE) | `~/.codex/auth.json`, OMP, Hermes, Pi | `codex-lb`, EasyCLIProxyAPI | Cuotas `5h` / `Weekly`, créditos de reinicio (`N resets`), enrutamiento `Burn first` / `Preserve`, warm-up |
| **OpenCode Go** | API Key | `~/.local/share/opencode/auth.json`, OMP, Hermes, Pi | — | Límites `5h`, `Weekly` y `Monthly` en tiempo real vía `/zen/go/v1/usage` con deduplicación por ciclo mensual |
| **Devin (Cognition)** | API Key | OMP (`~/.omp/agent/agent.db`), Devin CLI | — | Cuotas `Daily` / `Weekly` y créditos Flow/Prompt desde OMP, o consumo ACU vía API de Devin |
| **GitHub Copilot** | Device Flow | `~/.config/github-copilot/`, Hermes, Pi | EasyCLIProxyAPI | `Premium`, `Chat` y `Completions` |
| **Antigravity (`agy`) y Gemini** | EasyCLIProxyAPI / CLI | `~/.gemini/oauth_creds.json` | EasyCLIProxyAPI | Buckets `retrieveUserQuotaSummary` y plugins |
| **Grok (xAI)** | Device Flow | — | EasyCLIProxyAPI | Facturación y ventanas móviles |
| **Kimi (Moonshot)** | Device Flow | `~/.kimi/` | EasyCLIProxyAPI | `5h`, `Weekly` y `Monthly` |
| **Qwen** | — | `~/.qwen/` | EasyCLIProxyAPI | Cuotas vía CLI o EasyCLIProxyAPI |
| **Z.ai / ZCode (GLM)** | API Key | `~/.agents/.glm.env`, env | EasyCLIProxyAPI | `5h`, `Weekly` y `MCP Monthly` |
| **OpenRouter** | API Key | OpenCode, OMP, Hermes, Pi | — | Límite de crédito, gasto y peticiones gratuitas diarias |
| **DeepSeek** | API Key | OMP, Hermes, Pi | — | Saldo en tiempo real (`USD` / `CNY`) |

---

## Modos de barra de menús y navegación

<p align="center">
  <img src="../../assets/menubar-styles.png" alt="Modos de barra de menús de PoolBar" width="560">
</p>

- **5 estilos + 3 ajustes rápidos (`Minimal`, `Balanced`, `Power User`)** — incluye **`Compact (per provider)`** ideal para pantallas con notch, **`Per account + name`** con barras divididas y etiquetas de cuello de botella (`5h`, `W`, `F`), y **sparkline de uso** opcional.
- **Salto directo por proveedor** — haz clic en cualquier sección de proveedor en la barra de menús para abrir el popover justo debajo con sus cuentas fijadas arriba.
- **Burbujas flotantes al pasar el cursor** — muestra el nombre completo y subtítulo de cualquier texto truncado al instante.
- **Filtro inteligente de atención y deduplicación** — filtra cuentas con problemas (`<30%`, agotadas, en cooldown, pausadas o con error) mostrando un banner **`Show all`** siempre que haya cuentas sanas ocultas.

---

## Configuración sin escribir y escáner en segundo plano

<p align="center">
  <img src="../../assets/settings-sources.png" alt="Configuración de PoolBar — pestaña Sources" width="580">
</p>

- **`Auto-Detect` e `Import CLI` en 1 clic** — descubre sesiones locales de **Codex CLI**, **Claude Code**, **OMP**, **Hermes** (y sus perfiles), **Pi**, **OpenCode**, **Devin CLI**, **GitHub Copilot**, **Gemini CLI**, **Kimi**, **Qwen** y **Z.ai**, además de servidores locales en `:9317`, `:2455` y `:8000`.
- **Escáner incremental de uso local** — analiza en segundo plano mediante cursores de archivo los registros de Claude Code, Codex CLI, OMP (`client_usage`) y Hermes (`state.db` `sessions`), actualizando en ~0.3s sin bloquear el refresco.
- **Monitor de incidencias y atajo global** — vigila `status.claude.com`, `status.openai.com` y `githubstatus.com` con banners interactivos y notificaciones nativas; abre PoolBar desde cualquier lugar con `⌥⌘P` (sin permisos de Accesibilidad).

---

## Seguridad y privacidad

- **Sin avisos repetitivos del Llavero en cada actualización** — PoolBar guarda sus propios tokens OAuth y contraseñas de servidor en `~/Library/Application Support/PoolBar/credentials.json` con permisos estrictos de usuario (`0600`, directorio `0700`), evitando los diálogos repetidos de macOS Keychain en compilaciones firmadas ad-hoc.
- **Nunca rota los tokens de otras CLIs** — las credenciales importadas de otras CLIs o harnesses se sincronizan en modo solo lectura desde sus archivos originales sin invalidar refresh tokens de un solo uso.
- **Sin acceso al Llavero de otras apps** — solo lee archivos estándar de configuración y sesiones del usuario.

---

## Compilar desde el código fuente

```bash
chmod +x build.sh build-dmg.sh
./build.sh            # compilación nativa -> build/PoolBar.app
./build-dmg.sh        # DMG universal (arm64 + x86_64) + SHA256SUMS -> dist/
```
