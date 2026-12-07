# DSH Feather (`feather/`)

Clean-slate, high-speed Android mobile client for [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness), built on `packages/dsh_client` and `packages/dartssh2`.

## Architecture & Performance Engineering

DSH Feather (`v2.6.0`) is engineered from the ground up to stay **ultra-lightweight (`12.54 MB` / `13,153,581 B`, `-94.4%` vs upstream `222.71 MB`)**, maintain **smooth 60–120 FPS** during fast token streaming, unpack the on-demand **Schema-2 layered `r17` Zstandard runtime** (`162.89 MiB` fresh install; **`73.26 MiB` / `-55.5%` future engine-only delta upgrades**) via a **fused single-pass FIPS 180-4 SHA-256 native C/JNI extractor (`57.8 KB` compressed, 19/19 ASan+UBSan+LSan PASS)**, pass **1,328 real-boundary automated tests (`0` failures, `0` analyzer issues)** (including live loopback **SSH-2.0 + `direct-tcpip` → `MockDshServer` E2E**, real host-Linux JNI `.so` integration, real `/bin/sh` child-process supervision, pure-JVM runtime controller fallback/race tests, and `320×568` + `1.3×` + soft-keyboard + WCAG AA audits), and avoid Play Protect heuristics with **6 minimal Android permissions**.

### 1. Flutter Rendering, 120Hz Cadence & Desktop-Class Power UX (`v2.6.0`)
- **Unified Diff Renderer, Conversation Outline & Real File Export** (`lib/ui/chat/tool_card.dart`, `lib/ui/chat/conversation_outline_sheet.dart`, `lib/ui/chat/session_export_sheet.dart`, `lib/state/transcript_export.dart`): `ToolCard` auto-detects unified diffs in tool outputs and patch arguments (green `+` / red `-` tinting, `@@` hunk headers, `+N / -M` badge pill, `Raw`/`Diff` toggle); `/outline` (`ConversationOutlineSheet`) lists every User turn with tool/reasoning/error badges and bounded jump-to-turn scroll; `/export` (`SessionExportSheet`) displays live `SessionTranscriptStats`, saves real `.md`/`.json` files via `FilePicker.saveFile` (with clipboard fallback), and provides 1-tap `Copy Markdown` / `Copy Code Blocks` / `Copy JSON`.
- **Session Pinning, Recent Models LRU & Live Telemetry** (`lib/state/sessions_state.dart`, `lib/state/recent_models_state.dart`, `lib/state/connection_state.dart`, `lib/state/diagnostics_state.dart`, `lib/ui/drawer/sessions_drawer.dart`, `lib/ui/chat/model_picker_sheet.dart`, `lib/ui/chat/engine_host_sheet.dart`, `lib/ui/settings/diagnostics_page.dart`): Per-host persisted session pinning + `All`/`Pinned`/`Running` filter chips; per-host LRU `Recent` model chips in `ModelPickerSheet`; connect handshake & on-demand `Ping` RTT (`lastLatencyMs`) in `EngineHostControlSheet`; Schema-2 layered status, base-layer cache indicator, `MiB/s` extraction throughput, `Connection RTT`, and `nativeLoadError` warning in `/perf` (`DiagnosticsPage`).
- **Incremental Streaming Markdown Splitter & Fullscreen Zoomable Code Viewer** (`lib/ui/chat/markdown_splitter.dart`, `lib/ui/chat/markdown_view.dart`, `lib/ui/chat/code_fullscreen_sheet.dart`): Long replies (`>= 1,600` chars) split into immutable `RepaintBoundary`-isolated settled blocks so only the live tail re-parses. Code blocks include an **Expand** button opening a full-height zoomable viewer (`9–23px` `A-`/`A+`, `Wrap`, pinned line-number gutter, bidirectional scroll, 1-tap copy).
- **Bounded LRU Syntax Cache with O(1) Zoom Reuse & Telemetry** (`lib/ui/chat/markdown_view.dart`): 21 lazy-loaded languages, 96-entry record-keyed LRU cache with `hits`/`misses`/`length` telemetry, `highlightWithStyle` O(1) token reuse across zoom levels, and post-first-frame `JetBrainsMono` pre-warming (`lib/main.dart`, deduplicated against `gpt_markdown`).
- **120Hz Streaming Coalescing & Surgical `.select(...)` Isolation** (`lib/state/chat_state.dart`, `lib/ui/chat/chat_page.dart`, `lib/ui/chat/composer_bar.dart`): Dual-sliver isolation enables `16 ms / 32 ms / 120 ms` adaptive coalescing while streaming deltas rebuild ONLY the live tail—never the `AppBar` (which shows compact token telemetry), `ComposerBar`, `SessionsDrawer`, or `Tasks` strip. Image attachments use `file_picker` (`FileType.image`) directly with zero `image_picker` dependency.
- **Global Cached Session Search, Prompt Templates & Zero-Work Collapsed Cards** (`lib/state/sessions_state.dart`, `lib/state/templates_state.dart`, `lib/ui/chat/thinking_block.dart`): Searches cached session preview snippets in O(N) with match-centered excerpts; ships 5 built-in + persisted custom prompt templates on `EmptyChatCanvas` & `/templates`; collapsed tool/thinking/task panels skip JSON pretty-printing and unmount heavy `SelectableText` subtrees via `AnimatedSize`.

### 2. Networking & Dart Isolates
- **Background Isolate Session List Decoding & Parallel Connect Hydration** (`lib/state/connection_state.dart`): Keeps `dsh_client`'s worker isolate enabled for heavy `session/list` (`backgroundSessionLists: true, backgroundLists: false`) while keeping tiny metadata RPCs on the pooled keep-alive connection (`idleTimeout: 60s`), avoiding 4-isolate cold-connect thrashing; lowers `carrier.dart` JSON isolate offload threshold to `96 KiB` with fused UTF-8+JSON decoding; exposes coalesced 3s `measureLatency()` RTT probes.
- **End-to-End `TCP_NODELAY` & Verified Loopback SSH E2E** (`lib/state/ssh_tunnel.dart`, `packages/dartssh2/lib/src/socket/ssh_socket_io.dart`, `test/e2e_ssh_and_multi_session_test.dart`): Disables Nagle's algorithm on both the SSH transport socket and local loopback forwarding sockets, eliminating 40–200 ms delayed-ACK jitter on interactive RPCs and streaming tokens; verified end-to-end against an in-process pure-Dart SSH-2.0 server (`direct-tcpip`, TOFU MITM rejection, encrypted PEM passphrase wire isolation, 0 leaked sockets).
- **Zero-Copy Streaming Deltas** (`lib/state/chat_state.dart`): Coalesced chunk flushes preserve identical references for unchanged secondary slices (`todos`, `pendingApprovals`, `pendingQuestions`, `lastUsage`), avoiding per-tick allocations and downstream notifications.

### 3. Android Local Runtime Speed (Schema-2 `r17` Zstandard + Fused SHA-256 Native NDK)
- **Fused SHA-256 Native C/JNI Streaming Zstandard + 6-Thread POSIX Tar Extractor** (`android/app/src/main/cpp/`, `NativeExtractor.kt`): `libfeather_extract.so` (**`57.8 KB` APK-compressed**, raw `101.8 KB`, 16 KB Android 15+ ELF aligned, links only `libc.so`, Meta Zstd v1.5.7 BSD-3-Clause decoder-only `zstddeclib.c`) streams `r17` `.tar.zst` (8 MiB window, `< 16 MiB` RSS) straight into a 6-thread bounded POSIX `O_NOFOLLOW` writer pool + 4 KiB sparse hole skipping while computing a **single-pass FIPS 180-4 SHA-256 digest** and `CLOCK_MONOTONIC` wall-time telemetry (`NativeExtractStats`, `extractZstdTarVerified`) with zero extra flash I/O — verified by **19/19 ASan+UBSan+LSan C tests** and real host-Linux JNI integration tests (`-Dfeather.requireHostJni=true`). Backwards-compatible `.tar.xz` (`ParallelXZInputStream` + `TarExtractor`) and `.tar.gz` paths stay intact.
- **Schema-2 Layered `r17` Runtime & Zero-Flash Delta Engine Upgrades** (`FeatherManifest.kt`, `FeatherRuntimeDownloader.kt`, `FeatherRuntimeController.kt`): Splits `r17` into `base-arm64-v8a.tar.zst` (`89.63 MiB`) and `engine-arm64-v8a.tar.zst` (`73.26 MiB`, `162.89 MiB` fresh install). When the installed base layer SHA-256 matches, future engine upgrades skip downloading the base layer completely (**`-55.5%` download, `2.14×` faster extraction, zero retained archive waste on flash**) via atomic `applyEngineSwap` with `.old` backup rollback + full-install fallback, persisting extraction telemetry to `<runtimeDir>/extract-stats.json`.
- **ART Baseline Profile & Node 24 Bytecode Compile Cache** (`android/app/src/main/baseline-prof.txt`, `PerformanceRules.kt`, `FeatherLaunch.kt`, `FeatherRuntimeController.kt`): Ships an ART Baseline Profile via `androidx.profileinstaller` for faster Android cold starts, keeps Node 24 `NODE_COMPILE_CACHE` with off-UI-thread `diagnostics` & symlink-safe `clearCompileCache` maintenance, and boots `r17` with updated `boot-cache.mjs`, `direct/modules.mjs`, `direct/dns.mjs`, and 3 upstream LLM SSE patches.
- **Instant Ready Detection & Fast-Path Log Redaction** (`FeatherDshProcess.kt`, `FeatherRuntimeController.kt`): Exponential `15 ms` loopback ready polling, native `Process.waitFor(timeout)` exit waits, ASCII-guarded zero-allocation log redaction, and in-memory manifest caching.
- **R8 Full Optimization + Resource Shrinking + Dart Obfuscation & Split Debug Symbols** (`android/app/build.gradle.kts`, `tooling/build-feather.sh`): Strictly audits `uses-permission:` and `uses-permission-sdk-23:` against the 6 minimal permissions, verifies all 6 arm64 app `.so` helpers (`libfeather_extract.so <= 150 KB` compressed), `libsqlite3.so` & `assets/runtime/` absence, and Dart/Kotlin `v2.6.0` + 13-constant Schema-2 `r17` runtime contract sync.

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
