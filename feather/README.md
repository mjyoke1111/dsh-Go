# DSH Feather (`feather/`)

Clean-slate, high-speed Android mobile client for [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness), built on `packages/dsh_client` and `packages/dartssh2`.

## Architecture & Performance Engineering

DSH Feather (`v2.5.0`) is engineered from the ground up to stay **ultra-lightweight (`12.49 MB`, `-94.4%` vs upstream `222.71 MB`, strict CI budget `<= 13.0 MB`)**, maintain **smooth 60–120 FPS** during fast token streaming, unpack the on-demand `r16` Zstandard runtime at **native C speed (`2.82s` / `272.6 MiB/s` for all 31,602 entries)**, pass **1,300 real-boundary automated tests** (including live loopback HTTP/WS E2E, real host-Linux JNI `.so` integration, real `/bin/sh` child-process supervision, and `320×568` + soft-keyboard + WCAG AA audits), and avoid Play Protect heuristics with **6 minimal Android permissions**.

### 1. Flutter Rendering, 120Hz Cadence & Desktop-Class Power UX
- **Incremental Streaming Markdown Splitter & Fullscreen Zoomable Code Viewer** (`lib/ui/chat/markdown_splitter.dart`, `lib/ui/chat/markdown_view.dart`, `lib/ui/chat/code_fullscreen_sheet.dart`): Long replies (`>= 1,600` chars) split into immutable `RepaintBoundary`-isolated settled blocks so only the live tail re-parses. Code blocks include an **Expand** button opening a full-height zoomable viewer (`9–23px` `A-`/`A+`, pinned line-number gutter, bidirectional scroll, 1-tap copy).
- **Bounded LRU Syntax Cache with O(1) Zoom Reuse & Telemetry** (`lib/ui/chat/markdown_view.dart`): 21 lazy-loaded languages, 96-entry record-keyed LRU cache with `hits`/`misses`/`length` telemetry, `highlightWithStyle` O(1) token reuse across zoom levels, and post-first-frame `JetBrainsMono` pre-warming (`lib/main.dart`, deduplicated against `gpt_markdown`).
- **120Hz Streaming Coalescing & Surgical `.select(...)` Isolation** (`lib/state/chat_state.dart`, `lib/ui/chat/chat_page.dart`, `lib/ui/chat/composer_bar.dart`): Dual-sliver isolation enables `16 ms / 32 ms / 120 ms` adaptive coalescing while streaming deltas rebuild ONLY the live tail—never the `AppBar` (which shows compact token telemetry), `ComposerBar`, `SessionsDrawer`, or `Tasks` strip. Image attachments use `file_picker` (`FileType.image`) directly with zero `image_picker` dependency.
- **Global Cached Session Search, Prompt Templates & Live Diagnostics** (`lib/state/sessions_state.dart`, `lib/state/templates_state.dart`, `lib/state/diagnostics_state.dart`, `lib/ui/settings/diagnostics_page.dart`): Searches cached session preview snippets in O(N) with match-centered excerpts in `SessionsDrawer`; ships 5 built-in + persisted custom prompt templates on `EmptyChatCanvas` & `/templates`; exposes `/perf` (`DiagnosticsPage`) with native extractor status, cache hit rate, compile-cache purge, and SSH TOFU known-hosts management.
- **Zero-Work Collapsed Cards** (`lib/ui/chat/tool_card.dart`, `lib/ui/chat/thinking_block.dart`): Collapsed tool calls never run `JsonEncoder.withIndent` and collapsed thinking/tool/task panels unmount heavy `SelectableText` subtrees via `AnimatedSize`.

### 2. Networking & Dart Isolates
- **Background Isolate Session List Decoding & Parallel Connect Hydration** (`lib/state/connection_state.dart`): Keeps `dsh_client`'s worker isolate enabled for heavy `session/list` (`backgroundSessionLists: true, backgroundLists: false`) while keeping tiny metadata RPCs on the pooled keep-alive connection (`idleTimeout: 60s`), avoiding 4-isolate cold-connect thrashing; lowers `carrier.dart` JSON isolate offload threshold to `96 KiB` with fused UTF-8+JSON decoding.
- **End-to-End `TCP_NODELAY`** (`lib/state/ssh_tunnel.dart`, `packages/dartssh2/lib/src/socket/ssh_socket_io.dart`): Disables Nagle's algorithm on both the SSH transport socket and local loopback forwarding sockets, eliminating 40–200 ms delayed-ACK jitter on interactive RPCs and streaming tokens.
- **Zero-Copy Streaming Deltas** (`lib/state/chat_state.dart`): Coalesced chunk flushes preserve identical references for unchanged secondary slices (`todos`, `pendingApprovals`, `pendingQuestions`, `lastUsage`), avoiding per-tick allocations and downstream notifications.

### 3. Android Local Runtime Speed (`r16` Zstandard + Native NDK)
- **Native C/JNI Streaming Zstandard + 6-Thread POSIX Tar Extractor** (`android/app/src/main/cpp/`, `NativeExtractor.kt`): `libfeather_extract.so` (**`55.2 KB` compressed**, raw `97.4 KB`, 16 KB Android 15+ ELF aligned, links only `libc.so`, Meta Zstd v1.5.7 BSD-3-Clause decoder-only `zstddeclib.c`) streams `r16` `.tar.zst` (8 MiB window, `< 16 MiB` RSS) straight into a 6-thread bounded POSIX `O_NOFOLLOW` writer pool + 4 KiB sparse hole skipping — unpacking the entire real `805.9 MB / 31,602`-entry `r16` rootfs in **`2.82s` (`272.6 MiB/s`)** (`209.3 MiB/s` / `44,745 files/s` on `aarch64` 5k-file benchmark) while maintaining full Tar-Slip/symlink/hardlink/0555/SUID security parity and verified across the real JNI boundary in CI (`-Dfeather.requireHostJni=true`). Backwards-compatible `.tar.xz` (`ParallelXZInputStream` + `TarExtractor`) and `.tar.gz` paths stay intact.
- **ART Baseline Profile & Node 24 Bytecode Compile Cache** (`android/app/src/main/baseline-prof.txt`, `PerformanceRules.kt`, `FeatherLaunch.kt`, `FeatherRuntimeController.kt`): Ships an ART Baseline Profile via `androidx.profileinstaller` for faster Android cold starts, keeps Node 24 `NODE_COMPILE_CACHE` with off-UI-thread `diagnostics` & symlink-safe `clearCompileCache` maintenance, and boots `r16` with updated `boot-cache.mjs`, `direct/modules.mjs`, `direct/dns.mjs`, and 3 upstream LLM SSE patches.
- **Instant Ready Detection & Fast-Path Log Redaction** (`FeatherDshProcess.kt`, `FeatherRuntimeController.kt`): Exponential `15 ms` loopback ready polling, native `Process.waitFor(timeout)` exit waits, ASCII-guarded zero-allocation log redaction, and in-memory manifest caching.
- **R8 Full Optimization + Resource Shrinking + Dart Obfuscation & Split Debug Symbols** (`android/app/build.gradle.kts`, `tooling/build-feather.sh`): Strictly audits `uses-permission:` and `uses-permission-sdk-23:` against the 6 minimal permissions, verifies all 6 arm64 app `.so` helpers (`libfeather_extract.so <= 150 KB` compressed), `libsqlite3.so` & `assets/runtime/` absence, and Dart/Kotlin version & `r16` runtime contract sync.

## Quick Commands

```bash
# Build the 5 tiny arm64 native helpers (~0.25 MB compressed)
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# Contract check + parallel Flutter & Kotlin tests + obfuscated arm64 APK + strict audit
bash tooling/build-feather.sh --strict --out dist/

# Fast local rebuild (skip pub get & tests, enforce custom size cap)
bash tooling/build-feather.sh --skip-pub-get --skip-tests --max-apk-mb 13.0

# Fast Dart analysis & unit/widget/benchmark tests
cd feather
flutter pub get
flutter analyze
flutter test

# Kotlin Android runtime unit tests (skipping Dart compile for 45–60s speedup)
cd feather/android
./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug --no-daemon
```
