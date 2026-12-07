# DSH Feather (`feather/`)

Clean-slate, high-speed Android mobile client for [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness), built on `packages/dsh_client` and `packages/dartssh2`.

## Architecture & Performance Engineering

DSH Feather (`v2.7.0`) is engineered from the ground up to stay **ultra-lightweight (`12.60 MB` / `13,215,319 B`, `-94.3%` vs upstream `222.71 MB`)**, accelerate SSH AES-GCM by **`50.2×–54.3×`** (`FastAesGcmCipher`), maintain **smooth 60–120 FPS** during fast token streaming with O(Δ) Markdown & virtualized diffs/sheets, unpack the on-demand **Schema-2 layered `r17` Zstandard runtime** (`162.89 MiB` fresh install; **`73.26 MiB` / `-55.5%` future engine-only delta upgrades**) via an **ARMv8 HW SHA-256 + DirFD native C/JNI extractor (`63.7 KB` compressed, 21/21 ASan+UBSan+LSan PASS, `3.15×` faster 5k-file benchmark)**, pass **1,379 real-boundary automated tests (`0` failures, `0` analyzer issues)** (including live loopback **SSH-2.0 + `direct-tcpip` → `MockDshServer` E2E**, real host-Linux JNI `.so` integration, real `/bin/sh` child-process supervision, pure-JVM runtime controller fallback/race tests, and `320×568` + `1.3×` + soft-keyboard + WCAG AA audits), and avoid Play Protect heuristics with **6 minimal Android permissions**.

### 1. Flutter Rendering, 120Hz Warp Engine & Crash Boundaries (`v2.7.0`)
- **Global Error Boundaries, Frame Telemetry & Redacted Reports** (`lib/state/crash_log.dart`, `lib/main.dart`, `lib/app.dart`, `lib/state/diagnostics_state.dart`, `lib/ui/settings/diagnostics_page.dart`): Installs global `FlutterError.onError`, `PlatformDispatcher.instance.onError`, `FeatherErrorCard` (`ErrorWidget.builder`), a 20-entry newest-first redacted `FeatherCrashLog` ring buffer, 120-frame rolling `FeatherFrameMetrics` (`p95FrameMs` & `jankFrameCount`), and 1-tap `Copy Redacted Report` in `/perf`; removes pre-`runApp()` 2s `getStatus()` cold-start blocking and defers startup Settings RPCs.
- **Virtualized Diffs, Sheets & Zero-Ticker Settled Cards** (`lib/ui/chat/tool_card.dart`, `lib/ui/chat/thinking_block.dart`, `lib/ui/chat/code_fullscreen_sheet.dart`, `lib/ui/widgets/engine_logs_sheet.dart`, `lib/ui/chat/model_picker_sheet.dart`, `lib/ui/chat/conversation_outline_sheet.dart`, `lib/ui/settings/custom_provider_sheet.dart`): `ToolCard` uses single-pass early-exit `ParsedUnifiedDiff.tryParse` + virtualized `ListView.builder` `_UnifiedDiffView` (zero 250-line truncation, single-line horizontal-scroll rows), O(1) 256-char streaming argument previews, and virtualized `_LargePlainTextView` for `> 32 KB` outputs; settled `ThinkingBlock` cards mount zero tickers (`_ActivePulseDot` active-only); `CodeFullscreenSheet` virtualizes 40-line chunks; all modal sheets virtualize long lists.
- **O(Δ) Streaming Markdown Splitter & Inline Code Folding** (`lib/ui/chat/markdown_splitter.dart`, `lib/ui/chat/markdown_view.dart`): Long replies (`>= 1,600` chars) split incrementally in O(Δ) with CRLF support, post-stream link-definition verification (`exactPrefixVerify: !widget.streaming`), uncached streaming code fences (zero LRU thrash), and inline `> 80`-line code folding. Code blocks include an **Expand** button opening a chunk-virtualized zoomable viewer (`9–23px` `A-`/`A+`, `Wrap`, pinned line-number gutter, 1-tap copy).
- **Bounded LRU Syntax Cache with O(1) Zoom Reuse & Telemetry** (`lib/ui/chat/markdown_view.dart`): 21 lazy-loaded languages, 96-entry record-keyed LRU cache with `hits`/`misses`/`length` telemetry, `highlightWithStyle` O(1) token reuse across zoom levels, background-pause cache trim, and post-first-frame `JetBrainsMono` pre-warming (`lib/main.dart`, deduplicated against `gpt_markdown`).
- **120Hz Streaming Coalescing, O(1) Drafts/Search & Byte-Bounded Caches** (`lib/state/chat_state.dart`, `lib/state/drafts_state.dart`, `lib/ui/chat/chat_page.dart`, `lib/ui/chat/composer_bar.dart`): Consumes `ChatTranscript.durableItems` & `liveDraftItems` for O(1) dual-sliver isolation (including live `ToolChatItem` tail), enforces 24 MiB transcript & 16 MiB attachment byte-bounded LRU caches, uses O(1) incremental UTF-8 JSON draft byte accounting, memoized O(1) in-chat search with max 2 `GlobalKey`s, and bounds `ComposerBar` image isolate encoding concurrency to 2.

### 2. 50× SSH Crypto, Networking & Dart Isolates
- **50× Pure-Dart NIST AES-GCM & Bounded Wire Buffers** (`packages/dartssh2/lib/src/utils/fast_aes_gcm.dart`, `chunk_buffer.dart`, `openssh_chacha20_poly1305.dart`, `ssh_channel.dart`, `ssh_transport.dart`, `packages/dsh_client/lib/src/mux.dart`): Pre-keyed `AESEngine` + 4 KiB 8-bit Shoup GHASH table achieves **`50.2×–54.3×` speedup** (`35.2–39.2 MB/s` vs `0.6–0.8 MB/s` PointyCastle); `ChunkBuffer` stays bounded `<= 128 KiB` on multi-megabyte streams; eliminates 32× `WINDOW_ADJUST` amplification; replaces `MuxStream._uplink.removeAt(0)` with O(1) `Queue.removeFirst()`.
- **Background Isolate Session List Decoding & Parallel Hydration** (`lib/state/connection_state.dart`, `lib/state/hosts_state.dart`, `lib/state/chat_state.dart`): Keeps `dsh_client`'s worker isolate enabled for heavy `session/list` (`backgroundSessionLists: true, backgroundLists: false`) while keeping tiny metadata RPCs on pooled keep-alive sockets; parallelizes Keystore hydration (`activeHostId` first) with sibling ciphertext reuse and parallel `regenerateLastTurn()` attachment downloads.
- **End-to-End `TCP_NODELAY`, Hardened Tunnel & Verified Loopback SSH E2E** (`lib/state/ssh_tunnel.dart`, `packages/dartssh2/lib/src/socket/ssh_socket_io.dart`, `test/e2e_ssh_and_multi_session_test.dart`): Disables Nagle's algorithm on transport + loopback forwarding sockets, enforces 512 KiB tunnel high-water mark + 5s post-remote-EOF half-open reclaim + `remoteWriteClosed` tear-down ordering, and verifies end-to-end against an in-process pure-Dart SSH-2.0 server (`direct-tcpip`, TOFU MITM rejection, encrypted PEM passphrase wire isolation, 0 leaked sockets).

### 3. Android Local Runtime Speed (ARMv8 HW SHA-256 + DirFD Native NDK & Schema-2 `r17`)
- **ARMv8 HW SHA-256 + DirFD Native C/JNI Zstandard + 6-Thread POSIX Tar Extractor** (`android/app/src/main/cpp/`, `NativeExtractor.kt`): `libfeather_extract.so` (**`63.7 KB` APK-compressed**, raw `111.8 KB`, 16 KB Android 15+ ELF aligned, links only `libc.so`, Meta Zstd v1.5.7 BSD-3-Clause decoder-only `zstddeclib.c`) streams `r17` `.tar.zst` (8 MiB window, `< 16 MiB` RSS) through runtime-dispatched **ARMv8-A Hardware Crypto SHA-256** (`getauxval(AT_HWCAP) & HWCAP_SHA2`), a **refcounted DirFD LRU cache**, `DIR_FLAG_NEWLY_CREATED` Layer-2 `lstat` bypass, and a lock-free error-checked 6-thread bounded POSIX `O_NOFOLLOW` writer pool (**`3.15×` faster** 5k-file ASan benchmark, **21/21 ASan+UBSan+LSan PASS**, 0 FD leaks, real host-Linux JNI tests with `-Dfeather.requireHostJni=true`).
- **Zero-Redundant-I/O Layered Downloader & Delta Engine Upgrades** (`FeatherManifest.kt`, `FeatherRuntimeDownloader.kt`, `FeatherRuntimeController.kt`): Restores HTTP Keep-Alive across range segments, skips redundant Java SHA-256 on `.tar.zst` when fused C SHA-256 is active (`-162.89 MiB` flash re-read), runs layer-by-layer `download → extract → delete` (`-89.63 MiB` peak temp flash), and supports atomic `applyEngineSwap` delta upgrades (**`-55.5%` download, `2.14×` faster extraction**).
- **ART Baseline Profile, Fast Cold Boot & Node 24 Bytecode Compile Cache** (`android/app/src/main/baseline-prof.txt`, `FeatherDshProcess.kt`, `FeatherLaunch.kt`, `FeatherSecureStore.kt`, `runtime/direct/processes.mjs`): Expanded ART Baseline Profile + cached `@Volatile SecretKey` + `.dsh-clean-stop` marker skipping cold `/proc` scans + `5 ms` initial loopback ready polling + persisted `.prepared.v1` fingerprint + `NODE_COMPILE_CACHE` wired into `nodeOptions()`.
- **R8 Full Optimization + Resource Shrinking + Dart Obfuscation & Split Debug Symbols** (`android/app/build.gradle.kts`, `tooling/build-feather.sh`): Strictly audits `uses-permission:` and `uses-permission-sdk-23:` against the 6 minimal permissions, verifies all 6 arm64 app `.so` helpers (`libfeather_extract.so <= 150 KB` compressed), `libsqlite3.so` & `assets/runtime/` absence, and Dart/Kotlin `v2.7.0` + 13-constant Schema-2 `r17` runtime contract sync.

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
