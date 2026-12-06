<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  A lightweight, efficiency-first Android mobile client for DeepSeek Harness — with both an on-device Linux / Node.js / DSH runtime and remote SSH / DSHarness Remote host support.
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img alt="Android 8+" src="https://img.shields.io/badge/Android-8%2B-0F766E?style=flat-square&logo=android&logoColor=white&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="License AGPL-3.0" src="https://img.shields.io/badge/license-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

> [!NOTE]
> **Attribution & Fork Notice**: **DSH Feather** (`mjyoke1111/dsh-Go`) is an independent **AGPL-3.0** derivative based on [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)), running and connecting to the open-source [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness).
> It ships with its own Android package IDs (`io.github.mjyoke1111.dsh_feather` and dev track `io.github.mjyoke1111.dsh_feather.dev`) and original AGPL-3.0 branding & artwork, so it installs cleanly side-by-side with official DSH Go. See [CREDITS.md](CREDITS.md), [ASSETS.md](ASSETS.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [CHANGELOG.fork.md](CHANGELOG.fork.md).

## Highlights

DSH Feather focuses on **low RAM, low battery drain, and a calm, focused mobile experience** without giving up on-device or remote DeepSeek Harness capabilities:

- **Mobile Efficiency Core**:
  - **Smart Local Engine Auto-Hibernate**: Automatically stops an idle on-device engine after 3 minutes in the background or 15 seconds after switching to a remote host (never interrupting active turns or subagents), and transparently restarts it when returning to the local host.
  - **Turn-Scoped WakeLocks**: Local and remote foreground services hold CPU `PARTIAL_WAKE_LOCK` only during installation, startup, or active turns, releasing it immediately when idle.
  - **Lower GPU & Memory Footprint**: Disables heavy blur and fluid animations by default, caps Flutter's decoded image cache (`24 MiB / 40 entries`) with background/memory-pressure eviction, tightens local Node.js V8 heap and `UV_THREADPOOL_SIZE` caps, and coalesces high-frequency streaming bursts.
  - **Instant Cold Launch**: Skips the 4.3-second splash animation and reveals the workspace as soon as the app is ready.
- **Full On-Device & Remote DSH Capabilities**:
  - **On-device runtime**: Install Ubuntu, Node.js, and DSH directly inside the app — no root and no separate Termux required.
  - **Remote connections**: Connect to DSH on a desktop or server via SSH or [DSHarness Remote](https://github.com/liguobao/ds-harness-remote) (MIT) by Li Guobao (`liguobao`).
  - **Chat, tools & workspace**: Model switching, mid-turn steering and queuing, folded reasoning/tool steps, image & file attachments, voice input, native plugin cards, and one-tap switching to the web interface.
  - **Phone control**: Opt-in accessibility-based screen reading and actions with three confirmation modes, sensitive-action safeguards, and instant pause/stop.
  - **Adaptive UI & bilingual support**: Responsive phone, landscape, and tablet layouts, English and Chinese UI, customizable themes, share cards, and end-to-end encrypted replay links.

Capabilities vary by host and transport; see [Engine and remote hosts](docs/guide/en/03-engine-hosts.md) and the [user guide](docs/guide/README.md).

## Download & Install

Requirements: **Android 8.0 (API 26) or later** (64-bit `arm64-v8a` for phones; `x86_64` for emulators; no 32-bit ARM build).

1. Download the latest `arm64` APK (for example `dsh-feather-dev-<version>-arm64.apk`) and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/mjyoke1111/dsh-Go/releases).
2. Package IDs:
   - Release: `io.github.mjyoke1111.dsh_feather` (label: `DSH Feather`)
   - Dev side-by-side track: `io.github.mjyoke1111.dsh_feather.dev` (label: `DSH Feather Dev`, teal launcher icon — coexists cleanly alongside `DSH Feather` and official DSH Go)
3. On first launch, either set up the bundled on-device runtime (~1 GB free space) or connect straight to a remote host without installing the local runtime.
4. Configure your model provider and credentials for the chosen host and start chatting.

> Note: The local runtime uses compatible PRoot startup by default, and Android builds target APK sideloading rather than Google Play. APKs signed with different keys cannot update each other in place; verify signatures and back up important data before reinstalling.

## Data, Permissions & Disclaimer

DSH Feather is an unofficial community project. **It is not affiliated with, endorsed by, or a representative of DeepSeek.**

- **Third-party providers & billing**: The DSH engine runs on your phone or remote host; model requests go to the provider you configure and are billed according to your account with that provider.
- **Tool & phone-control risks**: Shell commands, file edits, and phone-control actions have real-world effects. Keep default confirmations and safeguards enabled, grant only necessary permissions, and avoid unattended irreversible actions (see the [phone-control guide](docs/guide/en/04-phone-control.md)).
- **No warranty**: Provided “as is” to the extent permitted by law; see sections 15–17 of [LICENSE](LICENSE).

## Build from Source

The build workflow targets **Linux x86_64** (JDK 17, Flutter 3.47.7, Dart `^3.13.5`, Android SDK/NDK):

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

bash tooling/setup-toolchain.sh
source tooling/env.sh
flutter --version
java -version

bash runtime/build-runtime.sh arm64-v8a
# Build DSH Feather release APK (without proprietary Live2D companion pack)
DSH_BETA_TOKEN_FILE= bash tooling/build-apk.sh --no-companion -f arm64 --keep-daemon

# Build side-by-side DSH Feather Dev APK
DSH_BETA_TOKEN_FILE= bash tooling/build-apk.sh --dev --no-companion --no-star -f arm64 --keep-daemon
```

Artifacts are written to `app/build/app/outputs/flutter-apk/` (`--dev` also writes `dsh-feather-dev-<version>-arm64.apk`). To preview build commands without compiling:

```bash
DSH_BETA_TOKEN_FILE= bash tooling/build-apk.sh --dev --dry-run -f arm64
```

Without `app/android/key.properties`, local release builds fall back to debug signing. Never commit keystores or signing credentials.

## Repository Layout

| Path | Contents |
| --- | --- |
| `app/` | Flutter UI, Android Kotlin implementation, and in-progress iOS project |
| `packages/dsh_client/` | Dart client for the DSH Web API |
| `packages/dsh_remote/` | Dart client for DSH Remote |
| `runtime/` | Android Linux runtime assembly, engine patches, and app bridge |
| `sdk/plugin-kit/` | Native plugin authoring kit (MIT) |
| `examples/plugins/` | Example plugins (MIT) |
| `docs/guide/`, `docs/plugins/` | User guides and plugin authoring guides |
| `tooling/` | Toolchain, Android APK build, and verification scripts |

## License & Acknowledgments

This project's source code is licensed under **[GNU AGPL-3.0](LICENSE)**; `sdk/` and `examples/` remain **MIT**. All non-AGPL upstream brand marks, mascot packs, and showcase images have been removed and replaced with original AGPL-3.0 DSH Feather artwork; see [ASSETS.md](ASSETS.md).

- **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)** (original author [ccch1mneyyy](https://github.com/ccch1mneyyy)): Upstream AGPL-3.0 codebase for DSH Feather.
- **[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)**: The open-source agent engine DSH Feather runs and connects to (*Inspired by DeepSeek Harness*).
- **[ds-harness-remote](https://github.com/liguobao/ds-harness-remote)** (MIT): Remote host connection protocol and reference client.
- Full upstream credits and third-party dependency notices are in [CREDITS.md](CREDITS.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

<p align="center"><sub>DSH Feather is an unofficial community client inspired by DeepSeek Harness. It is not affiliated with or endorsed by DeepSeek. DeepSeek names and marks belong to their owners.</sub></p>
