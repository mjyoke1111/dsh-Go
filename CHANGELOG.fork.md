# Fork Changelog (`mjyoke1111/dsh-Go`)

This file records modifications made in the `mjyoke1111/dsh-Go` development fork relative to upstream [`ccch1mneyyy/dsh-Go`](https://github.com/ccch1mneyyy/dsh-Go).

## v2.2.0 — Hyper-Speed Core, Zero-Jank Streaming & Repo Tooling Overhaul

### Performance & Architecture
- **Incremental Streaming Markdown & Bounded LRU Syntax Cache** (`feather/lib/ui/chat/markdown_splitter.dart`, `feather/lib/ui/chat/markdown_view.dart`):
  - Added `FeatherMarkdownSplitter` to split long/streaming replies (`>= 1,600` chars) at safe `gpt_markdown` segment boundaries into `RepaintBoundary`-isolated blocks that preserve exact `String` & `Widget` identity for settled prefixes — only the live tail block re-parses and repaints on incoming tokens.
  - Added bounded 96-entry LRU `FeatherSyntaxCache`, memoized `GptMarkdownThemeData` per `(Brightness, compact)`, O(1) `Set` language lookup, state-cached code block spans (zero re-lexing on Copy/scroll), and streaming plain-monospace deferral for large unclosed code fences.
- **Surgical Riverpod `.select(...)` Rebuild Isolation & Virtualized Lists** (`feather/lib/ui/chat/chat_page.dart`, `feather/lib/ui/chat/composer_bar.dart`, `feather/lib/ui/drawer/sessions_drawer.dart`, `feather/lib/theme/feather_theme.dart`, `feather/lib/app.dart`):
  - Decomposed `ChatPage` into scoped `.select(...)` subtrees (`_ChatAppBarTitle`, `_ChatAppBarMenu`, `_ChatErrorBanner`, `_ChatTasksSection`, `_ChatBodySection`, `_ChatPendingOverlays`) and isolated scroll-to-bottom via `ValueNotifier<bool>`, so streaming deltas never rebuild `AppBar`, `ComposerBar`, `SessionsDrawer`, or `Tasks`.
  - Edge-triggered `ComposerBar` draft state (typing 500 characters causes 1 rebuild instead of 500), coalesced post-frame `jumpTo` streaming auto-scroll (zero competing `animateTo` controllers), static cached `FeatherTheme.lightTheme`/`darkTheme`, and flattened `ListView.builder` in `SessionsDrawer`.
- **Zero-Work Collapsed Cards** (`feather/lib/ui/chat/tool_card.dart`, `feather/lib/ui/chat/thinking_block.dart`):
  - Replaced eager `AnimatedCrossFade` with `AnimatedSize` + conditional mounting across `ToolCard`, `ThinkingBlock`, `_TasksStrip`, and drawer host switcher; `ToolCard` caches argument previews and lazily pretty-prints JSON only when expanded or copied.
- **Worker-Isolate Decoding, End-to-End `TCP_NODELAY` & Zero-Copy Deltas** (`feather/lib/state/connection_state.dart`, `feather/lib/state/chat_state.dart`, `feather/lib/state/sessions_state.dart`, `feather/lib/state/ssh_tunnel.dart`, `packages/dartssh2/lib/src/socket/ssh_socket_io.dart`):
  - Enabled `dsh_client`'s background worker isolate (`backgroundSessionLists: true, backgroundLists: true`) to decode session lists, model catalogs, and provider settings off the UI thread.
  - Enabled `SocketOption.tcpNoDelay` on both outgoing `dartssh2` sockets and local loopback forwarding sockets to eliminate double Nagle / Delayed-ACK latency spikes over SSH.
  - Added zero-copy `deltaOnly` streaming flushes in `ChatController`, day-cached `SessionsState.filteredSessions`/`groupedSessions`, and O(N) descending insertion on live session activity.
- **Multi-Core Extraction, Node 24 Compile Cache & R8 Shrinking** (`feather/android/`):
  - Scaled `ParallelXZInputStream` adaptively up to 4 worker threads with pooled block buffers and skipped redundant pre-extraction block header probing once SHA-256 is verified.
  - Cached verified canonical parent directories in `TarExtractor` (strictly invalidated on symlink creation to preserve path-traversal security), added fresh-staging `lstat` skip, 256 KiB I/O buffers, and 8-byte unrolled sparse zero-page scans.
  - Enabled Node 24 native `NODE_COMPILE_CACHE` (`/root/.cache/node-compile-cache`, host-path translated in `direct` mode), unlocked full V8 TurboFan JIT + 4 libuv threads on `> 6 GiB` devices while keeping strict `256 / 384 / 512 MiB` heap caps, switched loopback ready polling to 15 ms exponential ramp + native `Process.waitFor(timeout)`, added ASCII fast-paths to `FeatherLogRedactor`, cached `FeatherManifest` in memory, and enabled R8 full optimization + resource shrinking (`isMinifyEnabled = true`, `isShrinkResources = true`).

### Added
- **Repository Tooling, CI & Tests** (`tooling/build-feather.sh`, `.github/workflows/feather-ci.yml`, `feather/README.md`, `feather/test/performance_optimization_test.dart`, `feather/android/app/src/test/.../ExtractionAndFastPathTest.kt`):
  - One-command local builder & verifier (`tooling/build-feather.sh`) with `--split-debug-info`, strict 6-permission `aapt2` gate, `apksigner` check, and APK breakdown table.
  - Dedicated cached GitHub Actions CI & SemVer `v2.*` release workflow for `feather/`.
  - Comprehensive Flutter and Kotlin unit/widget tests validating incremental Markdown splitting, LRU syntax caching, lazy collapsed cards, session memoization, 4-core XZ decompression, symlink-escape rejection after cache warmup, Node 24 compile cache, and log redactor fast paths.

## v2.1.0 — DSH Feather Daily-Driver Polish, Resumable Runtime & Diagnostics

### Added
- **One-Tap `DeepThink` Toggle Pill** (`feather/lib/ui/chat/composer_bar.dart`, `feather/lib/state/chat_state.dart`):
  - Added a reactive, zero-overflow `DeepThink` toggle pill beside the model selector whenever the active model supports reasoning efforts, with double-tap protection.
- **Daily-Driver Chat Polish** (`feather/lib/ui/chat/chat_page.dart`, `feather/lib/state/chat_state.dart`):
  - Live collapsible `Tasks · <done>/<total>` checklist strip driven by session `todos` (zero chrome when empty).
  - Floating scroll-to-bottom `↓` button when scrolled more than `220 px` above the latest message.
  - Compact top-bar overflow menu with `/compact` context compaction, **Copy chat as Markdown** (`formatTranscriptMarkdown`), last-turn token usage summary (`TokenUsage`), and quick Settings entry.
  - Long-press copy on user bubbles and one-tap **Retry** in the error banner for failed prompts (`lastFailedPrompt`).
- **Live Host Connection Tester** (`feather/lib/state/host_tester.dart`, `feather/lib/ui/settings/host_editor_dialog.dart`):
  - Added an inline **Test Connection** action beside **Save** in the host editor sheet to verify Direct HTTP/WS and SSH Tunnel reachability, latency, and token auth with inline green/red diagnostics before saving.
- **In-App Update Checker** (`feather/lib/state/update_checker.dart`, `feather/lib/ui/settings/settings_page.dart`):
  - Added **Check for Updates** in Settings → About querying GitHub Releases using SemVer 2.0.0 tags (`v2.x.x`, `v2.x.x-rc.N`), comparing against `kFeatherAppVersion` (`2.1.0`), and offering direct `dsh-feather-v<version>-android-arm64.apk` download links.
- **Resumable Runtime Downloads & Hardening** (`feather/android/`):
  - Added HTTP `Range` resumable download support for the on-demand `runtime-arm64-v8a-r15` rootfs archive with SHA-256 verification and safer error recovery.
- **Expanded Unit & Widget Tests** (`feather/test/v21_features_test.dart`, `feather/test/chat_and_ui_test.dart`):
  - Added tests for `compareSemver`, `parseLatestFeatherRelease`, `formatTranscriptMarkdown`, and `_EmptyChatCanvas` installed-error recovery (`Start Local Engine` + `View Logs`).

### Fixed
- **Installed-Error Recovery in Empty Chat Canvas** (`feather/lib/ui/chat/chat_page.dart`):
  - When local runtime files are already installed (`runtime.phase.isInstalled || runtime.runtimeVersion != null`) and startup fails with `RuntimePhase.error`, `_EmptyChatCanvas` now displays **Start Local Engine**, the error message, and **View Logs** instead of prompting to re-download the ~148 MB runtime.
- **Repository Documentation** (`README.md`, `README.en.md`, `CHANGELOG.fork.md`):
  - Updated Chinese and English READMEs to reflect DSH Feather v2 (`feather/`), its `14.33 MB` APK footprint, 6-permission audit, persistent release keystore, build instructions, and prominent AGPL-3.0 upstream attribution.

## v2.0.0 — DSH Feather Clean-Slate Rewrite (`feather/`)

### Added
- **Clean-Slate Lightweight Flutter App (`feather/`)**:
  - Rebuilt the mobile client from scratch around `packages/dsh_client` and `packages/dartssh2`, cutting the signed release APK from `222.71 MB` down to **`14.33 MB` (`-93.6%`)**.
  - **On-Demand Local Runtime**: Downloads the pinned `runtime-arm64-v8a-r15` (`Ubuntu 24.04` + `Node.js 24.22.1` + `DSH 0.2.2-rc.1`) archive on demand with SHA-256 manifest and rootfs verification, bundling only 5 tiny native helper binaries (`~0.25 MB` total).
  - **Play-Protect-Clean 6-Permission Audit**: Stripped accessibility, overlay, phone-control, speech/ONNX, ML Kit OCR, WebRTC, and media/storage permissions via explicit manifest `tools:node="remove"` guards, keeping strictly 6 permissions (`INTERNET`, `ACCESS_NETWORK_STATE`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE`, `POST_NOTIFICATIONS`, `WAKE_LOCK`).
  - **Persistent Release Keystore**: Signed release builds with a persistent keystore (`io.github.mjyoke1111.dsh_feather`) for seamless in-place upgrades and clean coexistence alongside upstream DSH Go.
  - **Official DeepSeek / DSH Desktop UI**: Calm matte paper light and charcoal dark themes (`FeatherTheme`), 1px hairlines, instant launch into `ChatPage`, collapsible `ThinkingBlock`, monospace `ToolCard`, approval & question banners, `SessionsDrawer`, Direct HTTP & SSH Tunnel host management, and unified `SettingsPage`.
  - **Efficiency Core**: Auto-hibernation after 3 min background / 15 s remote switch, turn-scoped `PARTIAL_WAKE_LOCK`, adaptive V8 heap caps (`256 / 384 / 512 MiB`), and streaming burst coalescing.

## Unreleased — DSH Feather Milestones 2 & 3: Desktop-Style Minimal UI, Native Shrink & Rebrand

### Added
- **DSH Desktop-Inspired `ThemePack.featherDesktop`** (`app/lib/themes/theme_pack.dart`, `app/lib/ui/theme/theme_style.dart`, `app/lib/state/appearance_state.dart`):
  - Pure flat neutral light (`#FFFFFF` / `#F8FAFC`) and deep charcoal dark (`#111317` / `#16191F`) surfaces, crisp 1px hairlines (`#E2E8F0` / `#262B34`), WCAG AA verified DeepSeek blue accents (`#415FF2` light / `#6B85FF` dark), zero glow/blur/shadow, and expanded `applyThemePackScheme` flat `surfaceContainer*` derivation.
  - Enabled as default at runtime in `app/lib/main.dart` (`AppearanceSettings.featherDesktopDefault = true`) while respecting explicit user choices and keeping headless test defaults untouched.
- **Hibernated Local Engine UI Status Pill** (`app/lib/runtime/engine_hibernate.dart`, `app/lib/ui/engine/engine_status.dart`, `app/lib/ui/chat/chat_screen.dart`, `app/lib/ui/remote/host_status.dart`, `app/lib/ui/engine/engine_screen.dart`, `app/lib/ui/settings/settings_screen.dart`):
  - Exposed `localEngineHibernatedProvider` and surfaced `"Hibernated"` / `"休眠中"` in `ChatHeader`, `IdentityBar`, `EngineScreen`, and `SettingsScreen`, with tap-to-wake in `ChatHeader`.
- **Clean Minimal Mobile Shell & Fast Launch** (`app/lib/state/feather_ui_flags.dart`, `app/lib/app.dart`, `app/lib/ui/shell/{sessions_drawer,home_shell}.dart`, `app/lib/ui/settings/settings_screen.dart`, `app/lib/ui/features/feature_catalog.dart`, `app/lib/ui/launch/launch_overlay.dart`):
  - Under `FeatherUiFlags.minimalShell = true` (set in `main.dart`), hides `CompanionDrawerRow`, `ModeKey`, `PetEntryTile`, forum entry, and skips mounting companion always-on/phone-session bridges, `TavernIntakeHost`, `ForumLinkHost`, `petOverlayBridgeProvider`, and the 4.3s whale leap splash delay.
- **100% Original AGPL-3.0 DSH Feather Artwork & Icons** (`app/assets/brand/dsh_feather.svg`, `app/lib/ui/shell/brand_glyph.g.dart`, `app/lib/ui/chat/widgets/whale_tail.dart`, `app/android/app/src/main/res/{drawable,mipmap-*}/`, iOS/OHOS/site icons):
  - Replaced all non-AGPL fish-tail/whale/star/pet artwork with original geometric DSH Feather vector curves and adaptive icons across all densities.

### Changed / Removed
- **Native APK Bloat Strip (~23–25 MB APK shrink)**:
  - Deleted `app/android/app/src/main/assets/speech/` (`silero_vad.onnx`, `smart-turn-v3.2-cpu.onnx`, `-11.0 MB` raw).
  - Removed `onnxruntime-android` and `com.google.mlkit:text-recognition-chinese` from `app/android/app/build.gradle.kts`, excluded `**/libonnxruntime.so` and `**/libsherpa-onnx-*.so` via `packaging.jniLibs.excludes`, and added clean fallback stubs in `OrtSpeechModels.kt`, `SpeechGates.kt`, `CompanionEmbeddingPlugin.kt`, `MlKitRuntime.kt`, `MlKitSession.kt`, `MlKitLocalOcr.kt`, and `app/lib/voice/streaming_asr.dart` (preserving WebRTC P2P, QR pairing via `mobile_scanner`, accessibility phone control, and Android OS `SpeechRecognizer`).
  - Updated `third_party_licenses.dart`, `THIRD_PARTY_NOTICES.md`, `third_party_licenses_test.dart`, and `tooling/check_apk_jni.py` in lockstep.
- **Non-AGPL Asset Purge & Sound Trim (~26.3 MiB repo / ~4.8 MiB APK asset savings)**:
  - Removed `app/assets/pets/`, `app/assets/star/`, `app/assets/whale/`, `app/tool/{pet_src,whale_src}/`, `docs/assets/`, and 4 heavy WAVs (`launch.wav`, `mode_*.wav`, `-1.56 MB`), keeping 13 compact UI cues with missing-cue resilience in `Feel`.
- **DSH Feather Rebrand (`io.github.mjyoke1111.dsh_feather`)**:
  - Updated Android `applicationId` to `io.github.mjyoke1111.dsh_feather` (`.dev` -> `io.github.mjyoke1111.dsh_feather.dev`, label `DSH Feather` / `DSH Feather Dev`), `shortcuts.xml`, `AppStrings.kt`, `AppInfo`, `AboutPage` (*"Inspired by DeepSeek Harness"* + prominent AGPL-3.0 upstream attribution), `UpdateConfig` (`mjyoke1111/dsh-Go`), `README*.md`, `CREDITS.md`, `ASSETS.md`, `tooling/build-apk.sh`, and `.github/workflows/fork-android-apk.yml`.

## DSH Feather Milestone 1: Efficiency & Low-RAM Core (`de1d9fe`)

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
  - Added `PerformanceDefaults.featherDefaults` (enabled at app startup in `app/lib/main.dart` so upstream tests and replay fixtures remain untouched): defaults `blur: false`, `fluidMotion: false`, and `petEnabled: false` in `PerformanceMode.auto`, and skips `_GlassShadowPainter` even-odd path clipping when blur is off while keeping crisp `_GlassEdgePainter` hairlines.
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
