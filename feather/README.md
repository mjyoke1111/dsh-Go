# DSH Feather (`feather/`)

Clean-slate, high-speed Android mobile client for [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness), built on `packages/dsh_client` and `packages/dartssh2`.

## Architecture & Performance Engineering

DSH Feather (`v2.3.0`) is engineered from the ground up to stay **ultra-lightweight (`12.49 MB`, `-94.4%` vs upstream `222.71 MB`, `-1.12 MB` vs `v2.2.0`)**, maintain **smooth 60–120 FPS** during fast token streaming, and avoid Play Protect heuristics with **6 minimal Android permissions**.

### 1. Flutter Rendering & Zero-Wasted-Work UI
- **Incremental Streaming Markdown Splitter** (`lib/ui/chat/markdown_splitter.dart`, `lib/ui/chat/markdown_view.dart`): Long replies (`>= 1,600` chars) are cut at safe `gpt_markdown` segment boundaries into immutable settled blocks wrapped in `RepaintBoundary` + cached widget instances. While streaming a 15,000-character reply, only the final tail block re-parses and repaints.
- **Bounded LRU Syntax Highlight Cache & Streaming Fence Fast-Path** (`lib/ui/chat/markdown_view.dart`): 21 focused languages with O(1) `Set` lookup, 96-entry LRU cache of highlighted `TextSpan`s, state-cached spans (zero re-lexing on Copy/scroll), and deferred lexing for still-streaming unclosed fences (`> 200` chars).
- **Zero-Work Collapsed Cards** (`lib/ui/chat/tool_card.dart`, `lib/ui/chat/thinking_block.dart`): Collapsed tool calls never run `JsonEncoder.withIndent` and collapsed thinking/tool/task panels unmount heavy `SelectableText` subtrees via `AnimatedSize`.
- **Surgical Riverpod `.select(...)` Isolation** (`lib/ui/chat/chat_page.dart`, `lib/ui/chat/composer_bar.dart`): Streaming text deltas rebuild ONLY the message list—never the `AppBar`, `ComposerBar`, `SessionsDrawer`, or `Tasks` strip. Keystrokes in `ComposerBar` rebuild ONLY on empty↔non-empty transitions.
- **Virtualized Sessions Drawer & Memoized Grouping** (`lib/ui/drawer/sessions_drawer.dart`, `lib/state/sessions_state.dart`): Flattened `ListView.builder` over day-cached grouped sessions with O(N) descending insertion on live activity.

### 2. Networking & Dart Isolates
- **Background Isolate Session List Decoding & Parallel Connect Hydration** (`lib/state/connection_state.dart`): Keeps `dsh_client`'s worker isolate enabled for heavy `session/list` (`backgroundSessionLists: true, backgroundLists: false`) while keeping tiny metadata RPCs on the pooled keep-alive connection (`idleTimeout: 60s`), avoiding 4-isolate cold-connect thrashing; lowers `carrier.dart` JSON isolate offload threshold to `96 KiB` with fused UTF-8+JSON decoding.
- **End-to-End `TCP_NODELAY`** (`lib/state/ssh_tunnel.dart`, `packages/dartssh2/lib/src/socket/ssh_socket_io.dart`): Disables Nagle's algorithm on both the SSH transport socket and local loopback forwarding sockets, eliminating 40–200 ms delayed-ACK jitter on interactive RPCs and streaming tokens.
- **Zero-Copy Streaming Deltas** (`lib/state/chat_state.dart`): Coalesced chunk flushes preserve identical references for unchanged secondary slices (`todos`, `pendingApprovals`, `pendingQuestions`, `lastUsage`), avoiding per-tick allocations and downstream notifications.

### 3. Android Local Runtime Speed
- **Multi-Core Adaptive XZ Extraction** (`ParallelXZInputStream.kt`): Scales up to 4 concurrent LZMA2 block-decoder threads with buffer pooling, skipping redundant header probing after SHA-256 verification.
- **Syscall-Minimized Tar Unpacking** (`TarExtractor.kt`): Caches verified canonical parent directories (strictly invalidated on symlink creation to preserve full path-traversal security), tracks fresh staging paths to skip redundant `lstat` calls, uses 256 KiB I/O buffers, and 8-byte unrolled sparse zero-page detection.
- **Node 24 Bytecode Compile Cache & Smart V8 JIT** (`PerformanceRules.kt`, `FeatherLaunch.kt`): Enables Node.js 24's native `NODE_COMPILE_CACHE` for 2–4× faster warm starts & wake-from-hibernate, unlocks full V8 TurboFan JIT + 4 libuv threads on `> 6 GiB` phones while preserving strict `256 / 384 / 512 MiB` heap caps, and skips redundant launcher-script writes when unchanged.
- **Instant Ready Detection & Fast-Path Log Redaction** (`FeatherDshProcess.kt`, `FeatherRuntimeController.kt`): Exponential `15 ms` loopback ready polling, native `Process.waitFor(timeout)` exit waits, ASCII-guarded zero-allocation log redaction, and in-memory manifest caching.
- **R8 Full Optimization + Resource Shrinking + Dart Obfuscation & Split Debug Symbols** (`android/app/build.gradle.kts`, `tooling/build-feather.sh`): Strictly audits `uses-permission:` and `uses-permission-sdk-23:` against the 6 minimal permissions, verifies `libsqlite3.so` and `assets/runtime/` are absent, and enforces Dart/Kotlin version & runtime contract sync.

## Quick Commands

```bash
# Build the 5 tiny arm64 native helpers (~0.25 MB compressed)
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# Contract check + parallel Flutter & Kotlin tests + obfuscated arm64 APK + strict audit
bash tooling/build-feather.sh --strict --out dist/

# Fast local rebuild (skip pub get & tests, enforce custom size cap)
bash tooling/build-feather.sh --skip-pub-get --skip-tests --max-apk-mb 14.0

# Fast Dart analysis & unit/widget/benchmark tests
cd feather
flutter pub get
flutter analyze
flutter test

# Kotlin Android runtime unit tests (skipping Dart compile for 45–60s speedup)
cd feather/android
./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug --no-daemon
```
