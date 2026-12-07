# Contributing

[中文](CONTRIBUTING.md) · [Project Home](README.en.md) · [Security Policy](SECURITY.en.md)

Thank you for your interest in **DSH Feather** (`mjyoke1111/dsh-Go`) — an independent **AGPL-3.0** lightweight Android mobile derivative of [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go), with the primary app in `feather/`.

> [!NOTE]
> All DSH Feather issues and changes stay inside `mjyoke1111/dsh-Go`. Do not submit fork-specific pull requests back to upstream `ccch1mneyyy/dsh-Go`.

## Reporting Issues & Proposing Features

- **Bug Reports & Feature Requests**: Use the repository's [Issue templates](https://github.com/mjyoke1111/dsh-Go/issues/new/choose). Include your DSH Feather version, Android version & ABI, connection mode (`Local Engine`, `SSH Tunnel`, or `Direct HTTP`), and minimal reproduction steps.
- **Security Vulnerabilities**: Never disclose exploits, API keys, launch tokens, or SSH private keys in public issues. Report privately via [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories/new) (see [SECURITY.en.md](SECURITY.en.md)).
- **Larger Changes**: For changes affecting protocols, Android permissions, Schema-2 runtime contracts, or persisted formats, open an issue to discuss the design first.

## Development Setup

Follow [README.en.md](README.en.md#build-from-source-feather) to prepare a Linux x86_64 development environment:

- **Flutter / Dart**: Flutter `3.47.7+`, Dart `^3.13.0` (matching `.github/workflows/feather-ci.yml`).
- **Android / NDK**: JDK 17, Gradle `9.3.1`, Android SDK 36, NDK `28.2.13676358`, CMake `3.22.1`.
- **Node.js**: Node `22+` (for `runtime/tests/*.test.mjs`).
- Local development and testing do not require the maintainer's release keystore (`feather/android/key.properties` is gitignored and must never be committed).

## Guidelines

- **Preserve the Minimal Footprint & 6-Permission Boundary**: Keep `feather/android/app/src/main/AndroidManifest.xml` strictly within its 6 minimal permissions and avoid unnecessary native or transitive bloat.
- **Keep Contracts in Sync**: Any change to `feather/pubspec.yaml` version or `feather/lib/core/runtime_contract.dart` constants must stay synchronized with `feather/lib/state/update_checker.dart` and `feather/android/.../FeatherRuntimeDownloader.kt` (enforced automatically by CI and `tooling/build-feather.sh`).
- **Real-Boundary Testing**: Behavior changes and bug fixes must include automated tests; UI changes should verify zero overflow at `320×568` + `1.3×` text scale and WCAG AA contrast in both light and dark themes.
- **Bilingual Docs & Attribution**: Keep paired Chinese/English root docs (`README`, `CONTRIBUTING`, `SECURITY`) in sync. Record provenance and license compatibility in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) whenever adding third-party code or assets.

## Verification Commands

Run these from the repository root according to the scope of your changes and record actual results honestly:

### 1. DSH Feather v2 Primary App (`feather/`)

```bash
# Dart static analysis + unit / widget / real loopback HTTP+WS & SSH-2.0 E2E tests
(cd feather && flutter pub get && flutter analyze && flutter test --reporter expanded)

# Native C Zstandard + Fused SHA-256 extractor tests (ASan + UBSan)
(cd feather/android/app/src/main/cpp && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 \
    -c zstddeclib.c -o /tmp/zstddeclib.o && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 -Wall -Wextra -Werror \
    feather_extract.c feather_extract_test.c /tmp/zstddeclib.o -lpthread -o /tmp/feather_extract_test && \
  /tmp/feather_extract_test && rm -f /tmp/zstddeclib.o /tmp/feather_extract_test)

# Android Kotlin JUnit 4 + real host-Linux JNI (.so) integration tests
(cd feather/android && ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true --no-daemon)

# Full contract check, parallel tests, obfuscated arm64 APK build & strict 6-permission/size audit
bash tooling/build-feather.sh --strict --out dist/
```

### 2. Shared Packages & Runtime Scripts

```bash
(cd packages/dsh_client && dart pub get && dart analyze && dart test)
(cd packages/dartssh2 && dart pub get && dart analyze && dart test)
node --test runtime/tests/*.test.mjs
```

### 3. CI Workflows

- Active CI & SemVer release automation for DSH Feather v2 lives in [`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml) (`dart-verify`, `kotlin-verify`, `build-apk`, and tag-gated `release`).
- Legacy upstream workflows inherited alongside the v1 `app/` reference (`ci.yml`, `ios-*`, `ohos-*`, `runtime.yml`, etc.) are gated to `ccch1mneyyy/dsh-Go`.

## Pre-Submission Checklist

1. Inspect `git diff` to ensure zero secrets, real tokens, `key.properties`, `*.jks`, private transcripts, or build caches are staged.
2. Follow our [Code of Conduct](CODE_OF_CONDUCT.md) and keep discussions constructive and evidence-driven. Contributors remain responsible for reviewing, testing, and maintaining any AI-assisted changes.
