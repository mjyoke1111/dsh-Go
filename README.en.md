<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  A 12.49 MB ultra-lightweight Android mobile client for DeepSeek Harness — with an official DeepSeek / DSH Desktop UI, multi-connection SHA-256 verified local Linux / Node.js / DSH runtime, and Keystore-encrypted TOFU-pinned SSH Tunnel &amp; Direct HTTP remote hosts.
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img alt="APK 12.49 MB (-94.4%)" src="https://img.shields.io/badge/APK-12.49%20MB%20(-94.4%25)-415FF2?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img alt="Android 8+ arm64" src="https://img.shields.io/badge/Android-8%2B%20arm64-0F766E?style=flat-square&logo=android&logoColor=white&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/Permissions-6%20Minimal-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="License AGPL-3.0" src="https://img.shields.io/badge/license-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

> [!NOTE]
> **Attribution & Fork Notice (GNU AGPL-3.0)**: **DSH Feather** (`mjyoke1111/dsh-Go`) is an independent **AGPL-3.0** derivative based on [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)), running and connecting to the open-source [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness).
> DSH Feather v2 (`feather/`) is a clean-slate lightweight mobile rewrite shipping under its own package ID (`io.github.mjyoke1111.dsh_feather`) and 100% original AGPL-3.0 branding & artwork, so it installs cleanly side-by-side with official DSH Go with full data isolation. See [CREDITS.md](CREDITS.md), [ASSETS.md](ASSETS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).

## Why DSH Feather v2 (`feather/`)

| Aspect | Upstream Baseline (`app/`) | DSH Feather v2 (`feather/`) |
| --- | --- | --- |
| Release APK Size | `222.71 MB` | **`12.49 MB` (-94.4% vs upstream, -1.12 MB vs v2.2.0)** |
| Android Permissions | Accessibility, overlay, speech, camera, storage, etc. | **Exactly 6 minimal permissions (Play-Protect-clean)** |
| Local Linux / Node / DSH Runtime | Bundled inside APK | **On-demand `runtime-arm64-v8a-r15` (resumable HTTP Range + SHA-256 verified)** |
| Signing & Upgrades | Ephemeral dev signing | **Persistent release keystore (seamless in-place upgrades)** |
| Interface | Glass/blur + companion mascot + voice | **Official DeepSeek / DSH Desktop minimal flat UI** |

- **12.49 MB APK (`-94.4%`) & On-Demand SHA-256 Verified Local Runtime**:
  - The APK bundles only 5 tiny native helper binaries (~`0.25 MB` compressed for PRoot / Tawcroot) — stripping the bundled 148 MB rootfs, unused `libsqlite3.so`, ONNX speech models, OCR, WebRTC, and companion mascot packs, with Dart `--obfuscate --split-debug-info` and R8 shrinking enabled.
  - When you want on-device agent execution, tap once to download the pinned **`runtime-arm64-v8a-r15`** bundle (Ubuntu 24.04 + Node.js 24.22.1 + DSH CLI) with **resumable HTTP `Range` downloads** and strict **manifest + rootfs SHA-256 verification**. If you only connect to remote servers, you never need to download the local runtime.
- **Play-Protect-Clean 6-Permission Audit**:
  - Zero accessibility service, zero screen overlay, zero phone-control automation, zero camera, microphone, location, or external storage permissions — with explicit `tools:node="remove"` rules blocking transitive plugin permission merges.
  - The merged manifest requests strictly **6 permissions**: `INTERNET`, `ACCESS_NETWORK_STATE`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE`, `POST_NOTIFICATIONS`, and `WAKE_LOCK`.
- **Official DeepSeek / DSH Desktop Daily-Driver UI**:
  - **Calm, flat, zero-clutter workspace**: Matte Pure Paper light (`#FFFFFF` / `#F7F8FA`) and DeepSeek Charcoal dark (`#13151A` / `#1A1D24`) themes, razor-sharp 1px hairlines, zero blur/glow/shadow, and instant cold launch directly into chat.
  - **Daily-driver controls**: One-tap **`DeepThink`** toggle pill, **0ms optimistic message echo**, **per-session persistent drafts**, **`/` slash-command autocomplete palette**, **in-chat search & jump**, **Regenerate / Edit & Resend / Branch**, live **TTFT · tok/s telemetry pill**, collapsible **`Tasks`** strip, floating `↓` scroll-to-bottom button, and togglable subtle haptics.
  - **Complete agent workflow**: Model & reasoning effort picker, collapsible streaming thinking blocks, monospace tool call cards, command approval & question banners, image/file attachments, and paginated chat history.
- **SSH Tunnel & Direct HTTP Remote Hosts**:
  - Connect straight to any remote `dsh web` instance via **Direct HTTP / WS** or built-in **`dartssh2` SSH Tunnel** (password or PEM private key import).
  - Built-in live **Test Connection** button inside the host editor verifies reachability, latency, and launch token auth before saving.
- **Hyper-Speed Core & Low-RAM Efficiency (`v2.2.0`–`v2.3.0`)**:
  - **11× Faster Transcript Core & 0ms Session Switching**: Measured `ChatTranscript5000` (5,000 events / 1,800 tools) dropped from `288.24 ms` → **`25.96 ms` (`11.1×` faster)** for `append_items` and `471.28 ms` → **`60.57 ms` (`7.8×` faster)** for `append_all`; in-memory LRU cache with `resumeFromSeq` cursor catch-up + frame-1 SWR cache make cold launches and session switches instantaneous.
  - **Settled/Live Dual-Sliver Isolation & O(1) Markdown Fast-Path**: `CustomScrollView` separates settled items (`SliverList` + `findChildIndexCallback`) from the live streaming tail so 32ms token deltas trigger **zero** settled-row rebuilds; `FeatherMarkdownSplitter` fast-paths plain inline deltas in O(1), syntax grammars load lazily on first use, and `SelectionArea` is deferred until settled.
  - **Segmented Parallel Download, Pipelined Multi-Core Extraction & Hardened Security**: 4–6 worker HTTP `Range` dynamic-chunk runtime downloads with pipelined SHA-256 verification, work-stealing XZ decoding + 4-thread `O_NOFOLLOW` tar writer pool, **Android Keystore AES-256-GCM** credential encryption, **SSH TOFU host-key pinning**, AEAD cipher reuse, and keepalive-timeout + `NetworkCallback` auto-reconnect.
  - Automatic local engine hibernation after 3 minutes idle in the background or 15 seconds after switching to a remote host, turn-scoped `PARTIAL_WAKE_LOCK`, and on-demand SemVer **Check for Updates** in Settings.

## Download & Install

Requirements: **Android 8.0 (API 26) or later**, 64-bit **`arm64-v8a`** device.

1. Download the latest stable release (e.g., `v2.3.0`) `dsh-feather-v<version>-android-arm64.apk` and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/mjyoke1111/dsh-Go/releases).
2. Package ID is `io.github.mjyoke1111.dsh_feather` (app label `DSH Feather`), signed with a persistent release keystore for seamless upgrades and clean side-by-side coexistence alongside official DSH Go.
3. Launch and choose your workflow:
   - **Remote first**: Tap the host pill or **Connect Remote / SSH Host**, enter your Direct HTTP launch URL or SSH tunnel credentials, click **Test Connection**, and save.
   - **On-device local engine**: Tap **Install Local Engine (~148 MB)** to download and SHA-256 verify `runtime-arm64-v8a-r15`, then add your DeepSeek API key or a custom OpenAI/Anthropic-compatible provider in **Settings**.

> Note: DSH Feather is distributed via GitHub Releases sideloading. The optional local runtime runs inside app-private storage via PRoot / Tawcroot with no root or Termux required.

## Data, Permissions & Disclaimer

DSH Feather is an unofficial community project. **It is not affiliated with, endorsed by, or a representative of DeepSeek.**

- **Third-party providers & billing**: Model requests are sent directly to the provider you configure (DeepSeek or custom routes) and billed under your own account terms.
- **Agent tool execution risks**: Shell commands and file edits on your phone or remote host have real-world effects. Keep command approvals enabled and review sensitive operations before approving.
- **No warranty**: Provided “as is” to the extent permitted by law; see sections 15–17 of [LICENSE](LICENSE).

## Build from Source (`feather/`)

Targets **Linux x86_64** (JDK 17, Flutter 3.47+, Dart `^3.13.0`, Android SDK/NDK):

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

# 1. Optional: set up the pinned Flutter / JDK / Android toolchain
bash tooling/setup-toolchain.sh
source tooling/env.sh

# 2. Build the 5 small PRoot / Tawcroot arm64 native helpers (~0.25 MB into runtime/out*/jniLibs)
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# 3. Verify Dart/Kotlin contracts, run parallel Flutter + Kotlin tests, build obfuscated R8 APK & run strict 6-permission/size audit
bash tooling/build-feather.sh --strict --out dist/
```

Release artifacts are written to `dist/dsh-feather-v<version>-android-arm64.apk` (and `feather/build/app/outputs/flutter-apk/app-release.apk`). See [feather/README.md](feather/README.md) for architecture and performance engineering notes.

- Configure `feather/android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`) to sign locally with your persistent release keystore (never commit keystores or credentials). Without `key.properties`, release builds fall back to debug signing.

## Repository Layout

| Path | Contents |
| --- | --- |
| `feather/` | **DSH Feather v2 primary app**: clean-slate Flutter UI, 6-permission Android project, and on-demand runtime plugin |
| `packages/dsh_client/` | Dart client and transcript reducer for the DeepSeek Harness `dsh web` API |
| `packages/dartssh2/` | Pure-Dart SSH client and local port forwarding |
| `runtime/` | Android Linux runtime builder (`runtime-arm64-v8a-r15`), PRoot/Tawcroot helpers, and engine patches |
| `app/` | Legacy upstream-derived full Flutter app (retained as v1 reference) |
| `packages/dsh_remote/` | Dart client for DSHarness Remote |
| `sdk/plugin-kit/` | Native plugin authoring kit (MIT) |
| `examples/plugins/` | Example plugins (MIT) |
| `docs/guide/`, `docs/plugins/` | User guides and plugin authoring guides |
| `tooling/` | Toolchain setup, Android APK build, and verification scripts |

## License & Acknowledgments

This project's source code is licensed under **[GNU AGPL-3.0](LICENSE)**; `sdk/` and `examples/` remain **MIT**. All non-AGPL upstream brand marks, mascot packs, and showcase images have been removed and replaced with original AGPL-3.0 DSH Feather vector artwork; see [ASSETS.md](ASSETS.md).

- **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)** (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)): Upstream GNU AGPL-3.0 codebase and Android runtime foundation for DSH Feather.
- **[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)**: The open-source agent engine DSH Feather runs and connects to (*Inspired by DeepSeek Harness*).
- **[ds-harness-remote](https://github.com/liguobao/ds-harness-remote)** (MIT): Remote host connection protocol and reference implementation.
- Full upstream attribution, third-party notices, and fork changelog are in [CREDITS.md](CREDITS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).

<p align="center"><sub>DSH Feather is an unofficial community client inspired by DeepSeek Harness. It is not affiliated with or endorsed by DeepSeek. DeepSeek names and marks belong to their owners.</sub></p>
