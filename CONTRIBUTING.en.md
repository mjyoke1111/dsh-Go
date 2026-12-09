# Contributing

[中文](CONTRIBUTING.md) · [Website](https://mjyoke1111.github.io/dsh-Go/) · [Project Home](README.en.md) · [Security Policy](SECURITY.en.md)

Thank you for your interest in **DSH Feather** (`mjyoke1111/dsh-Go`) — an independent **AGPL-3.0** ultra-lightweight multi-platform derivative of [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) targeting **Android, Linux, macOS, Windows, and iOS**, with the primary app in `feather/` and the official static website in `site/feather/`.

> [!NOTE]
> All DSH Feather issues and changes stay inside `mjyoke1111/dsh-Go`. Do not submit fork-specific pull requests back to upstream `ccch1mneyyy/dsh-Go`, and never modify the verbatim root `LICENSE` or the untouched upstream `site/home/` directory.

## Reporting Issues & Proposing Features

- **Bug Reports & Feature Requests**: Use the repository's [Issue templates](https://github.com/mjyoke1111/dsh-Go/issues/new/choose). Include your DSH Feather version (e.g., `3.1.0`), platform & OS version (Android/Linux/macOS/Windows/iOS), connection mode (`Local Engine`, `SSH Tunnel`, or `Direct HTTP`), and minimal reproduction steps.
- **Security Vulnerabilities**: Never disclose exploits, API keys, launch tokens, or SSH private keys in public issues. Report privately via [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories/new) (see [SECURITY.en.md](SECURITY.en.md)).
- **Larger Changes**: For changes affecting protocols, Android permissions, native C11 crypto (`feather_crypto.{h,c}`), Schema-2 runtime contracts, or persisted formats, open an issue to discuss the design first.

## Development Setup

Follow [README.en.md](README.en.md#build-from-source-feather) to prepare a Linux x86_64 development environment:

- **Flutter / Dart**: Flutter `3.47.7+`, Dart `^3.13.0` (matching [`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml)).
- **Android / NDK**: JDK 17, Gradle `9.3.1`, Android SDK 36, NDK `28.2.13676358`, CMake `3.22.1`.
- **Linux Desktop & Native C11 Tests**: `gcc`/`clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`, `liblzma-dev`, `libsecret-1-dev`, `libjsoncpp-dev`, `xvfb`.
- **Node.js & Python**: Node `24+` (for `site/feather/` and `runtime/tests/`), Python `3.11+` + PyYAML (for `tooling/check_repo_health.py` and tooling audits).
- Local development and testing do not require the maintainer's release keystore (`feather/android/key.properties` is gitignored and must never be committed).

## Guidelines

- **Preserve the Minimal Footprint & 6-Permission Boundary**: Keep [`feather/android/app/src/main/AndroidManifest.xml`](feather/android/app/src/main/AndroidManifest.xml) strictly within its 6 minimal permissions plus `tools:node="remove"` guards, and avoid unnecessary native or transitive bloat.
- **Keep Contracts & Repo Health in Sync**: Any change to `feather/pubspec.yaml` version or `feather/lib/core/runtime_contract.dart` constants must stay synchronized with `feather/lib/state/update_checker.dart` and `feather/android/.../FeatherRuntimeDownloader.kt` (enforced automatically by `tooling/check_repo_health.py`, CI, and `tooling/build-feather.sh`).
- **Native C11 Crypto & License Registry**: Changes to `feather/android/app/src/main/cpp/feather_crypto.{h,c}` must pass `-Wall -Wextra -Werror` and ASan + UBSan + LSan in both embedded and standalone (`FEATHER_CRYPTO_STANDALONE=1`) modes. Keep `feather/assets/fonts/OFL.txt` registered with Flutter's `LicenseRegistry`.
- **Brand & Website Boundary**: All original AGPL-3.0 brand visuals and website sources live in `docs/brand/` and `site/feather/`. Never modify or deploy upstream `site/home/`.
- **Real-Boundary Testing**: Behavior changes and bug fixes must include automated tests; UI changes should verify zero overflow at `320×568` + `1.3×` text scale, `>=900px` adaptive split-pane layouts, and WCAG AA contrast in both light and dark themes.
- **Bilingual Docs & Attribution**: Keep paired Chinese/English root docs (`README`, `CONTRIBUTING`, `SECURITY`) in sync. Record provenance and license compatibility in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [ASSETS.md](ASSETS.md) whenever adding third-party code or assets.

## Verification Commands

Run these from the repository root according to the scope of your changes and record actual results honestly:

### 1. DSH Feather v3 Primary App (`feather/`) & Repo Health

```bash
# Whole-repo health gate (Schema-2 contract, GitHub YAML, Markdown links, 6-perm manifest, LICENSE, Pages + site/feather)
python3 -m unittest tooling/test_check_repo_health.py
python3 tooling/check_repo_health.py

# Compile standalone libfeather_crypto.so for live Dart FFI hardware crypto verification
gcc -std=c11 -O3 -shared -fPIC -DFEATHER_CRYPTO_STANDALONE=1 \
  -Wall -Wextra -Werror -fvisibility=hidden \
  feather/android/app/src/main/cpp/feather_crypto.c -o /tmp/libfeather_crypto.so

# Dart static analysis + unit / widget / real loopback HTTP+WS & SSH-2.0 E2E tests (live C11/FFI)
(cd feather && flutter pub get && flutter analyze && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so flutter test --reporter expanded)

# Native C11 crypto (embedded + standalone) & Zstandard + Fused SHA-256 extractor tests (ASan + UBSan + LSan)
(cd feather/android/app/src/main/cpp && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 \
    -c zstddeclib.c -o /tmp/zstddeclib.o && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 -Wall -Wextra -Werror \
    feather_extract.c feather_extract_test.c /tmp/zstddeclib.o -lpthread -o /tmp/feather_extract_test && \
  ASAN_OPTIONS=detect_leaks=1 /tmp/feather_extract_test && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 -DFEATHER_CRYPTO_TEST_HOOKS \
    -Wall -Wextra -Werror feather_extract.c feather_crypto.c feather_crypto_test.c /tmp/zstddeclib.o \
    -lpthread -o /tmp/feather_crypto_test_emb && \
  ASAN_OPTIONS=detect_leaks=1 /tmp/feather_crypto_test_emb && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -DFEATHER_CRYPTO_STANDALONE=1 -DFEATHER_CRYPTO_TEST_HOOKS -Wall -Wextra -Werror \
    feather_crypto.c feather_crypto_test.c -o /tmp/feather_crypto_test_sa && \
  ASAN_OPTIONS=detect_leaks=1 /tmp/feather_crypto_test_sa && \
  rm -f /tmp/zstddeclib.o /tmp/feather_extract_test /tmp/feather_crypto_test_emb /tmp/feather_crypto_test_sa)

# Android Kotlin JUnit 4 + real host-Linux JNI (.so) integration tests
(cd feather/android && ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true --no-daemon)

# Full contract check, obfuscated arm64 APK build + strict audit, and deterministic Linux x64 packaging
bash tooling/build-feather.sh --strict --out dist/
(cd feather && flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux)
bash tooling/package-linux.sh --out dist-linux
```

### 2. Shared Packages, Official Website & Runtime Scripts

```bash
(cd packages/dsh_client && dart pub get && dart analyze && dart test)
(cd packages/dartssh2 && dart pub get && dart analyze && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so dart test)
node site/feather/scripts/check-site.mjs && node --test site/feather/tests/site.test.mjs
node --test runtime/tests/boot-cache.test.mjs runtime/tests/direct-dns-addrconfig.test.mjs runtime/tests/direct/*.test.mjs
```

### 3. CI/CD Workflows

- **Primary Multi-Platform CI & SemVer Release**: [`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml) runs `dart-verify` (with live `libfeather_crypto.so` FFI), `node-runtime-verify` (including `check_repo_health.py`, `site/feather`, and dual-mode ASan/UBSan/LSan native crypto tests), `kotlin-verify`, `build-apk`, `build-linux` (via `tooling/package-linux.sh`), `build-macos`, `build-windows`, `build-ios-unsigned`, and unified multi-platform `release` publishing with a single `SHA256SUMS.txt`.
- **Website Validation & Deployment**: [`.github/workflows/pages.yml`](.github/workflows/pages.yml) runs read-only checks on pull requests and automatically deploys `site/feather/public` to [GitHub Pages](https://mjyoke1111.github.io/dsh-Go/) on `main` pushes and published releases when GitHub Actions is enabled; when Actions is disabled on the repo/account, release artifacts are built via `tooling/build-feather.sh --strict` and `tooling/package-linux.sh`, and `site/feather/public` is published directly to the `gh-pages` branch (see [site/feather/README.md](site/feather/README.md)).
- **Automated Dependency Updates**: [`.github/dependabot.yml`](.github/dependabot.yml) schedules weekly updates for GitHub Actions and Pub dependencies (`feather`, `packages/dsh_client`, `packages/dartssh2`).
- Legacy upstream workflows inherited alongside the v1 `app/` reference (`ci.yml`, `ios-*`, `ohos-*`, `runtime.yml`, etc.) are gated to `ccch1mneyyy/dsh-Go`.

## Pre-Submission Checklist

1. Inspect `git diff` to ensure zero secrets, real tokens, `key.properties`, `*.jks`, private transcripts, or build caches are staged.
2. Follow our [Code of Conduct](CODE_OF_CONDUCT.md) and keep discussions constructive and evidence-driven. Contributors remain responsible for reviewing, testing, and maintaining any AI-assisted changes.
