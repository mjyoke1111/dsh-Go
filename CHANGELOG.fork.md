# Fork Changelog (`mjyoke1111/dsh-Go`)

This file records modifications made in the `mjyoke1111/dsh-Go` development fork relative to upstream [`ccch1mneyyy/dsh-Go`](https://github.com/ccch1mneyyy/dsh-Go).

## Unreleased — Fork Playground Setup (based on upstream `2ec172d`, `1.7.0`)

### Added
- **Side-by-side Android Dev build (`--dev` / `DSH_DEV_BUILD=1`)**:
  - `app/android/app/build.gradle.kts`: Added `DSH_DEV_BUILD=1` option setting `applicationIdSuffix = ".dev"` (`io.github.ccch1mneyyy.dsh_app.dev`), app label `DSH Go Dev`, rewritten static shortcuts `targetPackage`, and a distinct teal-emerald adaptive icon background (`#FF38B2AC` -> `#FF0F766E`).
  - `tooling/build-apk.sh`: Added `--dev` CLI flag (mutually exclusive with `--side`, `--run`, `--beta`; disables star prompt).
- **GitHub Actions Android Dev APK Workflow**:
  - `.github/workflows/fork-android-apk.yml`: Runs on standard GitHub-hosted `ubuntu-24.04` runners on `v*-dev.*` tags and `workflow_dispatch`. Builds and caches the `arm64-v8a` runtime + `libtawcroot.so`, runs `flutter analyze`, signs with optional `ANDROID_KEYSTORE_*` repository secrets (or generates a clean ephemeral dev keystore), verifies `aapt2` side-by-side package metadata, uploads workflow artifacts, and publishes a GitHub Pre-release with APK + `SHA256SUMS.txt`.
- **Attribution & Compliance Docs**:
  - Added `CREDITS.md`, `CHANGELOG.fork.md`, and fork attribution notices at the top of `README.md` and `README.en.md` while keeping `LICENSE` (AGPL-3.0), `ASSETS.md`, and `THIRD_PARTY_NOTICES.md` intact.

### Changed
- **Gated Upstream-Only Workflows**:
  - Added `if: github.repository == 'ccch1mneyyy/dsh-Go'` guards to `.github/workflows/ohos-compile.yml`, `.github/workflows/ios-compile.yml`, `.github/workflows/ios-guest.yml`, `.github/workflows/ios-ui-tour.yml`, and `.github/workflows/release-apk.yml` (joining existing upstream guards in `pr-gate.yml` and `ohos-release-dispatch.yml`) so fork pushes do not fail on macOS/OHOS/self-hosted upstream jobs.
