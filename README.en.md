<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<p align="center">
  <img src="feather/assets/brand/dsh_feather.svg" width="88" height="88" alt="DSH Feather">
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  An ultra-lightweight, multi-platform native client — <b><code>12.00 MB</code> signed Android APK</b> (<code>-94.6%</code> vs upstream) + <b><code>13.64 MB</code> Linux x64 desktop bundle</b> + macOS / Windows / iOS runners,<br>
  powered by <b>&gt;1,200× hardware-accelerated C11/FFI SSH crypto</b> (<code>984–1,091 MB/s</code> Dart FFI / <code>2,299 MB/s</code> ARM64), strictly 6 minimal Android permissions, and an on-demand <b>Schema-2 layered local runtime</b>.
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Latest Release" src="https://img.shields.io/github/v/release/mjyoke1111/dsh-Go?style=flat-square&color=415FF2&labelColor=1F2937&label=Release"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="APK 12.00 MB" src="https://img.shields.io/badge/APK-12.00%20MB%20(-94.6%25)-2563EB?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Multi-Platform" src="https://img.shields.io/badge/Platform-Android%20%7C%20Linux%20%7C%20macOS%20%7C%20Win%20%7C%20iOS-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/Permissions-6%20Minimal-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="License AGPL-3.0" src="https://img.shields.io/badge/License-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

<p align="center">
  <a href="#why-dsh-feather-v3">Features</a> ·
  <a href="#multi-platform-matrix">Platforms</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#download--install">Download</a> ·
  <a href="#security--6-permission-audit">Security &amp; Permissions</a> ·
  <a href="#build-from-source-feather">Build</a> ·
  <a href="#verification-matrix">Verification</a> ·
  <a href="#license--acknowledgments">Credits</a>
</p>

> [!NOTE]
> **Attribution & Fork Notice (GNU AGPL-3.0)**: **DSH Feather** (`mjyoke1111/dsh-Go`) is an independent **AGPL-3.0** derivative of [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)), running and connecting to the open-source [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness).
> The primary app (`feather/`) is a clean-slate lightweight multi-platform rewrite shipping under its own package ID (`io.github.mjyoke1111.dsh_feather`) with 100% original AGPL-3.0 vector artwork, installing cleanly side-by-side with official DSH Go on Android with full data isolation. See [CREDITS.md](CREDITS.md), [ASSETS.md](ASSETS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).

---

## Why DSH Feather v3

| Dimension | Upstream Baseline (`app/`) | DSH Feather v3 (`feather/` `v3.0.0`) |
| --- | --- | --- |
| **Android Release APK Size** | `222.71 MB` | **`12.00 MB`** (`12,582,425 B`, **`-94.6%`**; includes `73.3 KB` ARMv8 HW crypto + SHA-256 + DirFD native lib, Zopfli compression & ART Baseline Profile) |
| **Platform Support** | Android only | **Android (`12.00 MB` APK) + Linux x64 (`13.64 MB` native tarball) + macOS / Windows / iOS runners** (adaptive `>=900px` split-pane + `Ctrl/Cmd+K` Quick Switcher) |
| **Android Permissions** | Accessibility, overlay, camera, voice, storage, etc. | **Strictly 6 minimal permissions** (`tools:node="remove"` blocks transitive merges; Play-Protect-clean) |
| **SSH Tunnel Crypto** | PointyCastle pure Dart (`0.8–0.9 MB/s`) | **Native C11/FFI hardware AES-NI / ARMv8 Crypto measured `1,266×–1,279×` faster** (`984.5–1,090.8 MB/s` Dart FFI; `2,299.0 MB/s` ARM64 native) + `50×` pure-Dart fallback |
| **Local Linux / Node / DSH Runtime** | Bundled inside APK | **Android on-demand Schema-2 layered `r17`** (`~163 MB` fresh, `~73 MB` / `-55.5%` future engine deltas); **Desktop manages host `dsh web` directly** |
| **Rendering & Memory** | Glass/blur + companion mascot + voice | **Official DeepSeek / DSH Desktop flat UI** (2-tier native Markdown fast-path, leak-free image paste/preview, virtualized diffs/sheets, WCAG AA + `320px`) |
| **Automated Verification** | Upstream baseline | **`1,467 / 1,467` real-boundary tests passing** (`0` failures, `0` analyzer issues, incl. host-Linux JNI, loopback SSH-2.0 E2E & Xvfb Linux desktop smoke test) |

### Highlights

- **&gt;1,200× Hardware-Accelerated Native C11/FFI SSH Crypto & Low-Memory `dsh_client`**
  - Zero-dependency C11 crypto core ([`feather_crypto.c`](feather/android/app/src/main/cpp/feather_crypto.c), embedded inside Android's `libfeather_extract.so` for `~10 KB` overhead and compiled standalone as `47 KB` `libfeather_crypto.{so,dll}` on Linux/Windows) integrates into `packages/dartssh2` via `dart:ffi` `isLeaf: true` calls, a single pre-allocated native slab, and `NativeFinalizer` cleanup — dispatching at runtime to **ARMv8-A AES/PMULL/SHA2** or **x86_64 AES-NI/PCLMULQDQ/SSSE3/AVX2/SHA**, with transparent fallback to our `50×` pure-Dart `FastAesGcmCipher`.
  - Measured throughput: end-to-end Dart FFI (x86_64 AES-NI) AES-128-GCM runs at **`984.5–1,090.8 MB/s`** (**`1,266×–1,279×` faster** than PointyCastle's `0.8–0.9 MB/s`, and **`29.1×–33.4×` faster** than pure-Dart `FastAesGcmCipher`); native ARM64 C core reaches **`2,299.0 MB/s`** AES-128-GCM, **`1,890.4 MB/s`** AES-256-GCM, **`3,410.3 MB/s`** AES-128-CTR, and **`1,377.5 MB/s`** HMAC-SHA256.
  - `packages/dsh_client` adds a lazy persistent `DshDecoderWorker` isolate (`TransferableTypedData`), 64-element chunked copy-on-write `_DurableFold`, incremental resync append, stream compaction, loopback `Accept-Encoding: identity`, and zero-copy NDJSON decoding.
- **Even Lighter `12.00 MB` Android APK & On-Demand Schema-2 Layered Runtime (`r17`)**
  - Even with full hardware SSH crypto and multi-platform desktop layout built in, strict resource shrinking (`keep.xml`), pruning 7 unused Latin Modern math OTF weights & unused `ink_sparkle.frag` (synchronizing `AssetManifest.bin` + `FontManifest.json` with 0 dangling entries), `META-INF` stripping, and **Zopfli recompression** (preserving `ZIP_STORED` alignment on `resources.arsc` & `baseline.prof*`, saving `487.7 KB`) bring the signed release APK down to **`12.00 MB`** (`-632 KB` vs `v2.7.0`, **`-94.6%`** vs upstream).
  - Android on-device execution continues to pull pinned **Schema-2 layered [`runtime-arm64-v8a-r17`](https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r17)** on demand (`162.89 MiB` / `~163 MB` fresh; **`73.26 MiB` / `-55.5%`** future engine-only upgrades with atomic `.old` rollback), unpacked by our 16 KB-aligned `libfeather_extract.so` (`73.3 KB` compressed) with fused **ARMv8 HW SHA-256 + DirFD LRU + 6-thread POSIX `O_NOFOLLOW`** I/O.
- **True Multi-Platform Support & Adaptive Desktop Power UI**
  - **Adaptive Mobile & Desktop Ergonomics**: Keeps a clean single-hand drawer on phones and automatically expands into a resizable, collapsible left split-pane on `>= 900px` screens with a **`Ctrl/Cmd+K` Quick Switcher**, `Ctrl/Cmd+Enter` submit, and `Esc` cancel.
  - **Native Desktop Runtime & Platform Secrets**: Linux, macOS, and Windows manage host `dsh web` directly via `DesktopProcessRuntimeBridge`; secrets are encrypted fail-closed via **AES-256-GCM keyfiles (POSIX `0600` + symlink checks)** on desktop and **Apple CryptoKit + Keychain** in `ios/Runner/AppDelegate.swift` on iOS.
  - **2-Tier Native Markdown Fast-Path & Memory Hardening**: Plain/inline replies bypass the heavy Markdown parser via native `Text.rich`; flat-coalescing `_FlatSyntaxSpanRenderer` trims span allocations; `ComposerBar` fixes `Image.memory` cache leaks (`ResizeImage` + explicit eviction) and adds native IME/clipboard image paste; ships with virtualized Unified Diffs, `/outline`, `/export` (`.md`/`.json`), and `/perf` frame p95 + 1-tap redacted reports.

---

## Multi-Platform Matrix

| Platform | Distribution | Local Engine | Credential Storage | Hardware SSH Crypto |
| --- | --- | --- | --- | --- |
| **Android (`arm64-v8a`, API 26+)** | [**Signed APK (`12.00 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | On-demand Schema-2 `r17` (no root / Termux) | Android Keystore AES-256-GCM | ✅ `libfeather_extract.so` (ARMv8 Crypto) |
| **Linux (`x86_64` GTK3)** | [**Native Tarball (`13.64 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | Host `dsh web` + Remote SSH/HTTP | `0600` AES-256-GCM keyfile | ✅ `libfeather_crypto.so` (AES-NI / AVX2) |
| **macOS / Windows** | Full `feather/{macos,windows}/` runners | Host `dsh web` + Remote SSH/HTTP | `0600` / user-dir AES-256-GCM | ✅ Windows `feather_crypto.dll` / macOS native or `50×` fallback |
| **iOS** | Full `feather/ios/` runner | Remote SSH Tunnel / Direct HTTP | iOS Keychain + Apple CryptoKit | ✅ `50×` pure-Dart `FastAesGcmCipher` |

---

## Architecture

```mermaid
flowchart LR
  UI["DSH Feather Flutter UI — Adaptive Split-Pane / Ctrl+K / 2-Tier Markdown / Virtualized Diff"] --> State["Riverpod State & SWR Cache — Keystore / CryptoKit / 0600 AES-GCM"]
  State --> Client["packages/dsh_client — Worker Isolate / Chunked CoW Fold / HTTP+WS Mux"]
  Client -->|"Direct HTTP/WS"| Remote["Remote dsh web Host"]
  Client -->|"Loopback Forward"| SSH["packages/dartssh2 — >1,200x Native C11/FFI Crypto / TOFU / TCP_NODELAY"]
  SSH --> Remote
  Client -->|"Desktop Subprocess"| DesktopEngine["Host dsh web — Linux / macOS / Windows"]
  Client -->|"Android 127.0.0.1 + Token"| Android["Android Runtime Plugin — 6 Permissions / FGS / WakeLock"]
  Android --> Extractor["libfeather_extract.so — 73.3 KB ARMv8 Crypto + HW SHA-256 + DirFD + Zstd"]
  Extractor -->|"On-Demand Schema-2 r17 — base 89.6 MiB + engine 73.3 MiB"| Engine["Local Ubuntu 24.04 + Node 24.22.1 + DSH — Direct / Tawcroot / PRoot"]
```

---

## Download & Install

### Android (Android 8.0 / API 26+, `arm64-v8a`)
1. Download `dsh-feather-v3.0.0-android-arm64.apk` and `SHA256SUMS.txt` from the [**Latest GitHub Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest).
2. *(Recommended)* Verify integrity before sideloading:
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   ```
3. Install the APK. Package ID `io.github.mjyoke1111.dsh_feather` (**DSH Feather**) is signed with a persistent release keystore for seamless in-place upgrades and side-by-side coexistence with official DSH Go.
4. Launch and pick your mode:
   - **Remote first**: Enter a Direct HTTP launch URL or SSH tunnel host, run **Test Connection**, and save.
   - **Local engine**: Tap **Install Local Engine (~163 MB)** to fetch and SHA-256 verify Schema-2 layered `runtime-arm64-v8a-r17` (`~73 MB` future engine-only upgrades), then add your LLM API key in **Settings**.

### Linux x86_64 Desktop
1. Download `dsh-feather-v3.0.0-linux-x64.tar.gz` and `SHA256SUMS.txt` from the [**Latest GitHub Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest).
2. Verify, unpack, and launch (requires standard GTK3 runtime libraries):
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   tar -xzf dsh-feather-v3.0.0-linux-x64.tar.gz
   ./dsh-feather-v3.0.0-linux-x64/dsh_feather
   ```
   Ships with bundled `lib/libfeather_crypto.so` (automatic x86_64 AES-NI hardware acceleration), `io.github.mjyoke1111.dsh_feather.desktop`, and `dsh_feather.svg`. Automatically manages a host `dsh` CLI when installed, or connects to remote hosts over SSH Tunnel / Direct HTTP.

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
- **Cross-platform defense in depth**: Credentials encrypted fail-closed with Android Keystore **AES-256-GCM** (off-main-thread), iOS **Apple CryptoKit + Keychain**, and desktop **AES-256-GCM keyfiles (POSIX `0600` + symlink guards)**; SSH tunnels enforce **TOFU host-key pinning** and strict PEM passphrase isolation; runtime archives verify via **fused FIPS 180-4 SHA-256** and extract with `O_NOFOLLOW` Tar-Slip protection. Report vulnerabilities privately via [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories) (see [SECURITY.en.md](SECURITY.en.md)).

---

## Build from Source (`feather/`)

Targets **Linux x86_64** (JDK 17, Flutter `3.47+`, Dart `^3.13.0`, Android SDK 36, NDK `28.2.13676358`):

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

# 1. Optional: install the pinned Flutter / JDK / Android toolchain
bash tooling/setup-toolchain.sh
source tooling/env.sh

# 2. Build the 5 tiny PRoot / Tawcroot arm64 helpers for Android (~0.25 MB)
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# 3. Build Android APK (contract checks, tests, asset pruning, Zopfli & strict 6-permission/size audit)
bash tooling/build-feather.sh --strict --out dist/

# 4. Build native desktop release bundles (run on target desktop OS)
cd feather
flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux
# flutter build macos --release --obfuscate --split-debug-info=build/symbols/macos
# flutter build windows --release --obfuscate --split-debug-info=build/symbols/windows
```

Android artifacts are written to `dist/dsh-feather-v<version>-android-arm64.apk` and `dist/SHA256SUMS.txt`. See [feather/README.md](feather/README.md) for architecture and performance engineering notes.

- To sign locally with your own release keystore, create a gitignored `feather/android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). Never commit keystores or credentials. Without `key.properties`, release builds fall back to debug signing.

---

## Verification Matrix

Every `v3.0.0` release passes **1,467 / 1,467** real-boundary automated tests (`0` failures, `0` analyzer issues), plus strict Android APK audits and a live headless Xvfb Linux desktop smoke test:

| Suite | Result | Real-Boundary Coverage |
| --- | ---: | --- |
| **Native C Extractor (ASan + UBSan + LSan)** | **21 / 21 PASS** | ARMv8 HW/SW SHA-256 vectors, DirFD LRU 0-FD-leak, Schema-2 overlay, Tar-Slip/symlink escape, fuzz & 5k-file benchmark |
| **Native C Crypto Core (ARM64 + x86_64 ASan/UBSan)** | **6 / 6 PASS** | 26 NIST AES-GCM HW/SW vectors, ChaCha20-Poly1305, AES-CTR, RFC 4231 HMAC-SHA256, 100 random-length HW↔SW parity & throughput benchmarks |
| **Python Tooling, Contract, Pruning & Zopfli** | **33 / 33 PASS** | `check_feather_contract.py` (`v3.0.0` + 13 constants), `prune_flutter_assets` (`AssetManifest.bin`), `recompress_apk_zopfli`, `check_apk_jni` & `pins.json` (`android=241, ohos=278`) |
| **Node Runtime (`runtime/tests/`)** | **51 / 51 PASS** | `boot-cache.mjs`, `direct-dns-addrconfig.mjs`, `direct/dns.mjs`, `direct/modules.mjs` & `direct/process-environment.mjs` |
| **`packages/dartssh2` (Live Native FFI)** | **764 / 764 PASS** | **Live `libfeather_crypto.so` FFI `984.5–1,090.8 MB/s` (`1,266×–1,279×` vs PointyCastle)**, pure-Dart parity, invalid-key/short-packet guards, bounded `ChunkBuffer`, `SSHKeepAlive` (25 upstream skipped) |
| **`packages/dsh_client` (29 suites)** | **308 / 308 PASS** | Persistent `DshDecoderWorker` isolate, 64-chunk CoW fold, incremental resync, stream compaction, HTTPS Host, multipart, WebSocket & SemVer activation |
| **Flutter (`feather/`) Strict Analyze + E2E + UI** | **178 / 178 PASS** | Desktop bridge/secret store/adaptive `>=900px` split-pane/`Ctrl+K`, 2-tier Markdown fast-path, loopback SSH-2.0 & HTTP/WS E2E, crash boundaries, `320×568 @ 1.3×` & WCAG AA |
| **Android Kotlin JUnit + Real Host-Linux JNI** | **106 / 106 PASS** | Real JVM ↔ JNI ↔ `libfeather_extract.so` (`-Dfeather.requireHostJni=true`), launch fallback & races, Schema-2 layer-by-layer/delta rollback & real `/bin/sh` supervision |

---

## Repository Layout

| Path | Contents |
| --- | --- |
| [`feather/`](feather/) | **DSH Feather v3 primary app**: multi-platform Flutter client (Android/Linux/macOS/Windows/iOS), 6-permission Android project, C11 hardware crypto & native extractor |
| [`packages/dsh_client/`](packages/dsh_client/) | Pure-Dart client, persistent worker isolate & high-speed transcript reducer for DeepSeek Harness `dsh web` |
| [`packages/dartssh2/`](packages/dartssh2/) | Pure-Dart + C11/FFI hardware-accelerated SSH-2.0 client and local port forwarding |
| [`runtime/`](runtime/) | Android Linux runtime builder (Schema-2 layered `r17`), PRoot/Tawcroot helpers & engine patches |
| [`tooling/`](tooling/) | Toolchain setup, `build-feather.sh`, contract checker, asset pruner, Zopfli recompressor & strict artifact audits |
| [`app/`](app/) | Legacy upstream-derived full Flutter app (retained as v1 reference) |
| [`packages/dsh_remote/`](packages/dsh_remote/) | Dart client for DSHarness Remote (legacy v1 reference) |
| [`sdk/plugin-kit/`](sdk/plugin-kit/) · [`examples/plugins/`](examples/plugins/) | Native plugin authoring kit & examples (MIT) |
| [`docs/`](docs/) | Architecture notes and reference documentation |

---

## Disclaimer

DSH Feather is an unofficial community project. **It is not affiliated with, endorsed by, or a representative of DeepSeek.**

- **Third-party providers & billing**: Model requests are sent directly to the API provider you configure (DeepSeek or custom routes) and billed under your own account terms.
- **Agent tool execution risks**: Shell commands and file edits on your phone, desktop, or remote host have real-world effects. Keep command approvals enabled and review sensitive operations carefully.
- **No warranty**: Provided “as is” to the extent permitted by law; see sections 15–17 of [LICENSE](LICENSE).

## License & Acknowledgments

Source code is licensed under **[GNU AGPL-3.0](LICENSE)**; `sdk/` and `examples/` remain **MIT**. All non-AGPL upstream brand marks, mascot packs, and showcase images have been removed and replaced with original AGPL-3.0 DSH Feather vector artwork; see [ASSETS.md](ASSETS.md).

- **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)** (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)): Upstream GNU AGPL-3.0 codebase and Android runtime foundation.
- **[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)**: The open-source agent engine DSH Feather runs and connects to (*Inspired by DeepSeek Harness*).
- **[ds-harness-remote](https://github.com/liguobao/ds-harness-remote)** (MIT): Remote host connection protocol and reference implementation.
- **[facebook/zstd](https://github.com/facebook/zstd)** (BSD-3-Clause): Decoder-only Zstandard engine compiled into `libfeather_extract.so`.
- See [CREDITS.md](CREDITS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), [SECURITY.en.md](SECURITY.en.md), [CONTRIBUTING.en.md](CONTRIBUTING.en.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).

<p align="center"><sub>DSH Feather is an unofficial community client inspired by DeepSeek Harness. Not affiliated with or endorsed by DeepSeek. DeepSeek names and marks belong to their respective owners.</sub></p>
