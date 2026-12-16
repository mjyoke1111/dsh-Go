<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b> · <a href="https://mjyoke1111.github.io/dsh-Go/">Website</a>
</p>

<p align="center">
  <a href="https://mjyoke1111.github.io/dsh-Go/">
    <img src="docs/brand/dsh-feather-banner.png" alt="DSH Feather — Ultra-lightweight multi-platform client inspired by DeepSeek Harness" width="100%">
  </a>
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  An ultra-lightweight, multi-platform native client — <b><code>12.10 MB</code> signed Android APK</b> (<code>-94.6%</code> vs upstream) + <b><code>13.78 MB</code> Linux x64 desktop bundle</b> + macOS / Windows / iOS runners,<br>
  powered by <b>&gt;3,100× hardware-accelerated C11/SIMD FFI SSH crypto</b> (<code>2,592–2,657 MB/s</code> Dart FFI / <code>3,766 MB/s</code> 8-way AES-NI / <code>1,144 MB/s</code> AVX2 ChaCha20 / <code>47 µs</code> X25519), strictly 6 minimal Android permissions, and an on-demand <b>Schema-2 layered local runtime</b>.
</p>

<p align="center">
  <a href="https://mjyoke1111.github.io/dsh-Go/"><img alt="Website" src="https://img.shields.io/badge/Website-mjyoke1111.github.io%2Fdsh--Go-415FF2?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Latest Release" src="https://img.shields.io/github/v/release/mjyoke1111/dsh-Go?style=flat-square&color=415FF2&labelColor=1F2937&label=Release"></a>
  <a href="#verification-matrix"><img alt="1,672 Tests Passing" src="https://img.shields.io/badge/Tests-1%2C672%20passing-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="APK 12.10 MB (-94.6%)" src="https://img.shields.io/badge/APK-12.10%20MB%20(--94.6%25)-2563EB?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Multi-Platform" src="https://img.shields.io/badge/Platform-Android%20%7C%20Linux%20%7C%20macOS%20%7C%20Win%20%7C%20iOS-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/Permissions-6%20Minimal-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="License AGPL-3.0" src="https://img.shields.io/badge/License-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img src="https://img.shields.io/github/downloads/mjyoke1111/dsh-Go/total?style=for-the-badge&color=22C55E&label=Total%20Downloads" alt="Total Downloads"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/stargazers"><img src="https://img.shields.io/github/stars/mjyoke1111/dsh-Go?style=for-the-badge&color=FBBF24&label=Stars" alt="GitHub Stars"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/network/members"><img src="https://img.shields.io/github/forks/mjyoke1111/dsh-Go?style=for-the-badge&color=38BDF8&label=Forks" alt="GitHub Forks"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/mjyoke1111/dsh-Go/ci.yml?branch=main&style=for-the-badge&label=CI" alt="CI"></a>
  <a href="https://buymeacoffee.com/mjyoke1111"><img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=071222&labelColor=0B192E" alt="Buy Me a Coffee"></a>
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

| Dimension | Upstream Baseline (`app/`) | DSH Feather v3 (`feather/` `v3.1.0`) |
| --- | --- | --- |
| **Android Release APK Size** | `222.71 MB` | **`12.10 MB`** (`12,684,913 B`, **`-94.6%`**; includes `81.2 KB` 43-API ARMv8 HW crypto + SHA-256 + DirFD native lib, Zopfli compression & ART Baseline Profile) |
| **Platform Support** | Android only | **Android (`12.10 MB` APK) + Linux x64 (`13.78 MB` native tarball) + macOS / Windows / iOS runners** (adaptive `>=900px` split-pane + `Ctrl/Cmd+K` Quick Switcher) |
| **Android Permissions** | Accessibility, overlay, camera, voice, storage, etc. | **Strictly 6 minimal permissions** (`tools:node="remove"` blocks transitive merges; Play-Protect-clean) |
| **SSH Tunnel Crypto** | PointyCastle pure Dart (`0.8 MB/s`) | **8-way AES-NI + AVX2 ChaCha20 + SHA-NI + X25519 + Fused ETM**: Dart FFI AES-128-GCM **`2,592–2,657 MB/s` (`3,107×–3,123×`)**, C11 **`3,766 MB/s`** / ARM64 **`2,435 MB/s`**, X25519 **`47 µs`** |
| **Local Linux / Node / DSH Runtime** | Bundled inside APK | **Android on-demand Schema-2 layered `r17`** (`~163 MB` fresh, `~73 MB` / `-55.5%` future engine deltas); **Desktop manages host `dsh web` directly** |
| **Rendering & Memory** | Glass/blur + companion mascot + voice | **Official DeepSeek / DSH Desktop flat UI** (CJK & `snake_case`-capable 2-tier Markdown fast-path, chunked >80-line code blocks, smart bottom follow, leak-free image paste, WCAG AA + `320px`) |
| **Automated Verification** | Upstream baseline | **`1,672 / 1,672` real-boundary tests passing** (`0` failures, `0` analyzer issues, incl. host-Linux JNI, ASan+UBSan+LSan, live FFI, Playwright site QA & Xvfb Linux smoke test) |

### Highlights

- **&gt;3,100× Hardware-Accelerated Native C11/SIMD FFI SSH Crypto (43 APIs) & High-Concurrency `dsh_client`**
  - Zero-dependency C11 crypto core ([`feather_crypto.c`](feather/android/app/src/main/cpp/feather_crypto.c), exporting **43 `FEATHER_CRYPTO_API` symbols** — embedded into Android's `81.2 KB` `libfeather_extract.so`, built standalone as `94 KB` `libfeather_crypto.{so,dll}` on Linux/Windows, and statically linked on macOS/iOS) eliminates PointyCastle bottlenecks across the full SSH-2.0 stack via `dart:ffi` `isLeaf: true` + single-slab pool + `NativeFinalizer`:
    - **8-way pipelined AES-GCM v2** (preserving 320B v1 ABI), **8-way AVX2 ChaCha20-Poly1305**, **x86_64 SHA-NI hardware SHA-256**, **64-bit SHA-512**, **midstate-cached pre-keyed HMAC-SHA256/512**, **single-call Fused AES-CTR+HMAC-ETM**, and **constant-time RFC 7748 X25519 KEX** (rejecting low-order all-zero secrets), with `fc_secure_wipe` on all key contexts and automatic `41×` pure-Dart fallback.
  - **Measured Colab x86_64 (AMD EPYC 7B12) + ARM64 Throughput**:
    - **AES-128-GCM**: x86_64 C11 8-way **`3,765.9 MB/s`** (`4,707×`); end-to-end Dart FFI **`2,592.4–2,656.9 MB/s`** (**`3,107×–3,123×`** vs PointyCastle `0.8 MB/s`; **`75×–80×`** vs pure-Dart `33.2 MB/s`); ARM64 native **`2,435.1 MB/s`**.
    - **ChaCha20-Poly1305 / SHA-NI / Fused ETM / X25519**: AVX2 ChaCha20 **`1,143.7 MB/s`** (`~91×`); SHA-NI SHA-256 **`1,513.4 MB/s`** (Dart FFI `1,368.0 MB/s`, `23×–40×`); Dart FFI HMAC-SHA512 **`387.3 MB/s`** (`71.7×`); Fused CTR+HMAC256-ETM **`735.9 MB/s`**; X25519 **`47.3 µs/op` (`21,154 ops/s`)** (Dart FFI `49–53 µs`, **`15×–17×`** vs TweetNaCl).
  - `packages/dsh_client` and `feather/lib/state` add a dedicated WebSocket decoder isolate lane, contiguous `List` event logs, O(log N) binary-search fork lookups, real queued-byte uplink backpressure (`waitForWritable`), reconnect stranding fixes, and active-session delete race protection.
- **Featherweight `12.10 MB` Android APK, Turbo C11 Extractor & On-Demand Schema-2 Runtime (`r17`)**
  - Even with all 43 SIMD crypto APIs and multi-platform runners included, strict resource shrinking (`keep.xml`), unused font/shader pruning (rewriting `AssetManifest.bin` + `FontManifest.json` with 0 dangling entries), `-DHUF_FORCE_DECOMPRESS_X1=1`, `-Wl,--icf=all`, and **40-iteration Zopfli recompression** (preserving `ZIP_STORED` alignment on `resources.arsc` & `baseline.prof*`, saving `492.2 KB`) keep the signed release APK at **`12.10 MB`** (**`-94.6%`** vs upstream).
  - `libfeather_extract.so` (`81.2 KB` compressed, 16 KB ELF aligned) eliminates symlink pipeline stalls, inlines 0-byte files, adds a 1 KiB buffer bucket, NEON/SSE2 4K zero-page detection, and `EMFILE` writer-pool flushing; Android pulls pinned **Schema-2 layered [`runtime-arm64-v8a-r17`](https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r17)** on demand (`162.89 MiB` / `~163 MB` fresh; **`73.26 MiB` / `-55.5%`** future engine-only upgrades with atomic `.old` rollback).
- **Adaptive Cross-Platform UI, Production Brand Suite & Bilingual Website**
  - **Adaptive Mobile & Desktop Ergonomics**: Single-hand drawer on phones, resizable/collapsible left split-pane on `>= 900px` screens with **`Ctrl/Cmd+K` Quick Switcher**; desktop supervises host `dsh web` with fail-closed `0600` AES-256-GCM keyfiles, while iOS uses Apple CryptoKit + Keychain.
  - **Upgraded 2-Tier Markdown & Smooth Scroll**: Tier-1 fast-path supports CJK and `snake_case` replies (256-entry LRU), chunks `> 80`-line code blocks, separates user scroll from auto-follow bottom, and lazily formats large tool arguments + virtualized Unified Diffs.
  - **100% Original AGPL-3.0 Brand Suite & Production Website**: Full SVG + high-DPI raster brand identity ([`docs/brand/`](docs/brand/)) and a zero-external-resource bilingual GitHub Pages site at [**mjyoke1111.github.io/dsh-Go**](https://mjyoke1111.github.io/dsh-Go/) (strict CSP, interactive benchmark visualizer, 6-permission audit table, and live GitHub Release hydration).

<p align="center">
  <a href="https://mjyoke1111.github.io/dsh-Go/">
    <img src="docs/brand/dsh-feather-poster.png" alt="DSH Feather v3.1 Product Poster" width="100%">
  </a>
</p>

---

## Multi-Platform Matrix

| Platform | Distribution | Local Engine | Credential Storage | Hardware SSH Crypto |
| --- | --- | --- | --- | --- |
| **Android (`arm64-v8a`, API 26+)** | [**Signed APK (`12.10 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | On-demand Schema-2 `r17` (no root / Termux) | Android Keystore AES-256-GCM | ✅ `libfeather_extract.so` (`81.2 KB`, 43 ARMv8 SIMD APIs) |
| **Linux (`x86_64` GTK3)** | [**Native Tarball (`13.78 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | Host `dsh web` + Remote SSH/HTTP | `0600` AES-256-GCM keyfile | ✅ `libfeather_crypto.so` (`94 KB`, 43 AES-NI/AVX2/SHA-NI APIs) |
| **macOS / Windows** | Full `feather/{macos,windows}/` runners | Host `dsh web` + Remote SSH/HTTP | `0600` / user-dir AES-256-GCM | ✅ Windows `feather_crypto.dll` / macOS static 43-API C11 + `41×` fallback |
| **iOS** | Full `feather/ios/` runner | Remote SSH Tunnel / Direct HTTP | iOS Keychain + Apple CryptoKit | ✅ Static ARMv8 C11 FFI (43 APIs) + `41×` pure-Dart fallback |

---

## Architecture

<p align="center">
  <img src="docs/brand/dsh-feather-architecture.png" alt="DSH Feather System Architecture" width="100%">
</p>

<details>
<summary>Expand Mermaid architecture source</summary>

```mermaid
flowchart LR
  UI["DSH Feather Flutter UI — Adaptive Split-Pane / Ctrl+K / 2-Tier Markdown / Virtualized Diff"] --> State["Riverpod State & SWR Cache — Keystore / CryptoKit / 0600 AES-GCM"]
  State --> Client["packages/dsh_client — Dual-Lane Worker Isolate / Chunked CoW / HTTP+WS Mux"]
  Client -->|"Direct HTTP/WS"| Remote["Remote dsh web Host"]
  Client -->|"Loopback Forward"| SSH["packages/dartssh2 — >3,100x Native C11/SIMD FFI (43 APIs) / X25519 / Fused ETM"]
  SSH --> Remote
  Client -->|"Desktop Subprocess"| DesktopEngine["Host dsh web — Linux / macOS / Windows"]
  Client -->|"Android 127.0.0.1 + Token"| Android["Android Runtime Plugin — 6 Permissions / FGS / WakeLock"]
  Android --> Extractor["libfeather_extract.so — 81.2 KB 43-API ARMv8 Crypto + HW SHA-256 + DirFD + Zstd"]
  Extractor -->|"On-Demand Schema-2 r17 — base 89.6 MiB + engine 73.3 MiB"| Engine["Local Ubuntu 24.04 + Node 24.22.1 + DSH — Direct / Tawcroot / PRoot"]
```

</details>

---

## Download & Install

### Android (Android 8.0 / API 26+, `arm64-v8a`)
1. Download `dsh-feather-v3.1.0-android-arm64.apk` and `SHA256SUMS.txt` from the [**Latest GitHub Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest) or [**Project Website**](https://mjyoke1111.github.io/dsh-Go/#download).
2. *(Recommended)* Verify integrity before sideloading:
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   ```
   - `dsh-feather-v3.1.0-android-arm64.apk` (`12.10 MB` / `12,684,913 B`) SHA-256: `ccb960e2c3902fba774e9612b46155d1391c5f2fe8d01ec23419379d659d86ad`
3. Install the APK. Package ID `io.github.mjyoke1111.dsh_feather` (**DSH Feather**) is signed with a persistent release keystore for seamless in-place upgrades and side-by-side coexistence with official DSH Go.
4. Launch and pick your mode:
   - **Remote first**: Enter a Direct HTTP launch URL or SSH tunnel host, run **Test Connection**, and save.
   - **Local engine**: Tap **Install Local Engine (~163 MB)** to fetch and SHA-256 verify Schema-2 layered `runtime-arm64-v8a-r17` (`~73 MB` future engine-only upgrades), then add your LLM API key in **Settings**.

### Linux x86_64 Desktop
1. Download `dsh-feather-v3.1.0-linux-x64.tar.gz` and `SHA256SUMS.txt` from the [**Latest GitHub Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest).
2. Verify, unpack, and launch (requires standard GTK3 runtime libraries):
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   tar -xzf dsh-feather-v3.1.0-linux-x64.tar.gz
   ./dsh-feather-v3.1.0-linux-x64/dsh_feather
   ```
   - `dsh-feather-v3.1.0-linux-x64.tar.gz` (`13.78 MB` / `14,446,447 B`) SHA-256: `fdd16ec2b73949743955078fbb711a40d8da87527515d85745adaf349360b599`
   - Ships with bundled `lib/libfeather_crypto.so` (`94 KB`, automatic x86_64 8-way AES-NI / AVX2 / SHA-NI / X25519 hardware acceleration), `io.github.mjyoke1111.dsh_feather.desktop`, and `io.github.mjyoke1111.dsh_feather.svg`. Automatically manages a host `dsh` CLI when installed, or connects to remote hosts over SSH Tunnel / Direct HTTP.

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

# 4. Build & package native desktop release bundles (run on target desktop OS)
(cd feather && flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux)
bash tooling/package-linux.sh --out dist/
# (cd feather && flutter build macos --release --obfuscate --split-debug-info=build/symbols/macos)
# (cd feather && flutter build windows --release --obfuscate --split-debug-info=build/symbols/windows)
```

Android artifacts are written to `dist/dsh-feather-v<version>-android-arm64.apk` and `dist/SHA256SUMS.txt`. See [feather/README.md](feather/README.md) for architecture and performance engineering notes.

- To sign locally with your own release keystore, create a gitignored `feather/android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). Never commit keystores or credentials. Without `key.properties`, release builds fall back to debug signing.

---

## Verification Matrix

Every `v3.1.0` release passes **1,672 / 1,672** real-boundary automated tests (`0` failures, `0` analyzer issues), plus deep Android APK audits, Playwright Chromium website QA, and a live headless Xvfb Linux desktop smoke test:

| Suite | Result | Real-Boundary Coverage |
| --- | ---: | --- |
| **Native C Extractor (ASan + UBSan + LSan)** | **24 / 24 PASS** | ARMv8 HW/SW SHA-256, DirFD LRU 0-FD-leak, `RLIMIT_NOFILE` pool flush, worker `EACCES`, PAX/symlink bounds, Tar-Slip/escape & 5k-file benchmark |
| **Native C Crypto Core (Embedded + Standalone ASan/UBSan/LSan)** | **9 / 9 PASS (×2 modes)** | 43 symbols, 8-way AES-GCM v2 + v1 compat, 8-way AVX2 ChaCha20, SHA-NI/SHA-512, pre-keyed CTR/HMAC, fused ETM, RFC 7748 X25519 (incl. low-order rejection) & HW↔SW parity |
| **Python Tooling, Contract, Pruning, Zopfli & Repo Health** | **48 / 48 PASS** | `check_feather_contract.py` (`v3.1.0`), `check_repo_health.py`, `prune_flutter_assets`, `recompress_apk_zopfli`, `check_apk_jni` & `pins.json` (`android=241, ohos=278`) |
| **Node Runtime (`runtime/tests/`)** | **51 / 51 PASS** | `boot-cache.mjs`, `direct-dns-addrconfig.mjs`, `direct/dns.mjs`, `direct/modules.mjs` & `direct/process-environment.mjs` |
| **GitHub Pages Production Website (`site/feather/`)** | **7 / 7 PASS (+9 static checks)** | Strict CSP, nested 404 `<base href="/dsh-Go/">`, 100% EN/ZH parity, trusted GitHub URL/filename/tag validation, brand raster dimensions & Chromium responsive QA |
| **`packages/dartssh2` (Live Native FFI)** | **780 / 780 PASS** | **Live `libfeather_crypto.so` FFI `2,592–2,657 MB/s` (`3,107×–3,123×` vs PointyCastle)**, X25519 KEX, fused ETM, real channel uplink backpressure (`waitForWritable`) & bounds hardening |
| **`packages/dsh_client` (30 suites)** | **432 / 432 PASS** | Dual-lane `DshDecoderWorker` isolate, contiguous event log, binary-search fork lookup, full denylist compaction, zero-expand error extraction, HTTPS/multipart/WS & SemVer |
| **Flutter (`feather/`) Strict Analyze + E2E + UI** | **205 / 205 PASS** | Desktop bridge/secret store/adaptive `>=900px` split-pane/`Ctrl+K`, CJK/`snake_case` Markdown fast-path, smart auto-follow scroll, concurrency/delete races, SSH-2.0 E2E, `320×568 @ 1.3×` & WCAG AA |
| **Android Kotlin JUnit + Real Host-Linux JNI** | **116 / 116 PASS** | Real JVM ↔ JNI ↔ `libfeather_extract.so` (`-Dfeather.requireHostJni=true`), throttled state saves, `diagnosticsCacheGen` TOCTOU protection, Schema-2 delta/rollback & `/bin/sh` supervision |

---

## Repository Layout

| Path | Contents |
| --- | --- |
| [`feather/`](feather/) | **DSH Feather v3 primary app**: multi-platform Flutter client (Android/Linux/macOS/Windows/iOS), 6-permission Android project, 43-API C11/SIMD crypto & native extractor |
| [`packages/dsh_client/`](packages/dsh_client/) | Pure-Dart client, dual-lane persistent worker isolate & high-speed transcript reducer for DeepSeek Harness `dsh web` |
| [`packages/dartssh2/`](packages/dartssh2/) | Pure-Dart + C11/SIMD FFI hardware-accelerated SSH-2.0 client, X25519 KEX, fused ETM & backpressured local port forwarding |
| [`site/feather/`](site/feather/) | **DSH Feather production website** (deployed to GitHub Pages; zero-CDN static site, strict CSP, EN/ZH parity & automated tests) |
| [`docs/brand/`](docs/brand/) | 100% original AGPL-3.0 brand visual suite (logo, wordmark, banner, poster & architecture diagram SVG + high-DPI PNGs) |
| [`runtime/`](runtime/) | Android Linux runtime builder (Schema-2 layered `r17`), PRoot/Tawcroot helpers & engine patches |
| [`tooling/`](tooling/) | Toolchain setup, `build-feather.sh`, `package-linux.sh`, `generate_brand_assets.py`, `check_repo_health.py`, asset pruner, Zopfli recompressor & strict artifact audits |
| [`app/`](app/) | Legacy upstream-derived full Flutter app (retained as v1 reference) |
| [`packages/dsh_remote/`](packages/dsh_remote/) | Dart client for DSHarness Remote (legacy v1 reference) |
| [`sdk/plugin-kit/`](sdk/plugin-kit/) · [`examples/plugins/`](examples/plugins/) | Native plugin authoring kit & examples (MIT) |
| [`docs/`](docs/) | Architecture notes, brand visuals, and reference documentation |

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
- See [CREDITS.md](CREDITS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), [SECURITY.en.md](SECURITY.en.md), [CONTRIBUTING.en.md](CONTRIBUTING.en.md), [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).


## Support

<p align="center">
  If <strong>DSH Feather</strong> saves you time, consider supporting ongoing development:
</p>
<p align="center">
  <a href="https://buymeacoffee.com/mjyoke1111" target="_blank" rel="noopener noreferrer">
    <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="48">
  </a>
</p>
<p align="center"><sub>DSH Feather is an unofficial community client inspired by DeepSeek Harness. Not affiliated with or endorsed by DeepSeek. DeepSeek names and marks belong to their respective owners.</sub></p>
