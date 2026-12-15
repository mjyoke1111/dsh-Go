# DSH Feather (`feather/`)

Clean-slate, multi-platform, high-speed native client for [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) targeting **Android, Linux, macOS, Windows, and iOS**, built on `packages/dsh_client` and hardware-accelerated `packages/dartssh2`.

## Architecture & Performance Engineering (`v3.1.0`)

DSH Feather `v3.1.0` delivers a **`12.10 MB`** signed Android APK (`12,684,913 B`, **`-94.6%`** vs upstream `222.71 MB`) and **`13.78 MB`** relocatable Linux x86_64 desktop bundle (`14,446,447 B`) alongside full macOS/Windows/iOS runners, accelerates SSH AES-128-GCM by **`3,107×–3,123×` vs PointyCastle** (`2,592.4–2,656.9 MB/s` end-to-end Dart FFI; **`3,765.9 MB/s`** x86_64 C11 8-way AES-NI; **`2,435.1 MB/s`** ARM64 C11), adds **8-way AVX2 ChaCha20 (`1,143.7 MB/s`)**, **SHA-NI (`1,513.4 MB/s`)**, **Fused AES-CTR+HMAC-ETM (`735.9 MB/s`)**, and **constant-time X25519 (`47.3 µs/op`)**, unpacks on-demand **Schema-2 layered `r17` Zstandard runtimes** via our 16 KB-aligned C11/JNI library (`libfeather_extract.so`, `81.2 KB` compressed, 43 symbols), passes **1,672 / 1,672 automated real-boundary tests (`0` failures, `0` strict analyzer issues)**, and preserves **6 minimal Play-Protect-clean Android permissions**.

### 1. >3,100× Native C11/SIMD FFI SSH Crypto (43 APIs) & High-Concurrency `dsh_client`
- **Zero-Dependency C11 Hardware Crypto (`android/app/src/main/cpp/feather_crypto.{h,c}`, `packages/dartssh2/lib/src/utils/native_crypto*.dart`)**: Exports **43 `FEATHER_CRYPTO_API` symbols** — backward-compatible 320B v1 + 640B 8-way pipelined v2 AES-GCM, 8-way AVX2/SSSE3/SSE2 ChaCha20-Poly1305, x86_64 SHA-NI SHA-256 & 64-bit SHA-512, pre-keyed AES-CTR & midstate-cached HMAC-SHA256/512, single-call Fused AES-CTR+HMAC-{256,512}-ETM, constant-time RFC 7748 X25519 (with low-order rejection), and 16B-header wipeable allocator. Embedded into Android's `libfeather_extract.so` (`81.2 KB`), compiled standalone as `libfeather_crypto.{so,dll}` (`94 KB`) on Linux/Windows, and statically linked on macOS/iOS (`STRIP_STYLE = non-global` + `-Wl,-u,_feather_*`), with transparent fallback to `41×` pure-Dart `FastAesGcmCipher`.
- **`packages/dsh_client` & `packages/dartssh2` Upgrades**: Dedicated `DshDecoderWorker.wsShared` isolate lane (`Isolate.immediate`), contiguous `List` `_EventLog`, O(log N) binary-search `forkPointAfterReply`, full denylist stream compaction, zero-expand `_extractStreamFailure`, and real queued-byte SSH uplink backpressure (`waitForWritable()`).

### 2. Multi-Platform Runtime, Concurrency Hardening & Adaptive Desktop UI
- **Cross-Platform Platform Layer (`lib/core/`, `lib/runtime/`, `lib/state/`, `ios/Runner/AppDelegate.swift`)**: `DesktopProcessRuntimeBridge` supervises host `dsh web` on Linux/macOS/Windows; `DesktopSecretStore` seals secrets in POSIX `0600` AES-256-GCM keyfiles; iOS uses Apple CryptoKit + Keychain; `ChatController`, `ConnectionController`, `HostsController`, `SessionsController`, and `FeatherSshTunnel` harden active-session delete races, SSH reconnect stranding, two-phase secret hydration, and tunnel backpressure.
- **Adaptive Split-Pane, Quick Switcher & Enhanced 2-Tier Markdown (`lib/ui/`)**: Width `>= 900px` renders a resizable, collapsible split-pane sidebar with `Ctrl/Cmd+K` Quick Switcher; `FeatherMarkdownFastPath` supports CJK and `snake_case` replies with 256-entry LRU caches, chunks `> 80`-line code blocks, fixes touch/wheel scroll fighting (`_autoFollowBottom`), lazily formats large tool arguments, and bundles `OFL.txt` font license attribution.

### 3. APK Diet, Turbo C11 Extractor & Android Runtime (`r17`)
- **APK Diet (`keep.xml`, `tooling/prune_flutter_assets.py`, `tooling/recompress_apk_zopfli.py`, `tooling/package-linux.sh`, `tooling/build-feather.sh`)**: Strict resource shrinking + `optimizedResourceShrinking`, unused font/shader pruning (`AssetManifest.bin` + `FontManifest.json` 0 dangling entries), `-DHUF_FORCE_DECOMPRESS_X1=1`, `-Wl,--icf=all`, and 40-iteration Zopfli recompression (`-492.2 KB`, keeping `resources.arsc` & `baseline.prof*` `ZIP_STORED` and re-verifying `zipalign` + `apksigner`).
- **Turbo Extractor & Android Local Engine (`feather_extract.c`, `android/app/src/main/kotlin/.../runtime/`)**: Eliminated symlink pipeline stalls, inlined 0-byte files, added 1 KiB buffer bucket, NEON/SSE2 4K zero-page detection, `EMFILE` pool flushing, throttled `.state` writes, `diagnosticsCacheGen` TOCTOU protection, phase-aware status coalescing, and Schema-2 layered `r17` (`~163 MB` fresh, `~73 MB` / `-55.5%` future engine deltas + atomic `.old` rollback).

## Module Map & Key Invariants

| Area | Key Paths | Invariant / Responsibility |
| --- | --- | --- |
| **Native C11 Crypto & Extractor** | `android/app/src/main/cpp/feather_crypto.{h,c}`, `feather_extract.{h,c}`, `CMakeLists.txt` | Exports 43 `FEATHER_CRYPTO_API` symbols (v1 320B + v2 640B AES-GCM, AVX2 ChaCha20, SHA-NI, SHA-512, midstate HMAC, Fused ETM, X25519) + fused SHA-256 Zstd extractor; must pass ASan+UBSan+LSan in embedded & standalone modes. |
| **Multi-Platform Runners** | `android/`, `linux/`, `macos/`, `windows/`, `ios/` | Android enforces exact 6 permissions + `tools:node="remove"` (`AndroidManifest.xml`); Linux/Windows link `libfeather_crypto.{so,dll}`; macOS/iOS statically keep all 43 symbols via `STRIP_STYLE = non-global` + `-Wl,-u,_feather_*`. |
| **Runtime & Secret Layer** | `lib/core/runtime_contract.dart`, `lib/runtime/{desktop_runtime_bridge,desktop_secret_store,desktop_diagnostics_bridge,runtime_controller}.dart`, `android/.../runtime/FeatherRuntime{Downloader,Controller}.kt` | 13 Schema-2 runtime constants (`runtime-arm64-v8a-r17`) must match across Dart & Kotlin (`tooling/check_feather_contract.py`); fail-closed AES-256-GCM secrets on every platform. |
| **State & Transport** | `lib/state/{chat_state,connection_state,hosts_state,sessions_state,ssh_tunnel,update_checker}.dart` | `kFeatherAppVersion` must match `pubspec.yaml`; delete-epoch anti-resurrection, SSH reconnect & `waitForWritable()` backpressure, two-phase secret hydration. |
| **Adaptive UI & Markdown** | `lib/ui/chat/{chat_page,chat_message_list,markdown_view,composer_bar,tool_card,quick_switcher_dialog}.dart`, `lib/main.dart` | `>=900px` split-pane + `Ctrl/Cmd+K`, CJK/`snake_case` Tier-1 Markdown fast-path + chunked `>80`-line code blocks, `_autoFollowBottom`, bundled `assets/fonts/OFL.txt` `LicenseRegistry`. |

### 3. Rust C-ABI Hot-Path Accelerator (`rust/feather-fast`) & Ponytail Audit Hardening
- **Fat-LTO C-ABI Native Crate (`rust/feather-fast`, `include/feather_fast.h`)**: Compiles cleanly as `cdylib`/`staticlib` (`opt-level = 3`, `lto = "fat"`, `codegen-units = 1`, `strip = "symbols"`, `0` Clippy warnings, `4/4` release Rust tests + `c_abi_smoke.c` C11 ABI check) accelerating three terminal & archive hot paths (verified via `python3 rust/feather-fast/bench/bench_feather_fast.py`):
  - **ANSI/VT100 escape stripping & case-insensitive log search** (50k lines / 3.3 MB): **49.18 ms → 6.30 ms (`7.81×`)**
  - **Streaming UTF-8 ring-buffer compaction** (500× 256 KB → 32 KB / 300 lines, strict UTF-8 codepoint & newline snapping): **43.09 ms → 2.13 ms (`20.24×`)**
  - **Parallel Rayon + SHA-NI archive manifest verification** (64 × 1 MiB = 64 MiB, with path-traversal rejection): **50.58 ms → 3.62 ms (`13.97×`)**
- **Ponytail Audit Hardening**: Hoisted 6 hot-path `RegExp` allocations in `feather/lib/` (`transcript_export.dart`, `session_export_sheet.dart`, `hosts_state.dart`, `desktop_diagnostics_bridge.dart`), guarded `len == SIZE_MAX` wraparound in `feather_extract.c` (`deferred_dir_push`), and normalized `.github/workflows/ios-compile.yml` from 584 CRLF lines to Unix LF — while keeping all 43 `FEATHER_CRYPTO_API` symbols, C11 ASan+UBSan+LSan crypto/extractor suites, 6 minimal Android permissions, and Schema-2 `r17` runtime contract 100% green.

## Quick Commands

```bash
# 1. Verify Dart/Kotlin contract, repo health & Python tooling
python3 tooling/check_feather_contract.py
python3 tooling/check_repo_health.py
python3 -m unittest tooling/test_*.py runtime/tests/test_direct_inventory.py

# 2. Build Android 5 arm64 helpers (~0.25 MB) + signed 12.10 MB APK with strict audits
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py
bash tooling/build-feather.sh --strict --out dist/

# 3. Build & package relocatable Linux x86_64 release bundle (includes 94 KB libfeather_crypto.so)
cd feather && flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux && cd ..
bash tooling/package-linux.sh --out dist/

# 4. Run strict Flutter analysis + unit/widget/E2E tests (with live C11/FFI crypto)
gcc -std=c11 -O3 -shared -fPIC -DFEATHER_CRYPTO_STANDALONE=1 -Wall -Wextra -Werror -fvisibility=hidden \
  feather/android/app/src/main/cpp/feather_crypto.c -o /tmp/libfeather_crypto.so
cd feather && flutter pub get && flutter analyze && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so flutter test

# 5. Run Android Kotlin JUnit + real host-Linux JNI tests
cd feather/android
./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true --no-daemon
```

## Release, Signing & Website Sync

- **Android Signing**: Production releases use `io.github.mjyoke1111.dsh_feather` with the maintainer's persistent RSA-2048 keystore provided via local gitignored `feather/android/key.properties` (never commit `*.jks` or `key.properties`).
- **GitHub Releases**: Always pin `target_commitish` to the full 40-character commit SHA of the tagged commit and upload a unified `SHA256SUMS.txt` covering every published binary.
- **Website Sync**: After updating release versions/checksums in `site/feather/public/site-data.json`, run `node site/feather/scripts/check-site.mjs && node --test site/feather/tests/site.test.mjs` and deploy via `.github/workflows/pages.yml` or directly to the `gh-pages` branch (see [`site/feather/README.md`](../site/feather/README.md)).
