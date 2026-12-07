<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<p align="center">
  <img src="feather/assets/brand/dsh_feather.svg" width="88" height="88" alt="DSH Feather">
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  An ultra-lightweight Android mobile client — <code>12.54 MB</code> signed APK (<code>-94.4%</code> vs upstream), strictly 6 minimal permissions,<br>
  an on-demand <b>Schema-2 layered local runtime</b>, and Keystore-encrypted <b>SSH Tunnel / Direct HTTP</b> remote workflows.
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Latest Release" src="https://img.shields.io/github/v/release/mjyoke1111/dsh-Go?style=flat-square&color=415FF2&labelColor=1F2937&label=Release"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="APK 12.54 MB" src="https://img.shields.io/badge/APK-12.54%20MB%20(-94.4%25)-2563EB?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Android 8+ arm64" src="https://img.shields.io/badge/Android-8%2B%20arm64--v8a-0F766E?style=flat-square&logo=android&logoColor=white&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/Permissions-6%20Minimal-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="License AGPL-3.0" src="https://img.shields.io/badge/License-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

<p align="center">
  <a href="#why-dsh-feather-v2">Features</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#download--install">Download</a> ·
  <a href="#security--6-permission-audit">Security &amp; Permissions</a> ·
  <a href="#build-from-source-feather">Build</a> ·
  <a href="#verification-matrix">Verification</a> ·
  <a href="#license--acknowledgments">Credits</a>
</p>

> [!NOTE]
> **Attribution & Fork Notice (GNU AGPL-3.0)**: **DSH Feather** (`mjyoke1111/dsh-Go`) is an independent **AGPL-3.0** derivative of [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)), running and connecting to the open-source [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness).
> The primary app (`feather/`) is a clean-slate lightweight mobile rewrite shipping under its own package ID (`io.github.mjyoke1111.dsh_feather`) with 100% original AGPL-3.0 vector artwork, installing cleanly side-by-side with official DSH Go with full data isolation. See [CREDITS.md](CREDITS.md), [ASSETS.md](ASSETS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).

---

## Why DSH Feather v2

| Dimension | Upstream Baseline (`app/`) | DSH Feather v2 (`feather/` `v2.6.0`) |
| --- | --- | --- |
| **Release APK Size** | `222.71 MB` | **`12.54 MB`** (`13,153,581 B`, **`-94.4%`**; includes `57.8 KB` native Zstd+SHA-256 extractor & ART Baseline Profile) |
| **Android Permissions** | Accessibility, overlay, camera, voice, storage, etc. | **Strictly 6 minimal permissions** (`tools:node="remove"` blocks transitive merges; Play-Protect-clean) |
| **Local Linux / Node / DSH Runtime** | Bundled inside APK | **On-demand Schema-2 layered `r17`** (`~163 MB` fresh; **`~73 MB` / `-55.5%`** future engine-only deltas with atomic rollback) |
| **Signing & Upgrades** | Ephemeral dev signing | **Persistent RSA-2048 Release Keystore** (v2+v3; seamless in-place upgrades) |
| **Interface** | Glass/blur + companion mascot + voice | **Official DeepSeek / DSH Desktop flat UI** (WCAG AA contrast + `320px` zero-overflow verified) |
| **Automated Verification** | Upstream baseline | **`1,328 / 1,328` real-boundary tests passing** (incl. loopback SSH-2.0 E2E & real host-Linux JNI `.so` integration) |

### Highlights

- **Ultra-Light APK & On-Demand Schema-2 Layered Local Runtime (`r17`)**
  - The APK bundles only 5 tiny PRoot / Tawcroot arm64 helpers (~`0.25 MB`) plus our **`57.8 KB` compressed 16 KB-aligned native C/JNI fused SHA-256 + Zstandard + POSIX tar extractor** (`libfeather_extract.so`, linking only `libc.so`), built with Dart `--obfuscate --split-debug-info`, R8 shrinking, and an embedded ART Baseline Profile (`baseline.prof`).
  - When you want on-device agent execution, tap once to fetch the pinned **Schema-2 layered [`runtime-arm64-v8a-r17`](https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r17)** (`base` `89.63 MiB` Ubuntu 24.04 + Node.js `24.22.1`; `engine` `73.26 MiB` DSH `0.2.2-rc.1` + 3 upstream SSE fixes; `162.89 MiB` / `~163 MB` fresh install, 8 MiB low-RAM decode window). Supports **4–6 worker HTTP `Range` segmented resume** and **single-pass fused FIPS 180-4 SHA-256 verification** with zero extra flash I/O. Future DSH engine upgrades reuse the installed base layer — **downloading only `~73 MB` (`55.5%` / `91.47 MiB` saved, `2.14×` faster extraction)** with atomic `.old` backup rollback. Remote-only users never need to download the local runtime.
- **Official DeepSeek / DSH Desktop UI & Desktop-Class Power Workflows**
  - **Calm, zero-clutter flat design**: Matte Pure Paper light (`#FFFFFF` / `#F7F8FA`) and DeepSeek Charcoal dark (`#13151A` / `#1A1D24`) themes, 1px hairlines, zero blur/glow/shadow, instant launch into chat — verified across **WCAG AA contrast** and **`320×568` + `300px` keyboard + `1.3×` text scale**.
  - **Power UX**: Syntax-colored **Unified Diff viewer** inside `ToolCard` (green `+` / red `-`, `@@` hunks, `+N / -M` pill, `Raw`/`Diff` toggle), **Conversation Outline** (`/outline`), **Session Inspector & real `.md`/`.json` file export** (`/export` via `FilePicker.saveFile` + 1-tap code-block copy), **Session Pinning & `All`/`Pinned`/`Running` filters**, **Recent Models LRU quick-strip**, fullscreen zoomable + line-wrappable code viewer, global cached session search, built-in & custom prompt templates (`/templates`), live Engine Logs (`/logs`), 1-tap `DeepThink` toggle, Regenerate / Edit & Resend / Branch, and hardware keyboard shortcuts (`Ctrl/Cmd+Enter`, `Esc`).
- **Hardened SSH Tunnel & Direct HTTP Remote Hosts**
  - Connect to any remote `dsh web` host via **Direct HTTP / WS** or built-in pure-Dart **`dartssh2` SSH Tunnel** (password or encrypted PEM private key with strict passphrase isolation), with end-to-end `TCP_NODELAY`, **Android Keystore AES-256-GCM** credential encryption, **SSH TOFU host-key pinning & management**, **2× faster keepalive dead-link detection (~20s)**, and `NetworkCallback` auto-reconnect.
  - Inline **Test Connection** inside the host editor and **live RTT pill + `Ping` probe** inside the host control sheet.
- **120Hz Hyper-Speed Core & Low-RAM Efficiency**
  - **120Hz streaming & zero settled-row rebuilds**: Adaptive `16 ms / 32 ms / 120 ms` coalescing, settled/live dual-sliver isolation, O(1) incremental Markdown splitting, and lazy 96-entry syntax caching; `dsh_client` 5,000-event transcript replay runs **`11.1×` faster** (`288.24 ms` → **`25.96 ms`**); in-memory LRU cache + `resumeFromSeq` + frame-1 SWR cache enable 0ms switching and optimistic send echo.
  - Automatic local engine hibernation (3 min background / 15 s after remote switch), turn-scoped `PARTIAL_WAKE_LOCK`, adaptive V8 heap caps (`256 / 384 / 512 MiB`), and `/perf` live diagnostics (Schema-2 status, extraction `MiB/s`, RTT, Node 24 compile cache, and TOFU host keys).

---

## Architecture

```mermaid
flowchart LR
  UI["DSH Feather Flutter UI — 120Hz Dual-Sliver / Diff / Outline / Export"] --> State["Riverpod State & SWR Cache — Keystore AES-256-GCM / LRU / Drafts"]
  State --> Client["packages/dsh_client — HTTP+WS Mux / 11x Transcript Reducer"]
  Client -->|"Direct HTTP/WS"| Remote["Remote dsh web Host"]
  Client -->|"Loopback Forward"| SSH["packages/dartssh2 — SSH-2.0 Tunnel / TOFU / TCP_NODELAY"]
  SSH --> Remote
  Client -->|"127.0.0.1 + Token"| Android["Android Runtime Plugin — 6 Permissions / FGS / WakeLock"]
  Android --> Extractor["libfeather_extract.so — 57.8 KB C/JNI Fused SHA-256 + Zstd + 6T Tar"]
  Extractor -->|"On-Demand Schema-2 r17 — base 89.6 MiB + engine 73.3 MiB"| Engine["Local Ubuntu 24.04 + Node 24.22.1 + DSH — Direct / Tawcroot / PRoot"]
```

---

## Download & Install

Requirements: **Android 8.0 (API 26) or later**, 64-bit **`arm64-v8a`** device.

1. Download `dsh-feather-v<version>-android-arm64.apk` and `SHA256SUMS.txt` from the [**Latest GitHub Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest).
2. *(Recommended)* Verify integrity before sideloading:
   ```bash
   sha256sum -c SHA256SUMS.txt
   ```
3. Install the APK. Package ID is `io.github.mjyoke1111.dsh_feather` (**DSH Feather**), signed with a persistent release keystore for seamless in-place upgrades and side-by-side coexistence with official DSH Go.
4. Launch and pick your mode:
   - **Remote first**: Tap the host pill or **Connect Remote / SSH Host**, enter your Direct HTTP launch URL or SSH tunnel credentials, run **Test Connection**, and save.
   - **Local engine**: Tap **Install Local Engine (~163 MB)** to download and SHA-256 verify Schema-2 layered `runtime-arm64-v8a-r17` (`~73 MB` future engine-only upgrades), then configure your DeepSeek API key or custom OpenAI / Anthropic-compatible provider in **Settings**.

> [!TIP]
> The optional local runtime runs inside app-private storage with automatic `direct` → `tawcroot` → `proot` fallback — **no root and no Termux required**. If you only connect to remote servers, you never need to download the local runtime.

---

## Security & 6-Permission Audit

DSH Feather locks down [`AndroidManifest.xml`](feather/android/app/src/main/AndroidManifest.xml) with explicit `tools:node="remove"` rules and enforces an automated `aapt2` release gate on every build:

| Android Permission | Purpose |
| --- | --- |
| `INTERNET` | Remote DSH hosts, SSH tunnels, LLM provider APIs, and on-demand runtime downloads |
| `ACCESS_NETWORK_STATE` | `NetworkCallback` Wi-Fi / cellular handoff detection for fast reconnect & download recovery |
| `FOREGROUND_SERVICE` | Keeps the optional local engine and runtime installer alive in the foreground |
| `FOREGROUND_SERVICE_SPECIAL_USE` | Android 14+ foreground service type declaration for the on-device local runtime |
| `POST_NOTIFICATIONS` | Ongoing local-engine status notification with quick stop action |
| `WAKE_LOCK` | Turn-scoped `PARTIAL_WAKE_LOCK` held only while a local agent turn is active |

- **Explicitly stripped high-risk permissions**: Accessibility Service, Screen Overlay (`SYSTEM_ALERT_WINDOW`), MediaProjection, Location, Camera, Microphone, External Storage (`MANAGE_EXTERNAL_STORAGE`), Package Installation (`REQUEST_INSTALL_PACKAGES`), and Usage Stats.
- **Defense in depth**: Credentials encrypted off-main-thread with Android Keystore **AES-256-GCM** (fail-closed); SSH connections protected by **TOFU host-key pinning**; runtime archives verified with **fused FIPS 180-4 SHA-256** and extracted with `O_NOFOLLOW` Tar-Slip / symlink-escape protection. Please report security vulnerabilities privately via [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories) (see [SECURITY.en.md](SECURITY.en.md)).

---

## Build from Source (`feather/`)

Targets **Linux x86_64** (JDK 17, Flutter `3.47+`, Dart `^3.13.0`, Android SDK 36, NDK `28.2.13676358`):

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

# 1. Optional: install the pinned Flutter / JDK / Android toolchain
bash tooling/setup-toolchain.sh
source tooling/env.sh

# 2. Build the 5 small PRoot / Tawcroot arm64 helpers (~0.25 MB into runtime/out*/jniLibs)
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# 3. Run 13-constant contract checks, parallel tests, obfuscated R8 APK build & strict 6-permission/size audit
bash tooling/build-feather.sh --strict --out dist/
```

Artifacts are written to `dist/dsh-feather-v<version>-android-arm64.apk` and `dist/SHA256SUMS.txt`. See [feather/README.md](feather/README.md) for deep architecture and performance engineering notes.

- To sign locally with your own release keystore, create a gitignored `feather/android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). Never commit keystores or credentials. Without `key.properties`, release builds fall back to debug signing.

---

## Verification Matrix

Every `v2.6.0` release build passes **1,328 / 1,328** real-boundary automated tests (`0` failures, `0` analyzer issues):

| Suite | Result | Real-Boundary Coverage |
| --- | ---: | --- |
| **Native C Extractor (ASan + UBSan + LSan)** | **19 / 19 PASS** | NIST FIPS 180-4 SHA-256 vectors, fused single-pass verification, Schema-2 overlay, Tar-Slip/symlink escape, fuzz & 5k-file benchmark |
| **Android Kotlin JUnit + Real Host-Linux JNI** | **100 / 100 PASS** | 9/9 real JVM ↔ JNI ↔ `libfeather_extract.so`, 4/4 launch fallback & races, 34/34 Schema-2 delta rollback, 7/7 real `/bin/sh` process supervision |
| **Flutter (`feather/`) Analyze + E2E + UI** | **120 / 120 PASS** | Real in-process **SSH-2.0 + `direct-tcpip` → `MockDshServer` E2E** (TOFU MITM, PEM passphrase isolation), HTTP/WS E2E, `320×568 @ 1.3×` dark & WCAG AA |
| **`packages/dsh_client` (28 suites)** | **296 / 296 PASS** | Transcript oracle/fuzz, HTTPS Host, multipart, WebSocket & SemVer session activation |
| **`packages/dartssh2`** | **746 / 746 PASS** | `SSHKeepAlive` dead-link detection, AEAD reuse, encrypted PEM round-trip & global-request teardown (25 upstream skipped) |
| **Node Runtime & `aarch64` `r17` Smoke** | **47 / 47 PASS** | `boot-cache.mjs`, `direct/dns.mjs`, `direct/modules.mjs`, plus live `aarch64` `r17` extraction & boot verification |

---

## Repository Layout

| Path | Contents |
| --- | --- |
| [`feather/`](feather/) | **DSH Feather v2 primary app**: clean-slate Flutter UI, 6-permission Android project, C/JNI extractor & Schema-2 runtime plugin |
| [`packages/dsh_client/`](packages/dsh_client/) | Pure-Dart client and high-speed transcript reducer for the DeepSeek Harness `dsh web` API |
| [`packages/dartssh2/`](packages/dartssh2/) | Pure-Dart SSH-2.0 client and local port forwarding |
| [`runtime/`](runtime/) | Android Linux runtime builder (Schema-2 layered `r17`), PRoot/Tawcroot helpers & engine patches |
| [`tooling/`](tooling/) | Toolchain setup, `build-feather.sh` APK builder & strict artifact verification scripts |
| [`app/`](app/) | Legacy upstream-derived full Flutter app (retained as v1 reference) |
| [`packages/dsh_remote/`](packages/dsh_remote/) | Dart client for DSHarness Remote (legacy v1 reference) |
| [`sdk/plugin-kit/`](sdk/plugin-kit/) · [`examples/plugins/`](examples/plugins/) | Native plugin authoring kit & examples (MIT) |
| [`docs/`](docs/) | Architecture notes and reference documentation |

---

## Disclaimer

DSH Feather is an unofficial community project. **It is not affiliated with, endorsed by, or a representative of DeepSeek.**

- **Third-party providers & billing**: Model requests are sent directly to the API provider you configure (DeepSeek or custom routes) and billed under your own account terms.
- **Agent tool execution risks**: Shell commands and file edits on your phone or remote host have real-world effects. Keep command approvals enabled and review sensitive operations carefully.
- **No warranty**: Provided “as is” to the extent permitted by law; see sections 15–17 of [LICENSE](LICENSE).

## License & Acknowledgments

Source code is licensed under **[GNU AGPL-3.0](LICENSE)**; `sdk/` and `examples/` remain **MIT**. All non-AGPL upstream brand marks, mascot packs, and showcase images have been removed and replaced with original AGPL-3.0 DSH Feather vector artwork; see [ASSETS.md](ASSETS.md).

- **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)** (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)): Upstream GNU AGPL-3.0 codebase and Android runtime foundation.
- **[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)**: The open-source agent engine DSH Feather runs and connects to (*Inspired by DeepSeek Harness*).
- **[ds-harness-remote](https://github.com/liguobao/ds-harness-remote)** (MIT): Remote host connection protocol and reference implementation.
- **[facebook/zstd](https://github.com/facebook/zstd)** (BSD-3-Clause): Decoder-only Zstandard engine compiled into `libfeather_extract.so`.
- See [CREDITS.md](CREDITS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), [SECURITY.en.md](SECURITY.en.md), [CONTRIBUTING.en.md](CONTRIBUTING.en.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).

<p align="center"><sub>DSH Feather is an unofficial community client inspired by DeepSeek Harness. It is not affiliated with or endorsed by DeepSeek. DeepSeek names and marks belong to their respective owners.</sub></p>
