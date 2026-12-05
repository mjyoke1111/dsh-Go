# Fork Changelog (`mjyoke1111/dsh-Go`)

This file records modifications made in the `mjyoke1111/dsh-Go` development fork relative to upstream [`ccch1mneyyy/dsh-Go`](https://github.com/ccch1mneyyy/dsh-Go).

## Unreleased — DSH Feather Milestone 1: Efficiency & Low-RAM Core

### Added
- **Smart Local Engine Auto-Hibernate** (`app/lib/runtime/engine_hibernate.dart`, wired in `app/lib/app.dart`):
  - Automatically stops an idle on-device Node/DSH engine after `3 min` in the background or `15 s` after switching to a remote SSH/Relay host, and transparently restarts it on returning to the local host in the foreground.
  - Strictly blocks hibernation whenever any local turn, subagent, or active session is running (`localEngineHasActiveWorkProvider`), and skips HarmonyOS (`ohos`) where stopping the in-process runtime requires relaunch.
  - Added unit and provider tests in `app/test/runtime/engine_hibernate_test.dart`.
- **Turn-Scoped Android WakeLock Policy** (`DshService.kt`, `AndroidBackgroundProtection.kt`, `RemoteBackgroundService.kt`, `DshFlutterEngine.kt`, `app/lib/remote/remote_background.dart`, `app/lib/runtime/android_background_turns.dart`):
  - `DshService` now holds `PARTIAL_WAKE_LOCK` only during `INSTALL`, `STARTING`, or an active local turn (`WakeLockPolicy.shouldHoldRuntimeWakeLock`), releasing the CPU lock while idle while preserving the foreground service notification.
  - `RemoteBackgroundService` now tracks active remote turns (`setRemoteTurnRunning`) and holds its `PARTIAL_WAKE_LOCK` only while a remote turn is running (`WakeLockPolicy.shouldHoldRemoteWakeLock`), keeping TCP sockets alive without burning CPU while idle.
  - Ungated `androidBackgroundTurnsProvider` so local turns always signal `setTurnRunning` even when silent audio and background location are disabled.
  - Added Kotlin unit tests in `WakeLockPolicyTest.kt` and Dart tests in `app/test/runtime/android_background_turns_test.dart`.
- **Feather Efficiency & Coalescing Tests**:
  - Added `app/test/performance/feather_efficiency_test.dart` and `app/test/chat/chat_stream_coalesce_test.dart`.
- **CI Build Speed & APK Size Breakdown** (`.github/workflows/fork-android-apk.yml`):
  - Enabled writable Gradle cache (`cache-read-only: false`) and `~/.pub-cache` caching across dev builds.
  - Added pure-Python APK size breakdown reporting (`assets/runtime/`, `libapp.so`, `libflutter.so`, other `.so`, `assets/speech/`, `assets/flutter_assets/`, `classes*.dex`, `res/`, `Other`) to `$GITHUB_STEP_SUMMARY` and GitHub Pre-release notes.

### Changed
- **Feather GPU & Startup Defaults** (`app/lib/performance/performance_policy.dart`, `app/lib/ui/theme/glass.dart`, `app/lib/main.dart`, `app/lib/feel/feel.dart`):
  - Added `PerformanceDefaults.featherDefaults = true` (reset to `false` in `app/test/support/test_defaults.dart` so upstream golden tests remain unaffected): defaults `blur: false`, `fluidMotion: false`, and `petEnabled: false` in `PerformanceMode.auto`, and skips `_GlassShadowPainter` even-odd path clipping when blur is off while keeping crisp `_GlassEdgePainter` hairlines.
  - Deferred cold-start `Feel.load()` (lazy-loaded on first use via `Feel.lazyLoad = true`), removed eager `DistortionWave.precache()` and `MetalShader.load()` from `main.dart`, and removed eager `companionInitiativeProvider` warm-up from `app.dart`.
- **Bounded Mobile RAM & Adaptive Streaming Coalescing** (`app/lib/app.dart`, `app/lib/ui/web/web_view_page.dart`, `app/lib/state/chat_state.dart`):
  - Capped Flutter's decoded `ImageCache` to `24 MiB / 40 entries` (`applyFeatherMemoryBudgets`), cleared `imageCache` on `didHaveMemoryPressure()`, and cleared `imageCache` + `BotAvatar` still cache on `paused`/`hidden` lifecycle transitions.
  - Released WebView renderer memory (`about:blank` + `clearCache()`) safely on `WebViewPage.dispose()`.
  - Added `computeStreamFlushDelay`: keeps snappy `32 ms` first-token/idle latency, widens sustained foreground chunk bursts (`< 100 ms` apart) to `64 ms` under Feather defaults, uses `250 ms` while backgrounded, and keeps non-chunk events at `32 ms` with immediate flush on foreground resume.
- **Tighter V8 Heap & Libuv Thread Pool Caps** (`PerformanceRules.kt`, `PerformanceRulesTest.kt`):
  - Lowered default Node `--max-old-space-size` caps to `256 MiB` (`<= 6 GiB` RAM), `384 MiB` (`<= 8 GiB` or unknown), and `512 MiB` (`> 8 GiB`), appended `--optimize-for-size` on `<= 6 GiB` or `lowRam` devices, and capped `UV_THREADPOOL_SIZE` at `2` (`1` on single-core devices) while preserving explicit manifest/env overrides.

## Fork Playground Setup (based on upstream `2ec172d`, `1.7.0`)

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
