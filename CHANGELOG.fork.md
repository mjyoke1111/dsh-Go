# Fork Changelog (`mjyoke1111/dsh-Go`)

## v3.1.0 + Native Rust Accelerator & Ponytail Audit (2026-12-15)

- **Added `rust/feather-fast` C-ABI native crate (`cdylib`/`staticlib`, fat LTO, `include/feather_fast.h`):**
  - SIMD ANSI/VT100 escape stripping & zero-alloc line search (**49.18 ms → 6.30 ms, `7.81×`** on 50k lines / 3.3 MB).
  - Streaming UTF-8 ring-buffer compaction with codepoint/newline boundary snapping (**43.09 ms → 2.13 ms, `20.24×`** across 500× 256 KB → 32 KB compactions).
  - Parallel Rayon + SHA-NI SHA-256 archive manifest verification with traversal rejection (**50.58 ms → 3.62 ms, `13.97×`** on 64 × 1 MiB).
  - Verified with `cargo clippy --all-targets -- -D warnings` (`0` warnings), `cargo test --release` (`4/4`), and C11 ABI smoke test `tests/c_abi_smoke.c`.
- **Ponytail Audit fixes:**
  - Hoisted 6 hot-path `RegExp` allocations in `feather/lib/state/{transcript_export,hosts_state}.dart`, `feather/lib/ui/chat/session_export_sheet.dart`, and `feather/lib/runtime/desktop_diagnostics_bridge.dart`.
  - Guarded `len == SIZE_MAX` wraparound in `feather/android/app/src/main/cpp/feather_extract.c` (`deferred_dir_push`).
  - Normalized `.github/workflows/ios-compile.yml` CRLF hygiene (584 lines → LF).
- **Hard invariants verified:** `tooling/check_feather_contract.py` PASS, `tooling/check_repo_health.py` PASS, 43 `FEATHER_CRYPTO_API` symbols + embedded/standalone C11 crypto & 24/24 Zstd+Tar extractor tests PASS under ASan+UBSan+LSan, 48 Python tooling tests PASS, 51 Node runtime tests PASS, `site/feather` 9/9 checks & 7/7 tests PASS, `site/home/` and AGPL-3.0 `LICENSE` untouched.

This file records modifications made in the `mjyoke1111/dsh-Go` development fork relative to upstream [`ccch1mneyyy/dsh-Go`](https://github.com/ccch1mneyyy/dsh-Go).

## v3.1.0 — Hyper-SIMD Crypto (>3,100× Dart FFI / 8-Way AES-NI / AVX2 ChaCha20 / SHA-NI / X25519), Turbo Extractor & State Hardening, Original Brand Suite & Production Website

> **Verified Release Artifacts**:
> - **Android ARM64 Signed APK**: **`12.10 MB`** (`12,684,913 B`, **`-94.6%`** vs upstream `222.71 MB`; 40-iteration Zopfli saved `492.2 KB`; `libfeather_extract.so` **`81.2 KB`** APK-compressed `83,144 B` / `156.0 KB` raw `159,752 B`, 16 KB ELF aligned, exporting all **43 `T feather_*` SIMD crypto symbols**; `assets/dexopt/baseline.prof*` & `resources.arsc` `ZIP_STORED`; `AssetManifest.bin` + `FontManifest.json` 0 dangling entries; `OFL.txt` font license bundled; exact 6 minimal Play-Protect-clean permissions) · SHA-256 `ccb960e2c3902fba774e9612b46155d1391c5f2fe8d01ec23419379d659d86ad`.
> - **Linux x86_64 Native Desktop Bundle**: **`13.78 MB`** (`14,446,447 B`, packaged via `tooling/package-linux.sh`, `96,264 B` `lib/libfeather_crypto.so` exporting all 43 symbols, `0` missing shared libs, leaked `libsqlite3.so` stripped, `.desktop` + `io.github.mjyoke1111.dsh_feather.svg`, headless Xvfb Impeller smoke-verified `SMOKE_RC=124`) · SHA-256 `fdd16ec2b73949743955078fbb711a40d8da87527515d85745adaf349360b599`.
> - **Automated Verification**: **1,672 / 1,672 real-boundary tests passed, 0 failures, 0 strict analyzer issues** (`C11 Extractor` **24/24 ASan+UBSan+LSan**, `C11 Crypto` **9/9 embedded + 9/9 standalone ASan+UBSan+LSan + TEST_HOOKS**, `Python Tooling & Repo Health` **48/48** + `REPO_HEALTH=PASS`, `Node Runtime` **51/51**, `site/feather` **7/7** + 9 static checks + Playwright Chromium QA, `dartssh2` **780/780** w/ live FFI, `dsh_client` **432/432**, `Flutter` **205/205**, `Kotlin JUnit + Real Host-Linux JNI` **116/116**).

### >3,100× Native C11/SIMD Super-Crypto (43 Symbols), X25519 KEX, Fused ETM & SSH Backpressure (`feather/android/app/src/main/cpp/`, `packages/dartssh2/`, `feather/{macos,ios}/`)
- **43-Symbol Native C11/SIMD Core (`feather_crypto.{h,c}`, `feather_crypto_test.c`)**:
  - Preserved backward-compatible 320B v1 AES-GCM ABI while adding 640B **8-way pipelined v2 AES-GCM** (`feather_aes_gcm_*_v2`), **8-way AVX2 ChaCha20** (with `_mm256_zeroupper()`, SSSE3 `pshufb`, SSE2 & SW fallback honoring `caps_mask=0`), **x86_64 SHA-NI hardware SHA-256**, **64-bit SHA-512**, pre-keyed AES-CTR (preserving partial keystream blocks + `set_iv`), pre-keyed midstate-cached **HMAC-SHA256 & HMAC-SHA512**, single-call **Fused AES-CTR + HMAC-{256,512}-ETM**, **constant-time RFC 7748 X25519** (`FEATHER_CRYPTO_ERR_LOW_ORDER = -3` on all-zero secrets), and 16B-header wipeable allocator (`feather_buf_alloc_wipeable` / `feather_buf_wipe_free_auto`).
  - Hardened security & portability: branchless `aes_xtime`, strict-aliasing-free `memcpy`, `fc_secure_wipe` on all context paths, `nonce_len` overflow guard, `clang-cl` guard, and static compilation + `STRIP_STYLE = "non-global"` + 43 `-Wl,-u,_feather_*` keep flags in `feather/{macos,ios}/Runner.xcodeproj/project.pbxproj`.
  - **Verified Colab x86_64 (`AMD EPYC 7B12`, `caps=0x3f0`) + ARM64 (`Neoverse-N1`, `caps=0x0f`) Benchmarks**:
    - x86_64 C11: 8-way AES-128-GCM **`3,444.3–3,765.9 MB/s`** (`4,707×`); AES-256-GCM **`3,161.6–3,279.6 MB/s`**; 8-way AVX2 ChaCha20-Poly1305 **`1,139.9–1,143.7 MB/s`** (`~91×`); SHA-NI SHA-256 / HMAC-SHA256 **`1,513.4 / 1,509.3 MB/s`**; pre-keyed AES-128-CTR **`1,427.5 MB/s`**; Fused CTR+HMAC256-ETM **`735.9 / 731.0 MB/s`**; X25519 **`21,154 ops/s` (`47.3 µs/op`)**.
    - End-to-End Dart FFI (x86_64): AES-128-GCM **`2,592.4–2,656.9 MB/s`** (`3 ms`) vs PointyCastle `0.8 MB/s` (`9,589–9,750 ms`) => **`3,107×–3,123×` speedup** (`75.3×–80.3×` over pure-Dart `FastAesGcmCipher` `33.2 MB/s`); SHA-256 **`1,358.7–1,368.0 MB/s`** (`23×–40×`); SHA-512 **`384.3–394.9 MB/s`** (`71×–78×`); HMAC-SHA512 **`379.7–388.8 MB/s`** (`71×–73×`); X25519 **`49–53 µs`** (`15×–17×` vs TweetNaCl `789–849 µs`).
    - ARM64 C11 (`-O3 -flto`): AES-128-GCM **`2,435.1 / 1,603.3 MB/s`**, HMAC-SHA256 **`1,384.2 MB/s`**, X25519 **`4,733 ops/s` (`211 µs/op`)**.
- **`packages/dartssh2` Wiring & Real Backpressure (`native_crypto*.dart`, `kex_x25519.dart`, `ssh_transport.dart`, `ssh_channel.dart`, `ssh_forward.dart`)**:
  - Wired all v2/v3.1 native symbols, fixed rekey MAC bug (`_remoteMacType!`), fixed `NativeSha256/512Digest` fallback recursion, wiped `_OneShotScratch.hash` in `finally`, removed stray `pinenacl` import in `hostkey_rsa.dart`, and added real queued-byte uplink backpressure `waitForWritable({int maxBufferedBytes = 256 * 1024})`.

### `packages/dsh_client` & `feather/lib/state` Hyper-Optimization & Concurrency Fixes
- **`packages/dsh_client` (`models.dart`, `transcript.dart`, `messages_api.dart`, `worker_isolate.dart`, `carrier.dart`, `background_session_read.dart`, `mux.dart`)**:
  - Full denylist-based `_log` compaction + zero-expand `_extractStreamFailure`; contiguous `List` `_EventLog` fast-path + `lastApplyChangedView`; O(log N) binary-search `forkPointAfterReply` & O(1)-space `forkPointBeforePrompt`; dedicated `DshDecoderWorker.wsShared` lane (`Isolate.immediate`); broad `Object` inline fallback; loopback `Accept-Encoding: identity`; guarded `link.start()`/`close()` + `_pendingRequests.clear()`.
- **`feather/lib/state` (`chat_state.dart`, `connection_state.dart`, `hosts_state.dart`, `sessions_state.dart`, `ssh_tunnel.dart`)**:
  - Fixed buffered-delta drop on no-op events & `onError`; fixed active-session delete preview/snippet/cache resurrection (`markPreviewSessionsDeleted`, monotonic epoch, pending-save refcounts); guarded `regenerateLastTurn` double-tap; fixed SSH reconnect stranding (`_connectInFlight`, transient reconnect when `!preserveBackoff`, 30s foreground slow retries) & removed duplicate `mux.start()`; two-phase active-host-first secret hydration; monotonic `_refreshSeq` + stale snippet pruning; wired `waitForWritable()` backpressure + 64-bridge cap + half-close race fix.

### Flutter UI Polish, C11 Extractor Turbo, Kotlin Hardening & APK Diet (`feather/`)
- **Flutter UI (`markdown_view.dart`, `chat_message_list.dart`, `chat_page.dart`, `composer_bar.dart`, `tool_card.dart`, `chat_message_items.dart`, `settings_sections.dart`, `main.dart`)**:
  - Enabled CJK & `snake_case` Tier-1 fast-path (caching `<1600`-char replies, 256-entry LRU), fixed Unicode space/punct & `@` email bailout, fixed `_selectionDelegate` lifetime & `_FlatSyntaxSpanRenderer` parent-scope inheritance, chunked `>80`-line code blocks; added `_autoFollowBottom` fixing touch fling + mouse-wheel autoscroll fighting; debounced settled-vs-live `ChatSearchCache`; lazy `_prettyArgs`/preview & fixed `itemExtent` in `ToolCard`; added Website & Open Source Licenses links + bundled `OFL.txt` `LicenseRegistry`.
- **C11 Extractor Turbo, Kotlin Runtime & APK Diet (`feather_extract.c`, `CMakeLists.txt`, `proguard-rules.pro`, `FeatherRuntimeDownloader.kt`, `FeatherRuntimeController.kt`, `build-feather.sh`)**:
  - Eliminated symlink pipeline stall, inlined 0-byte files, added 1 KiB buffer bucket, NEON/SSE2 `is_zero_page_4k`, `fchmod` on cached `dirfd`, `w[64]` stack wipe in `sha256_compress`, `writer_pool_flush` on `EMFILE`, `-DHUF_FORCE_DECOMPRESS_X1=1`, `-Oz` on JNI wrapper, `-Wl,--icf=all`, tighter ProGuard, and 40-iteration Zopfli (`-492.2 KB`).
  - Throttled `.state` writes with snapshot-derived counts + `finally` flush, reused `ByteBuffer.wrap`, added 5s TTL `diagnostics()` cache with `diagnosticsCacheGen` TOCTOU protection, and phase-aware `broadcastStatus()` coalescing.

### Original AGPL-3.0 Brand Suite, Production Website & CI/CD Organization (`docs/brand/`, `site/feather/`, `.github/`, `tooling/`)
- **100% Original AGPL-3.0 Brand Suite (`docs/brand/`, `tooling/generate_brand_assets.py`)**:
  - Crafted 5 precision vector masters (`logo`, `wordmark`, `banner`, `poster`, `architecture`) and deterministic generator producing 34 outputs — replacing all default Flutter app icons across macOS (7 PNGs), iOS (15 opaque RGB PNGs), and Windows (`app_icon.ico` 7 sizes) plus `og-card.png` (`1200x630` RGB) and `apple-touch-icon.png` (`180x180` RGB).
- **Production Bilingual Website (`site/feather/`, `.github/workflows/pages.yml`)**:
  - Built zero-CDN, strict-CSP static website deployed to [`https://mjyoke1111.github.io/dsh-Go/`](https://mjyoke1111.github.io/dsh-Go/) with 100% EN/ZH parity, dark/light themes, interactive 5-platform download matrix + live GitHub Release hydration (trusted URL/filename/tag validation), interactive 5-workload benchmark chart, 6-permission audit table, Schema-2 vs Desktop architecture stage, nested 404 recovery, and full automated test + Chromium QA coverage.
- **Repository & CI/CD Hardening (`.github/workflows/feather-ci.yml`, `.github/dependabot.yml`, `tooling/package-linux.sh`, `tooling/check_repo_health.py`)**:
  - Upgraded CI with live `libfeather_crypto.so` FFI testing in `dart-verify`, dual-mode C crypto ASan/UBSan/LSan + `TEST_HOOKS`, LSan in `kotlin-verify`, `site/feather` verification, `package-linux.sh`, `--obfuscate`, macOS/iOS/Windows symbol checks, unified multi-platform `release`, Dependabot, and automated `check_repo_health.py` (10/10 tests).

## v3.0.0 — Multi-Platform Production Edition (>1,200× Hardware C11/FFI SSH Crypto, Android 12.00 MB APK + Linux x64 Desktop Bundle + macOS/Windows/iOS Runners, 2-Tier Markdown & Full Repo Audit)

> **Verified Release Artifacts**:
> - **Android ARM64 Signed APK**: **`12.00 MB`** (`12,582,425 B`, **`-94.6%`** vs upstream `222.71 MB` and `-632 KB` lighter than `v2.7.0`; Zopfli saved `487.7 KB`; `libfeather_extract.so` **`73.3 KB`** APK-compressed `75,105 B` / `133.7 KB` raw `136,928 B`, 16 KB ELF aligned, exporting all **14 `feather_*` FFI hardware crypto symbols**; `assets/dexopt/baseline.prof` `1,112 B` + `baseline.profm` `213 B` `ZIP_STORED`; `AssetManifest.bin` + `FontManifest.json` 0 dangling entries; exact 6 minimal Play-Protect-clean permissions) · SHA-256 `90de1ba2c6b4a4d63bd2171fa293160030de3fa6aa109b227989b5c2babdb24c`.
> - **Linux x86_64 Native Desktop Bundle**: **`13.64 MB`** (`14,306,484 B`, relocatable GTK3 + Impeller release bundle with `47,080 B` `lib/libfeather_crypto.so` exporting all 14 symbols, `0` missing shared libs, headless Xvfb Impeller smoke-verified `SMOKE_RC=124`) · SHA-256 `b87ed2a254ae53813222b6c6cc606245596ede736e505075e2051e8a1a086548`.
> - **Automated Verification**: **1,467 / 1,467 real-boundary tests passed, 0 failures, 0 strict analyzer issues** (`C11 Extractor` **21/21 ASan+UBSan+LSan**, `C11 Crypto` **6/6 ARM64 + x86_64 ASan+UBSan+LSan**, `Python Tooling` **33/33** + `pins.json` `android=241, ohos=278`, `Node Runtime` **51/51**, `dartssh2` **764/764** w/ live FFI, `dsh_client` **308/308**, `Flutter` **178/178**, `Kotlin JUnit + Real Host-Linux JNI` **106/106**).

### >1,200× Hardware-Accelerated C11/FFI SSH Crypto & Low-Memory `dsh_client` (`feather/android/app/src/main/cpp/`, `packages/dartssh2/`, `packages/dsh_client/`)
- **Zero-Dependency C11 Hardware Crypto Core (`feather_crypto.{h,c}`, `feather_crypto_test.c`, `CMakeLists.txt`)**:
  - Built a portable C11 crypto core exporting 14 `FEATHER_CRYPTO_API` symbols (`feather_crypto_caps`, `feather_buf_{alloc,free,wipe_free}`, `feather_aes_gcm_{key_init,encrypt_ctx,decrypt_ctx,encrypt,decrypt}`, `feather_chacha20_poly1305_{encrypt,decrypt,decrypt_len}`, `feather_aes_ctr_crypt`, `feather_hmac_sha256`), dual-compiled into Android `libfeather_extract.so` (`FEATHER_CRYPTO_STANDALONE=0`) and desktop `libfeather_crypto.{so,dll}` (`FEATHER_CRYPTO_STANDALONE=1`).
  - Dispatches at runtime to **ARMv8-A AES/PMULL/SHA2** and **x86_64 AES-NI/PCLMULQDQ/SSSE3/AVX2/SHA** using LTO-safe `__attribute__((target(...), noinline))` with constant-time tag checks, NIST length guards, and zero-leak wiping (`feather_buf_wipe_free`).
  - **Verified ARM64 (`caps=0x0f`, `-O3 -flto`, 32 MiB)**: AES-128-GCM **`2,299.0 MB/s`** enc / **`1,970.7 MB/s`** dec; AES-256-GCM **`1,890.4 MB/s`** enc / **`1,677.0 MB/s`** dec; AES-128-CTR **`3,410.3 MB/s`**; HMAC-SHA256 **`1,377.5 MB/s`**; ChaCha20-Poly1305 **`459.5 / 467.7 MB/s`**.
  - **Verified x86_64 (`caps=0x1f0`, `-O3 -flto`, 32 MiB)**: AES-128-GCM **`1,240.0 / 1,214.8 MB/s`**; AES-256-GCM **`1,114.9 / 1,078.9 MB/s`**; AES-128-CTR **`1,915.0 MB/s`**; ChaCha20-Poly1305 **`742.0 / 739.0 MB/s`**.
- **Zero-Overhead `dart:ffi` Bridge (`packages/dartssh2/lib/src/utils/native_crypto*.dart`, `dartssh2.dart`)**:
  - Wired `dart:ffi` (`isLeaf: true`, zero `package:ffi` dependency, single reusable slab, `NativeFinalizer` + `dispose()`, strict key-size & short-packet guards) transparently into `SSHTransport` with automatic fallback to `50×` pure-Dart `FastAesGcmCipher`.
  - **Measured end-to-end Dart FFI speedup (x86_64 AES-NI, 4+4 MiB)**: **`984.5–1,090.8 MB/s`** (`7–8 ms`) vs PointyCastle **`0.8–0.9 MB/s`** (`9,383–9,730 ms`) => **`1,266×–1,279×` speedup** (**`29.1×–33.4×`** faster than pure-Dart `FastAesGcmCipher`).
- **`packages/dsh_client` Throughput & Memory Upgrades (`worker_isolate.dart`, `transcript.dart`, `connection.dart`, `mux.dart`, `json.dart`, `models.dart`)**:
  - Added lazy persistent `DshDecoderWorker` isolate with `TransferableTypedData`, 64-element chunked copy-on-write `_DurableFold`, incremental resync append, `compactForTranscript` stream compaction (preserving `streamBounds`/`failure`), memoized `Message.isFinalAnswer`, reverse `_recomputeTitle()`, `maxConnectionsPerHost = 6` + loopback `Accept-Encoding: identity`, hoisted RegExps, `utf8ByteLength`, and zero-copy NDJSON decoding.

### True Multi-Platform Runners, Fail-Closed Platform Security & Adaptive Desktop UI (`feather/`)
- **Multi-Platform Flutter 3.47.7 Runners (`feather/{linux,macos,windows,ios}/`)**:
  - Added production native runners for **Linux** (GTK3 + CMake `libfeather_crypto.so` + `.desktop` entry), **Windows** (Win32 + CMake `feather_crypto.dll`), **macOS** (unsandboxed desktop entitlements for host `dsh web` + SSH/HTTP), and **iOS** (native `CryptoKit` + Keychain AES-256-GCM in `AppDelegate.swift` with read-only lookup & bounded retry).
- **Cross-Platform Runtime & Security Layer (`feather/lib/core/`, `feather/lib/runtime/`, `feather/lib/state/`)**:
  - Added `FeatherPlatform` (`featherPlatformProvider`), shared `resolveDirectHttpEndpoint`, `DesktopProcessRuntimeBridge` (safe host `dsh web` lifecycle, hardened Windows quoting & `taskkill /T /F`, concurrent `start()` serialization), fail-closed `DesktopSecretStore` (AES-256-GCM keyfile with POSIX `0600` & parent symlink guards), `DesktopDiagnosticsBridge`, and platform-aware `UpdateChecker` (`3.0.0`).
  - Added `draftKeysProvider` for O(1) sidebar draft indicators, collapsed 5 redundant catch cascades in `runtime_bridge.dart`, and removed 14 zero-reference dead wrappers.
- **Adaptive Desktop Layout, Quick Switcher & 2-Tier Markdown Rendering (`feather/lib/ui/`)**:
  - Added adaptive `>= 900px` resizable/collapsible split-pane sidebar (`SessionsSidebarBody(embedded:)`) with inner `Scaffold` layout isolation and `Ctrl/Cmd+K` `QuickSwitcherDialog`.
  - Built 2-tier `FeatherMarkdownFastPath` (bypassing `GptMarkdown` for plain/inline prose while strictly falling back on loose lists, LaTeX `\begin{`/`\(`, tables, and non-ASCII edge cases), invariant `SelectionArea` with `_contentKey` reparenting, flat-coalescing `_FlatSyntaxSpanRenderer`, settled folded preview caching, and throttled live fences.
  - Fixed `ComposerBar` `Image.memory` 20–160 MB cache leak (`ResizeImage` + `evictPreview` + `TransferableTypedData`), added native IME/clipboard image paste (`contentInsertionConfiguration`), cleared attachments on session/host switch, eliminated `AssistantTurn` allocation/rebuild churn, and added `findChildIndexCallback` in `SessionsDrawer`.

### APK Size Diet, P0 Audit Fixes & Whole-Repo Production Deslop (`tooling/`, `runtime/`, `feather/`, `.github/`)
- **APK Diet (`-632 KB` vs `v2.7.0`, `12.00 MB` final signed APK)**:
  - Enabled strict resource shrinking (`keep.xml` + `android.r8.optimizedResourceShrinking=true`), stripped `META-INF/androidx/**` and `vcsInfo`, added `tooling/prune_flutter_assets.py` (pruning 7 unused Latin Modern math OTFs + `ink_sparkle.frag` while rewriting `AssetManifest.bin` + `FontManifest.json` cleanly with 0 dangling entries), and added `tooling/recompress_apk_zopfli.py` (`advzip -z -4`, saving `487.7 KB` while preserving `ZIP_STORED` alignment on `resources.arsc` & `baseline.prof*` and verifying `zipalign` + `apksigner`).
- **Whole-Repo Production Audit & Deslop**:
  - Fixed P0 `runtime/patches/pins.json` SHA-256 sync against `@earendil-works/pi-ai@1.5.0` (`android=241, ohos=278` PASS); fixed P0 symlink-following Kotlin test teardown race (`tempDir.deleteRecursively()` -> `deleteRecursivelySafely(tempDir)` across all test suites); extracted shared `tooling/check_feather_contract.py` & `tooling/ensure-android-ndk.sh`; enforced `-Dfeather.requireHostJni=true` under `--strict` in `build-feather.sh` & `.github/workflows/feather-ci.yml`; added `.editorconfig`; tightened `.gitignore`, `feather/.gitignore`, and `feather/analysis_options.yaml` (`0` issues); audited & pruned slop/narration comments across Kotlin/Dart/C sources.

## v2.7.0 — Warp Engine (50× SSH AES-GCM, ARMv8 HW SHA-256 + DirFD Native Extractor, O(1) Streaming/Drafts/Search, Virtualized Diffs/Sheets & Crash Boundaries)

> **Verified Release APK Size**: **`12.60 MB`** (`13,215,319 B`, **`-94.3%`** vs upstream `222.71 MB`; `libfeather_extract.so` **`63.7 KB`** APK-compressed `65,259 B` / `111.8 KB` raw `114,464 B`, 16 KB ELF aligned; `assets/dexopt/baseline.prof` `906 B` + `baseline.profm` `210 B`; exact 6 minimal Play-Protect-clean permissions) · **1,379 / 1,379 automated tests passed, 0 failures, 0 analyzer issues** (`real_host_jni=True`, `controller_tests=True`, C ASan+UBSan+LSan **21/21 PASS**, Flutter **147/147 PASS**, Kotlin JUnit + Host-JNI **106/106 PASS**, `dsh_client` **300/300 PASS**, `dartssh2` **760/760 PASS**, Node runtime **45/45 PASS**).

### 50× SSH Crypto, O(1) Wire Buffers & Protocol Engine (`packages/dartssh2/`, `packages/dsh_client/`)
- **50× Pure-Dart NIST SP 800-38D AES-GCM (`fast_aes_gcm.dart`, `ssh_transport.dart`)**:
  - Replaced PointyCastle's bit-by-bit per-packet `GCMBlockCipher` (`0.6–0.8 MB/s`) with a pre-keyed single-`AESEngine` + 4 KiB 8-bit Shoup GHASH lookup-table `FastAesGcmCipher` (0 per-block allocations, constant-time tag verification before decryption).
  - Measured **`50.2×–54.3×` speedup** in real Dart VM benchmarks (**`35.2–39.2 MB/s`** across 4 MiB encrypt + 4 MiB decrypt).
- **Zero-Allocation ChaCha20-Poly1305 & Bounded Framing (`openssh_chacha20_poly1305.dart`, `ssh_transport.dart`, `chunk_buffer.dart`, `list.dart`, `ssh_channel.dart`, `stream.dart`, `ssh_forward.dart`)**:
  - Fixed `ChunkBuffer` monotonic memory growth (`O(total_bytes)` → `O(live_bytes)` bounded `<= 128 KiB` on 32 MiB streams while preserving view-aliasing safety).
  - Cached `_pendingChaChaPacketLength` across fragmented TCP segments, reused `ChaCha20Engine`×2 + `Poly1305` instances, enabled in-place packet encryption, batched 4-byte CSPRNG padding, and bounded `_rekeyPendingPackets` at 16 MiB.
  - Eliminated 32× `SSHChannel` `WINDOW_ADJUST` pause/resume amplification (`force: _localWindow < localMaximumPacketSize`), added `readBufferedSync()` fast-path, and hardened `SSHForwardChannel` error/sink teardown.
- **O(1) `dsh_client` Transcript Slices, Mux Queue & Multipart Framing (`transcript.dart`, `mux.dart`, `binary_response.dart`)**:
  - Exposed cached immutable `ChatTranscript.durableItems` & `liveDraftItems` with O(1) reference stability; replaced `MuxStream._uplink.removeAt(0)` (`O(N)`) with `Queue.removeFirst()` (`O(1)`); hoisted multipart delimiter with SIMD `indexOf` pre-check.

### Native ARMv8 Hardware Crypto SHA-256, DirFD Cache & Zero-Redundant-I/O Android Runtime (`feather/android/`, `runtime/`)
- **Hardware-Accelerated Native Extractor (`feather_extract.c`, `CMakeLists.txt`, `feather_extract_test.c`)**:
  - Added runtime-dispatched **ARMv8-A Hardware Crypto SHA-256** (`getauxval(AT_HWCAP) & HWCAP_SHA2`, isolated `__attribute__((target("crypto"), noinline))`) with early checksum fail-fast before writer-pool flush.
  - Added refcounted **DirFD LRU cache** (`openat`/`mkdirat`/`symlinkat`/`unlinkat`/`fstatat`, 0 FD leaks verified via `/proc/self/fd`), `DIR_FLAG_NEWLY_CREATED` fresh-subtree Layer-2 `lstat` elimination, lock-free atomic `writer_pool_check_error()`, gated condvar signaling, `posix_fadvise`, `512 KiB` buffers, and `-Wl,--hash-style=gnu` + `-Wl,--icf=safe`.
  - Achieved **`3.15×` faster** 5k-file ASan extraction (`798.5 ms` → **`253.8 ms`**) with **21/21 ASan+UBSan+LSan PASS** (`0` warnings, `0` leaks, `0` FD leaks).
- **Zero-Redundant-I/O Downloader & Fast-Boot Runtime (`FeatherRuntimeDownloader.kt`, `FeatherDshProcess.kt`, `FeatherLaunch.kt`, `FeatherRuntimeController.kt`, `FeatherSecureStore.kt`, `FeatherDshService.kt`, `baseline-prof.txt`, `proguard-rules.pro`, `runtime/direct/processes.mjs`)**:
  - Restored HTTP Keep-Alive across range segments (saving 42 TLS handshakes), skipped redundant Java SHA-256 on `.tar.zst` when fused C SHA-256 is active (`-162.89 MiB` flash re-read), switched layered install to `download → extract → delete` (`-89.63 MiB` peak temp flash), moved `.part.state` I/O outside `stateLock`, bumped segment buffers to `256 KiB`, and added best-effort `Os.posix_fallocate`.
  - Persisted `.dsh-clean-stop` marker to skip cold `/proc` walks + fast ASCII `list()`, lowered initial loopback ready probe to `5 ms`, added prefix fast-path to `FeatherLogRedactor`, persisted `.prepared.v1` SHA-256 fingerprint for `prepareDirect()`, eliminated double `selectMethod()`, added single-pass `diagnostics()`, cached `@Volatile SecretKey` with invalidation retry, expanded ART Baseline Profile, narrowed R8 rules, and wired `NODE_COMPILE_CACHE` into `nodeOptions()`.

### Production Crash Boundaries, O(1) State/Drafts & Byte-Bounded Caches (`feather/lib/state/`, `feather/lib/main.dart`, `feather/lib/app.dart`)
- **Global Error Boundaries, Crash Ring Buffer & Frame Metrics (`crash_log.dart`, `main.dart`, `app.dart`, `diagnostics_state.dart`, `diagnostics_page.dart`)**:
  - Installed global `FlutterError.onError`, `PlatformDispatcher.instance.onError`, `FeatherErrorCard` (`ErrorWidget.builder`), `FeatherCrashLog` (20-entry newest-first ring buffer with comprehensive token/cookie/JWT/AWS/Gemini/HF/npm/KV redaction), `FeatherFrameMetrics` (120-frame rolling `p95FrameMs` & `jankFrameCount`), and 1-tap **`Copy Redacted Report`** in `/perf` (`DiagnosticsPage`).
  - Removed pre-`runApp()` 2s `getStatus()` cold-start gate and deferred startup Settings RPCs via local `themeModeProvider`/`autoHibernatePreferenceProvider`.
- **O(1) Streaming, Drafts, Parallel Keystore & Hardened Tunnel (`chat_state.dart`, `drafts_state.dart`, `hosts_state.dart`, `sessions_state.dart`, `connection_state.dart`, `ssh_tunnel.dart`, `transcript_export.dart`)**:
  - Wired `ChatController` directly to `transcript.durableItems`/`liveDraftItems` (including live `ToolChatItem` tail isolation), added 24 MiB transcript & 16 MiB attachment byte-bounded LRU caches, parallel `Future.wait` attachment downloads on `regenerateLastTurn()`, O(log E + |turn|) `_extractTurnUsage()`, and deferred preview `jsonEncode`.
  - Switched `DraftsController` to O(1) incremental UTF-8 JSON byte accounting per keystroke (`_jsonStringUtf8Bytes`), parallelized Keystore hydration (`activeHostId` first) with sibling ciphertext reuse, added dedicated `lastActiveSessionId` pref key, and hardened `FeatherSshTunnel` (512 KiB high-water mark, no per-chunk global flush, 5s post-remote-EOF half-open reclaim, `remoteWriteClosed` tear-down ordering).

### O(Δ) Markdown, Zero-Ticker Settled Cards & Virtualized Power UI (`feather/lib/ui/`)
- **O(Δ) Streaming Markdown & Zero-Ticker Rendering (`markdown_splitter.dart`, `markdown_view.dart`, `thinking_block.dart`, `chat_page.dart`, `chat_message_list.dart`, `chat_message_items.dart`, `chat_banners.dart`)**:
  - Implemented incremental O(Δ) streaming splitting with CRLF normalization, exact post-stream link-definition verification (`exactPrefixVerify: !widget.streaming`), preserved `_builtSelectable` across turn completion, avoided LRU thrash during live streaming code fences, and added inline `> 80`-line code folding.
  - Eliminated idle tickers on settled `ThinkingBlock` cards (`_ActivePulseDot` mounted only while active), bypassed `AnimatedSize` during live streaming, memoized O(1) in-chat search with max 2 `GlobalKey`s, kept an invariant wrapper tree to prevent remounts, and added `Semantics(liveRegion: true)` on `ChatErrorBanner`.
- **Virtualized Diffs, Code Viewer & Sheets (`tool_card.dart`, `code_fullscreen_sheet.dart`, `engine_logs_sheet.dart`, `model_picker_sheet.dart`, `conversation_outline_sheet.dart`, `custom_provider_sheet.dart`, `composer_bar.dart`)**:
  - Upgraded `ParsedUnifiedDiff.tryParse` with single-pass early-exit pre-filtering and virtualized `ListView.builder` `_UnifiedDiffView` (zero 250-line truncation, single-line horizontal-scroll rows), O(1) 256-char streaming argument preview, and virtualized `_LargePlainTextView` for `> 32 KB` outputs.
  - Virtualized `CodeFullscreenSheet` (40-line chunks), `EngineLogsSheet`, `ModelPickerSheet`, `ConversationOutlineSheet`, and `CustomProviderSheet`; bounded `ComposerBar` image isolate encoding concurrency to 2 with redacted error SnackBars.

## v2.6.0 — Schema-2 Layered `r17` Runtime (-55.5% Delta Upgrades), Fused Native SHA-256 Extractor, Unified Diffs, Outline, Real File Export & Loopback SSH E2E

> **Verified Release APK Size**: **`12.54 MB`** (`13,153,581 B`, **`-94.4%`** vs upstream `222.71 MB`; `libfeather_extract.so` **`57.8 KB`** APK-compressed `59,145 B` / `101.8 KB` raw `104,240 B`, 16 KB ELF aligned; `assets/dexopt/baseline.prof` embedded; exact 6 minimal Play-Protect-clean permissions) · **1,328 automated tests passed, 0 failures, 0 analyzer issues** (`real_host_jni=True`, `controller_tests=True`, C ASan+UBSan+LSan **19/19 PASS**, Flutter **120/120 PASS**, Kotlin JUnit + Host-JNI **100/100 PASS**, `dsh_client` **296/296 PASS**, `dartssh2` **746/746 PASS**, Node runtime **47/47 PASS**).

### Schema-2 Layered Runtime (`runtime-arm64-v8a-r17`) & Delta Engine Upgrades (`feather/android/`, `runtime/`)
- **Two-Layer Zstandard Runtime (`runtime-arm64-v8a-r17`, `r17-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-8ae721a2da9f`)**:
  - Split the on-demand rootfs into `base-arm64-v8a.tar.zst` (`93,982,537 B` / `89.63 MiB`, Ubuntu 24.04 + Node.js `24.22.1` + system libs/certs) and `engine-arm64-v8a.tar.zst` (`76,823,823 B` / `73.26 MiB`, `/opt/dsh` + `/opt/dsh-go` + `/usr/local/bin/dsh`), both packed with `zstd -19 --long=23` (`8 MiB` window, `< 16 MiB` mobile RAM) and safely pruned by `930` non-runtime files (`15.99 MB` uncompressed) with 100% byte-identical parity on all `23,638` regular files and `1,681` symlinks.
  - **Fresh install**: `170,806,360 B` (`162.89 MiB`, `~163 MB`) — **`-1.84 MiB` smaller** than `r16` (`164.73 MiB`).
  - **Future engine-only delta upgrades**: `76,823,823 B` (`73.26 MiB`, `~73 MB`) — **`55.5%` smaller (`91.47 MiB` saved per upgrade)** and **`2.14×` faster extraction** (`1.487s` vs `3.186s` `r16` monolithic).
- **Zero-Flash-Overhead Delta Upgrades & Atomic Rollback (`FeatherManifest.kt`, `FeatherRuntimeDownloader.kt`, `FeatherRuntimeController.kt`)**:
  - Extended `FeatherManifest` with `RuntimeArchive.role`, `totalBytes`, `baseArchive`, `engineArchive`, and `isLayered` supporting both canonical Schema-2 `layers: { base, engine }` and `archives: [...]` while preserving 100% Schema-1 backwards compatibility.
  - Added `canUseDeltaEngineUpgrade` + `applyEngineSwap` in `FeatherRuntimeDownloader`: when installed `rootfs.base.sha256` matches `manifest.baseArchive.sha256` and `rootfs` is healthy, skips downloading the `89.63 MiB` base layer completely (with zero persistent archive waste on flash), stages & validates `/opt/dsh`, `/opt/dsh-go`, and `/usr/local/bin/dsh`, swaps atomically with `.old` backups and full reverse-order rollback (including symlinks, `manifest.json`, `rootfs.base.sha256`, `rootfs.version`), and falls back cleanly to a full layered install on swap failure.
  - Swept stale `rootfs-`/`base-`/`engine-` `.part`/`.part.state` temp files, persisted `<runtimeDir>/extract-stats.json` (`lastExtractMs`, `lastExtractBytes`, `lastExtractEntries`, `runtimeSchemaVersion`, `baseLayerCached`), and surfaced all 13 diagnostic keys + `nativeLoadError` via `FeatherRuntimeController.diagnostics()` alongside a clean pure-JVM controller test seam.

### Fused Single-Pass Native C/JNI FIPS 180-4 SHA-256 Extractor (`feather/android/app/src/main/cpp/`, `NativeExtractor.kt`)
- **Single-Pass Streaming SHA-256 + Monotonic Telemetry (`feather_extract.{h,c}`, `feather_extract_jni.c`, `NativeExtractor.kt`)**:
  - Embedded a zero-dependency FIPS 180-4 SHA-256 engine directly in `feather_extract.c` hashing every raw byte read from `archive_path` as it streams into `ZSTD_DStream` (zero extra flash I/O), with upfront 64-hex validation, full-file EOF + writer-pool flush, constant-time digest comparison (`FEATHER_EXTRACT_ERR_CHECKSUM = -8`), and `CLOCK_MONOTONIC` elapsed timing (`elapsed_ms`, `computed_sha256[65]`).
  - Exposed `NativeExtractStats` & `NativeExtractor.extractZstdTarVerified(...)` (keeping `extractZstdTar(...)` 100% backwards-compatible) and optimized Schema-2 Layer-2 overlays (preserving `lib -> usr/lib` symlinks, avoiding unnecessary writer-pool serialization on first-touch files, and temporarily unlocking/restoring pre-existing `0555` parent dirs).
  - Verified with Android NDK `28.2.13676358` (`arm64-v8a`, `-O3 -flto`): **`57.8 KB` APK-compressed** (`59,145 B`; raw `101.8 KB` / `104,240 B` in signed release APK), 16 KB ELF aligned (`Align 0x4000`), `NEEDED = [libc.so]` only, single JNI export, and **19/19 PASS** under ARM64 & x86_64 Linux ASan+UBSan+LSan (0 warnings, 0 leaks).

### Dart State & Desktop-Class Power UX (`feather/lib/`)
- **State & Export Infrastructure (`runtime_contract.dart`, `sessions_state.dart`, `recent_models_state.dart`, `chat_state.dart`, `connection_state.dart`, `diagnostics_state.dart`, `transcript_export.dart`, `update_checker.dart`)**:
  - Pinned all 13 `runtime-arm64-v8a-r17` Schema-2 constants and bumped `kFeatherAppVersion = '2.6.0'`.
  - Added per-host persisted session pinning (`togglePin`, `pinnedIds`) and `SessionFilter { all, pinned, running }` with memoized top-pinned sorting in `SessionsController`.
  - Added `RecentModelsController` (`recentModelsProvider`, per-host LRU max 6 entries persisted under `feather.recent_models.v1.<hostId>`) wired into `ChatController.selectModel(...)`.
  - Added live connect-handshake `Stopwatch` RTT + coalesced 3s `ConnectionController.measureLatency()` (`lastLatencyMs`), 6 Schema-2/extraction telemetry fields + `lastExtractMiBPerSec` + `connectionLatencyMs` (`connectionProvider.exists`) in `DiagnosticsController`, and `SessionTranscriptStats` / `computeSessionStats` / `formatTranscriptJson` / `formatTranscriptCodeBlocks` in `transcript_export.dart`.
- **6 Desktop-Class Mobile Power UI Upgrades (`tool_card.dart`, `conversation_outline_sheet.dart`, `session_export_sheet.dart`, `sessions_drawer.dart`, `model_picker_sheet.dart`, `engine_host_sheet.dart`, `diagnostics_page.dart`, `chat_app_bar.dart`, `chat_page.dart`, `chat_message_list.dart`, `composer_bar.dart`, `slash_command_palette.dart`, `empty_chat_canvas.dart`, `settings_sections.dart`)**:
  - **Unified Diff `ToolCard`**: Auto-detects unified diffs in tool outputs & patch arguments, rendering tinted green `+` / red `-` lines, `@@` hunk headers, `+N / -M` badge pill, and `Raw`/`Diff` toggle while keeping dual `resultText`+`failureText` rendering intact.
  - **Conversation Outline (`/outline` & AppBar `Outline`)**: Lists every User turn (`Turn #N`, 2-line prompt preview, tool/reasoning/error badges) with safe jump-to-turn scrolling via `ChatMessageList`.
  - **Session Inspector & Real File Export (`/export` & AppBar `Export & Stats`)**: Displays live `SessionTranscriptStats`, saves real `.md` and `.json` files via `FilePicker.saveFile` (with graceful clipboard fallback), and provides 1-tap `Copy Markdown` / `Copy Code Blocks` / `Copy JSON` with inline `Copied` state.
  - **Sessions Pinning & Filters, Recent Models Strip & Live Telemetry**: Added `All`/`Pinned`/`Running` chips + `Pin`/`Unpin` to `SessionsDrawer`, 1-tap `Recent` model chips to `ModelPickerSheet`, live RTT pill + `Ping` button to `EngineHostControlSheet`, Schema-2 + `MiB/s` extractor throughput + RTT + `nativeLoadError` to `DiagnosticsPage`, and updated local engine size copy to `~163 MB` (`~73 MB` future engine updates).

### Real-Boundary SSH/JNI Testing & Schema-2 CI Contract Gates
- **Real Loopback SSH Tunnel E2E & `v2.6.0` Widget Suites (`e2e_ssh_and_multi_session_test.dart`, `v26_power_features_test.dart`)**:
  - Built an in-process pure-Dart loopback SSH-2.0 server (`diffie-hellman-group14-sha256`, dynamic P-256 host keys, `aes256-ctr`, `hmac-sha2-256`, `direct-tcpip` forwarding, `keepalive@openssh.com`) testing real `FeatherSshTunnel -> MockDshServer` live streaming chat, TOFU MITM host-key rejection & re-pinning, encrypted PEM passphrase wire isolation, and multi-session pinning/LRU/export E2E with 0 leaked sockets.
  - Added comprehensive `320×568 @ 1.3×` dark-mode widget tests covering all 6 `v2.6.0` UI features and real `FilePickerPlatform.saveFile`.
- **Android Controller, Delta Rollback & Host-JNI Tests (`FeatherRuntimeControllerTest.kt`, `NativeExtractorJniTest.kt`, `FeatherManifestTest.kt`, `FeatherRuntimeDownloaderTest.kt`, `FeatherRuntimeDownloaderRecoveryTest.kt`)**:
  - Added pure-JVM controller tests for `direct -> tawcroot -> proot` synchronous `EACCES` & pre-ready exit `126` fallback, `uninstall`/`installAndStart` `operationGen` race safety, and `diagnostics()` telemetry.
  - Expanded real host-Linux JNI tests for `extractZstdTarVerified` (SHA-256 match/mismatch/invalid-hex + Schema-2 two-layer overlay) and downloader tests for Schema-2 fresh install, delta engine-only upgrade (`baseDownloadCount == 0`), corrupt-engine preservation, and mid-swap rollback.
- **13-Constant Schema-2 Contract Gate (`tooling/build-feather.sh`, `.github/workflows/feather-ci.yml`, `feather/pubspec.yaml`)**:
  - Bumped `feather/pubspec.yaml` to `2.6.0+1` and upgraded both embedded contract audits to verify all 13 `r17` constants + `rootfsSizeBytes == baseSizeBytes + engineSizeBytes` in sync across Dart and Kotlin.

## v2.5.0 — Bulletproof Full-Stack Hardening, Real-Boundary Developer Testing (1,300 Tests) & Small-Screen / WCAG AA Polish

> **Verified Release APK Size**: **`12.49 MB`** (`13,094,445 B`, **`-94.4%`** vs upstream `222.71 MB`; `libfeather_extract.so` `55.2 KB` compressed / `97.4 KB` raw; `assets/dexopt/baseline.prof` embedded; exact 6 minimal Play-Protect-clean permissions) · **1,300 automated tests passed, 0 failures, 0 analyzer issues** (`real_host_jni=True`).

### Core Protocol & SSH Resilience (`packages/dsh_client`, `packages/dartssh2`)
- **Fixed HTTPS `Host: :80` Port Bug (`connection.dart`, `background_session_read.dart`, `dsbot_api.dart`)**: Extracted shared `applyHostHeader(..., scheme:)` defaulting omitted ports to `443` on `https` and `80` on `http`, fixing TLS reverse-proxy and `--trusted-host` rejections; added safe `request.done` error draining on all abort sites.
- **Hardened Multipart, WebSocket & SemVer Activation (`binary_response.dart`, `carrier.dart`, `mux.dart`, `session_activation.dart`, `session_api.dart`)**: Anchored multipart `name=` regex so `filename="..."` can never shadow `name=`; guarded synchronous `_socket.add` / `sub.cancel` throws; replaced hardcoded `0.2.2-alpha.2`/`0.2.2-rc.1` allowlist with full SemVer `>= 0.2.2-alpha.2` comparison; ensured `DshMux.reconnect()` with `autoReconnect: false` preserves fresh reconnect waiters and `_SessionWatch` retires epochs on disconnect even when `includeConnectionEvents == false`.
- **2× Faster SSH Dead-Link Detection (`ssh_keepalive.dart`, `ssh_client.dart`)**: Replaced overlapping `Timer.periodic` with generation-guarded post-completion one-shot timers so `interval == timeout` (`10s / 10s`, `maxMissed: 2`) detects dead sockets in `~20s` instead of `40s`; fixed `SSHClient._sendGlobalRequest` synchronous write failures to tear down transport cleanly.

### Android Runtime, Native C/JNI & Tar Parity (`feather/android/`)
- **Bulletproof Launch Fallback & Process Supervision (`FeatherRuntimeController.kt`, `FeatherLaunch.kt`, `FeatherDshProcess.kt`, `FeatherDshService.kt`, `WakeLockPolicy.kt`)**:
  - Extended `direct -> tawcroot -> proot` fallback to cover synchronous `prepareLaunch()` / `ProcessBuilder.start()` (`EACCES` / W^X / `writeDevView`) failures and guarded `recoverTawcrootNewNames()` against truncated/corrupt `tawcroot/intent` files.
  - Eliminated `stop()`/`start()` process-reaper races via `stopFinishedLatch`, per-root generation counters, active PID exclusion, and boundary-checked `/proc` matching; kept `FeatherDshService` foreground priority alive until `controller.stop()` completes; added 20-minute periodic WakeLock renewal for long turns.
  - Recorded redacted startup logs before launching non-blocking loopback ready probes (`System.nanoTime()` deadline, non-latching decoy URL handling) and moved redaction *before* 2,000-char line truncation.
- **Off-Main-Thread Fail-Closed Keystore & Mobile-Resilient Downloader (`FeatherRuntimePlugin.kt`, `FeatherSecureStore.kt`, `FeatherRuntimeDownloader.kt`, `FeatherManifest.kt`)**:
  - Dispatched `encryptSecret`/`decryptSecret` to a dedicated background `cryptoWorker` (eliminating 30–300 ms TEE/StrongBox UI stalls), removed silent plaintext fallback (`KeystoreException` -> `KEYSTORE_ERROR`), encrypted literal `enc:v1:` secrets cleanly, and gated `NetworkCallback` on `NET_CAPABILITY_INTERNET`.
  - Unconditionally swept stale `rootfs.old` on install/activation (eliminating ~780 MB flash leaks), added 5-attempt exponential-backoff mobile handoff retries to probe/single-stream/chunk paths, and hardened `deleteRecursivelySafely()` on `0300`/`0555`/`0000` dirs.
- **Native C Extractor & Kotlin `TarExtractor` Parity (`feather_extract.c`, `feather_extract_jni.c`, `NativeExtractor.kt`, `TarExtractor.kt`)**:
  - Fixed `delete_path_safely()` on `0555` read-only dirs (`fchmod(dfd, 0700)`), added `fchmod_mode_safe()` SUID/SGID `EPERM` fallback preserving execute bits, enforced strict PAX `size=` validation (`FEATHER_EXTRACT_ERR_TAR`), aligned JNI progress interval to `512 KiB`, and captured `NativeExtractor.loadError`.
  - Brought `TarExtractor.kt` to 100% parity with `feather_extract.c` (PAX `size` isolation, header checksums, safe octal/base-256 parsing, self-hardlink guard + `mode=0` exec inheritance, dir-over-symlink unlink, absolute-path rejection, `inFlightPaths` flush, raw-byte PAX length parsing).

### Dart State, Security & Lifecycle Hardening (`feather/lib/state/`, `feather/lib/runtime/`)
- **Fail-Closed Keystore Hydration & Atomicity (`hosts_state.dart`, `runtime_bridge.dart`)**: Preserved cold-start `secretsHydrated` tracking across concurrent `saveHost`/`removeHost`, pre-encrypted all remote hosts via `Future.wait` (propagating `PlatformException` directly instead of `ParallelWaitError`) *before* mutating `state`, removed `isEncrypted` short-circuit so literal `enc:v1:` secrets encrypt cleanly, fixed independent SSH secret preservation, and scrubbed `?token=` from Direct HTTP URLs on save.
- **SSH Passphrase Isolation & Graceful Tunnel Half-Close (`ssh_tunnel.dart`, `host_tester.dart`, `connection_state.dart`)**: Isolated encrypted PEM passphrases strictly to `SSHKeyPair.fromPem` (never transmitted to `onPasswordRequest`/`onUserInfoRequest`), replaced immediate TCP RST with graceful flush+close (falling back to `closePair()` on error), bound cancel hooks to `host_tester` & `ConnectionController` SSH opens, added explicit `_manuallyDisconnected` guard, and fixed reconnect backoff cap resets.
- **Turn, Cache, Telemetry & Updater Reliability (`chat_state.dart`, `chat_telemetry.dart`, `chat_model_pairing.dart`, `sessions_state.dart`, `settings_state.dart`, `diagnostics_state.dart`, `runtime_controller.dart`, `engine_hibernate.dart`, `drafts_state.dart`, `transcript_export.dart`, `update_checker.dart`, `main.dart`, `app.dart`)**:
  - Fixed Local→Remote mid-turn wake-lock leak and stopped remote turns from blocking local auto-hibernation; serialized blank-chat `sendMessage()` session creation; failed preserved `PendingUserMessage` cleanly across same-host reconnects (including all pre-prompt exits) and unified `retryLastFailedPrompt()` to preserve attachments without duplicate bubbles.
  - Bound `ChatTelemetry` usage strictly to the current turn (`ttftMs: null` on mid-stream join), made `canToggleDeepThinkFor` delegate to `computeDeepThinkToggleTarget != null`, split read vs mutation generations in `RuntimeController`/`SettingsController`/`DiagnosticsController`, cleared `chat_preview` on session delete/archive, scoped drafts by `hostId` with encoded-JSON 16 KB cap, expanded update checker to `?per_page=30`, added 2s cold-start `getStatus()` timeout, and flushed caches on `AppLifecycleState.paused`.

### Flutter UI Hardening, Power UX & WCAG AA Accessibility (`feather/lib/ui/`, `feather/lib/theme/`)
- **Critical Crash & Functional Fixes**: Eliminated `ArgumentError` `.clamp` crashes in `SlashCommandPalette`, `ChatMessageList._convergeScrollToMatch`, and modal sheets on short split-screen heights; fixed `FeatherSyntaxCache` fullscreen 21px zoom font pollution; locked `ComposerBar` during isolate image encoding with `Image.memory` `errorBuilder`, deferred `requestFocus`, Edit & Resend preservation on failure, and `activeSessionId` skill reload; fixed `HostEditorDialog` PEM Remote Launch Token toggle & tab-switch test cancellation; wrapped `launchUrl` & `saveHost`/`removeHost` in user-visible error handling; preserved `ThinkingBlock` expand state via `PageStorage` across settled transitions; preserved reading scroll position when prepending older history; surfaced `sessionsProvider.error` and runtime/connection errors.
- **UX Upgrades & WCAG AA / 320px Polish**: Added searchable `ModelPickerSheet`, editable `CustomProviderSheet`, line-wrap toggle on `CodeFullscreenSheet`, 1-tap `Copy` on `ThinkingBlock`, live-refreshable `EngineLogsSheet` with inline `Copied` & real errors, `1 of N` queue counters on `ApprovalBanner`/`QuestionBanner`, confirmation dialogs + `c.danger` styling for destructive actions, `Ctrl/Cmd+Enter` & `Escape` shortcuts, WCAG AA dark/light `inkMuted`/`onError`/radio contrast (`>= 4.83:1` across all 26 tested pairs), and zero-overflow verification at `320×568` + `300px` soft keyboard + `1.3×` text scale.

### Real-Boundary Developer Test Suites & CI Gate (`1,300` Automated Tests)
- **Host-Linux JNI CI Gate (`.github/workflows/feather-ci.yml`, `build.gradle.kts`, `NativeExtractorJniTest.kt`)**: Compiles host-Linux `libfeather_extract.so` and runs **6 real JVM ↔ JNI ↔ C extraction/progress/cancel/security/concurrency tests** enforced by `-Dfeather.requireHostJni=true`.
- **Real Child-Process & Edge-Case Kotlin Suites (`87/87` PASS)**: Added `FeatherDshProcessTest.kt` (real `/bin/sh` + loopback `ServerSocket`), `TarExtractorEdgeCasesTest.kt`, and `FeatherRuntimeDownloaderRecoveryTest.kt`; expanded C ASan+UBSan+LSan suite to **16/16 PASS**.
- **Real Loopback HTTP/WS E2E & Accessibility Flutter Suites (`108/108` PASS)**: Built `MockDshServer` + `e2e_live_dsh_test.dart` (5 full real-`DshClient` loopback HTTP+WebSocket E2E tests), `v25_state_and_security_test.dart`, `v25_ui_and_accessibility_test.dart` (26 `320×568`/keyboard/`1.3×`/dark-mode/regression widget tests), expanded `feather_theme_test.dart` WCAG AA assertions, `packages/dsh_client/test/v25_protocol_hardening_test.dart` (**296/296** PASS), and expanded `packages/dartssh2/test/src/ssh_keepalive_test.dart` (**746/746** PASS) + Node runtime tests (**47/47** PASS).

## v2.4.0 — Native C/JNI Zstd Extractor, `r16` Runtime, ART Baseline Profile, 120Hz Cadence & Desktop-Class Mobile Power UX

> **Verified Release APK Size**: **`12.42 MB`** (`13,021,909 B`, **`-94.4%`** vs upstream `222.71 MB`, **`-76 KB` smaller than `v2.3.0`** `12.49 MB` despite adding our `55.1 KB` native C/JNI Zstd+Tar extractor, ART Baseline Profile `baseline.prof`, and full desktop-class UX) · **1,168 automated tests passed, 0 failures**.

### Native ARM64 Zstandard Extractor & `runtime-arm64-v8a-r16` (`feather/android/app/src/main/cpp/`, `runtime/`)
- **Native C/JNI Streaming Zstandard + 6-Thread POSIX Tar Extractor (`libfeather_extract.so`, `NativeExtractor.kt`)**:
  - Built a C11/NDK streaming extractor linking only `libc.so` around Meta's official BSD-3-Clause decoder-only `zstddeclib.c` (`facebook/zstd` v1.5.7, zero encoder bloat): **`55.1 KB` APK-compressed (`56,404 B`, raw `97.1 KB` / `99,384 B`)**, 16 KB Android 15+ ELF aligned (`Align 0x4000`), single JNI export, and **0 warnings/errors** under `-Wall -Wextra -Werror`.
  - Streams `ZSTD_DStream` (`8 MiB` window, `< 16 MiB` RSS) straight into a zero-copy GNU/USTAR/PAX tar state machine with a 6-thread bounded `16 MiB` POSIX `O_NOFOLLOW` small-file writer pool (`<= 256 KiB`), 4 KiB sparse zero-hole skipping (`lseek` + `ftruncate`), full P0 security parity with `TarExtractor.kt` (Tar-Slip/NUL/symlink/hardlink escape rejection + `lstat`/`O_DIRECTORY|O_NOFOLLOW` deferred dir modes), throttled progress, and instant cancellation.
  - End-to-end real `r16` rootfs benchmark (`164.73 MiB` compressed → `805.91 MB`, **`31,602` real Ubuntu/Node/dsh entries**, 6 writer threads): **`2.819s` (`272.6 MiB/s`)**; `aarch64` 5k-file benchmark: **`209.3 MiB/s` (`44,745 files/s`)**; ASan + UBSan + LSan **15/15 PASS** (0 errors, 0 leaks).
- **`runtime-arm64-v8a-r16` Zstandard Runtime Release (`FeatherManifest.kt`, `FeatherRuntimeDownloader.kt`, `runtime_contract.dart`, `runtime/patches/`)**:
  - Published `runtime-arm64-v8a-r16` (`rootfs-arm64-v8a.tar.zst`, `172,733,699 B` / `164.73 MiB`, `zstd -19`, `8 MiB` window) bundling updated `boot-cache.mjs`, `direct/modules.mjs`, `direct/dns.mjs`, and 3 cherry-picked upstream `@earendil-works/pi-ai` SSE patches (`piai-responses-final-text.diff`, `piai-anthropic-split-crlf.diff`, `piai-partial-openai-usage.diff` + Node tests).
  - Measured `zstd -dc` at **`311.86 MB/s` median (`6.16×` faster** than `xz -dc` 1T and `4.80×` faster than `xz -dc -T0` 2T).
  - Added `.tar.zst` support to Schema 1 & 2 manifests and `FeatherRuntimeDownloader` native dispatch while keeping `.tar.xz` (`ParallelXZInputStream` + `TarExtractor`) and `.tar.gz` backwards-compatible.
- **ART Baseline Profile, Diagnostics Bridge & APK Shrink (`build.gradle.kts`, `proguard-rules.pro`, `baseline-prof.txt`, `FeatherRuntimeController.kt`, `FeatherRuntimePlugin.kt`, `pubspec.yaml`)**:
  - Wired CMake (`-DANDROID_STL=none`), R8 keep rules for `NativeExtractor`, and `androidx.profileinstaller:1.4.0` + `baseline-prof.txt` covering all 9 hot startup classes while preserving exact 6 minimal Play-Protect-clean permissions.
  - Added off-UI-thread `diagnostics` (7 runtime/storage metrics) and symlink-safe `clearCompileCache` on `METHOD_CHANNEL`.
  - Removed `image_picker` (image selection unified on `file_picker` `FileType.image`) and deleted the duplicate `273,900 B` `feather/assets/fonts/JetBrainsMono-Regular.ttf` (reusing `gpt_markdown`'s identical bundled font via `package: 'gpt_markdown'`).

### Flutter 120Hz Polish & Desktop-Class Mobile Power UX (`feather/lib/`)
- **Fullscreen Zoomable Code Viewer & Syntax Cache Telemetry (`code_fullscreen_sheet.dart`, `markdown_view.dart`, `main.dart`, `feather_theme.dart`)**:
  - Added Expand button on fenced code blocks opening `CodeFullscreenSheet` with language pill, line count, `A-`/`A+` zoom (`9–23px`), 1-tap Copy, pinned line-number gutter, and bidirectional scrolling.
  - Exposed public `FeatherSyntaxCache.{hits,misses,length,clear()}` telemetry + `highlightWithStyle` O(1) zoom span reuse, and pre-warmed `JetBrainsMono` glyph shaping post-first-frame in `main.dart`.
- **120Hz Adaptive Streaming, Global Cached Session Search, Prompt Templates & Live Diagnostics (`chat_state.dart`, `sessions_state.dart`, `sessions_drawer.dart`, `templates_state.dart`, `diagnostics_state.dart`, `diagnostics_page.dart`, `ssh_tunnel.dart`, `empty_chat_canvas.dart`, `composer_bar.dart`, `slash_command_palette.dart`, `chat_app_bar.dart`, `settings_sections.dart`)**:
  - Upgraded `computeChatCoalesceDelay` to **`16 ms / 32 ms / 120 ms`** for 120Hz butter-smooth streaming.
  - Added multi-session cached preview snippet indexing (`loadCachedPreviewSnippets`, `SessionsState.previewSnippets`, `snippetFor`) so `SessionsDrawer` searches conversation content and displays match-centered 1-line excerpts.
  - Added `TemplatesController` (5 curated built-in + persisted custom templates under `feather.templates.v1`), starter prompt chips on `EmptyChatCanvas`, and `PromptTemplatesSheet` editor/picker.
  - Added `DiagnosticsPage` + `DiagnosticsController` (`/perf` and Settings → About → Performance & Diagnostics) displaying native extractor status, Node 24 compile cache size + purge, LRU & syntax cache hit rate + purge, and SSH TOFU known-hosts list/remove/clear (`KnownSshHost`, `listKnownSshHosts`, `removeKnownSshHost`, `clearKnownSshHosts`).
  - Expanded `SlashCommandPalette` with `/templates`, `/perf`, `/export`, and `/logs`; added compact token count display (`1.2k tok`) to `ChatAppBar`.

### CI/CD, Tooling, Tests & Notices
- **Hardened `tooling/build-feather.sh` & `.github/workflows/feather-ci.yml`**:
  - Installed Android NDK (`28.2.13676358`, matching `flutter.ndkVersion`) + CMake `3.22.1` and added ASan+UBSan native C test execution in CI.
  - Tightened default `--max-apk-mb` to **`13.0`**, added `lib/arm64-v8a/libfeather_extract.so <= 150 KB` compressed audit, verified all 6 arm64 app helpers + `libapp.so` + `libflutter.so`, and enforced `v2.4.0` + 9-constant `r16` contract sync.
- **Test Suite & Notices**:
  - Updated `chat_and_ui_test.dart`, `v21_features_test.dart`, and `v23_features_and_perf_test.dart` for `v2.4.0`, `~165 MB` `r16` UI strings, and 120Hz coalescer thresholds; added comprehensive `feather/test/v24_power_and_perf_test.dart`.
  - Added Meta Zstandard (`facebook/zstd` v1.5.7) BSD-3-Clause attribution in `THIRD_PARTY_NOTICES.md` and updated `ASSETS.md`, `README.md`, `README.en.md`, and `feather/README.md`.

## v2.3.0 — 11× Faster Transcript Engine, Segmented Downloads, Instant Cache, Security Hardening & 12.49 MB Footprint

> **Verified Release APK Size**: **`12.49 MB`** (`13,098,374 B`, **`-94.4%`** vs upstream `222.71 MB`, `-1.12 MB` vs `v2.2.0` `13.61 MB`) — `libsqlite3.so` stripped (`-845 KB`), pure vector adaptive launcher icon (`-103 KB`), unused `JetBrainsMono-Bold.ttf` removed, `--obfuscate --split-debug-info`, `localeFilters` (`en`, `zh`), V1 signing disabled (`minSdk 26`), and narrowed R8 rules.

### Core Protocol & Crypto (`packages/dsh_client`, `packages/dartssh2`)
- **11.1× Faster `ChatTranscript5000` Replay (`288.24 ms` → `25.96 ms` `append_items`; `471.28 ms` → `60.57 ms` `append_all`)**:
  - Added O(1) `_ConcatListView` live draft projection, per-channel/per-block `_Draft` caching, materialized `_DurableFold` dirty-only tool updates with O(1) `_metaSource` getter, O(1) incremental `_openTurnEvents` turn tracing with exact oracle `tailReuse` parity, O(1) `_titleSeq` & `todos` append updates, and empty `prependHistory` fast-path.
  - Added `WatchOptions.resumeFromSeq` for zero-flicker `isResync: true` LRU session catch-up and `ChatTranscript.clearPendingHostRequests()`.
- **Low-Latency Framing, JSON Offload & SSH Resilience**:
  - Lowered `carrier.dart` worker-isolate JSON threshold from 1 MiB → `96 KiB` with fused `Utf8Decoder.fuse(json.decoder)`, replaced `_socket.asyncMap` with sync-fast-path `_socket.listen`, made `_SessionWatch._onFrame` `FutureOr<void>`, added `DshMux.reconnect()` in-flight connect superseding, eliminated `asList()` `CastList` wrapping, and sped up `uuidV4()` / `Message.text` / `ToolChatItem.resultText`.
  - Fixed `SSHKeepAlive` silent dead-socket hang on Wi-Fi↔5G transitions (`keepAliveTimeout: 10s`, `maxMissedKeepAlives: 2`), and reused per-direction `GCMBlockCipher(AESEngine())` + zero-copy `consumeView` in `SSHTransport`.

### Android Native Runtime, Downloader, Extractor & Security (`feather/android/`, `runtime/`)
- **Dynamic-Chunk Segmented Downloader (`FeatherRuntimeDownloader.kt`)**: 4–6 parallel HTTP `Range` workers with `4 MiB` work-stealing chunks, lock-free `FileChannel.write`, atomic `.part.state` chunk bitset resume, pipelined in-order SHA-256 verification, SAS 401/403 URL re-resolve, instant socket cancellation, `https -> http` downgrade blocking, strict HTTP 206 `Content-Range` validation, and crash-safe `activateRootfs` rollback preserving `/root` & `/data/ws`.
- **Pipelined Multi-Core Extraction & Hardened Tar Security (`ParallelXZInputStream.kt`, `TarExtractor.kt`)**: Work-stealing XZ decoder pool (up to 6 cores on `>= 6 GiB` devices), 4-thread bounded producer-consumer writer pool (`Os.open(..., O_NOFOLLOW)` + `EINTR` retry + `Os.fchmod`), prefix-only symlink cache eviction (fixing 1,681-symlink cache thrash), and canonicalized `resolve()` blocking dot-segment / usr-merge symlink overwrites & hardlink escapes.
- **Faster Boot, Keystore Encryption & `NetworkCallback` (`FeatherSecureStore.kt`, `FeatherRuntimePlugin.kt`, `FeatherLaunch.kt`, `FeatherDshProcess.kt`, `FeatherRuntimeController.kt`, `runtime/direct/*.mjs`, `runtime/boot/boot-cache.mjs`)**:
  - Android Keystore AES-256-GCM secret encryption (`enc:v1:`), native `NetworkCallback` connectivity recovery events, cached `prepareDirect()` fingerprint, skipped `/proc` reap after clean stop, 6 GiB V8 TurboFan unlock, inline loopback ready probe, 30-minute WakeLock safety cap, expanded `FeatherLogRedactor`, Node 24 `module.flushCompileCache()` post-boot flush, immutable-root `O_NOFOLLOW` fast-path in `modules.mjs`, and deferred c-ares `Resolver` in `dns.mjs`.

### Flutter UI, Instant Caching & Daily-Driver Power UX (`feather/lib/`)
- **0ms Instant Session Switching, Frame-1 SWR Cache & 0ms Optimistic Echo**: In-memory LRU transcript cache + `resumeFromSeq`, persistent cold-start SWR previews for sessions & chat, instant optimistic `PendingUserMessage` bubbles with `requestId` reconciliation, parallel `Future.wait` attachment upload, and per-session persisted drafts (`draftsProvider`).
- **Dual-Sliver Rendering Isolation & O(1) Markdown Fast-Path**: Split `ChatMessageList` into settled `SliverList` (`findChildIndexCallback`) + isolated live-tail `SliverToBoxAdapter`, O(1) plain-inline-delta bypass in `FeatherMarkdownSplitter`, lazy per-language `re_highlight` registration, record-keyed `FeatherSyntaxCache` cleared on memory pressure, deferred `SelectionArea` during streaming, and `Isolate.run` base64 encoding for large images.
- **Power UX & Modular Decomposition**: Decomposed `ChatPage` and `SettingsPage` into clean scoped modules, deduplicated 3 engine log sheets, added `/` slash-command autocomplete palette, in-chat search & jump, Regenerate / Edit & Resend / Branch (`forkAt`), isolated live `TTFT · tok/s` telemetry pill, togglable subtle haptics, ETag/`304` + 6h TTL `updateCheckerProvider`, SSH TOFU host-key pinning, `HostTestCancelToken`, IME learning opt-out on secret fields, and tool-scoped "Allow Always" approvals.

### CI/CD & Tooling
- **Parallelized & Strict `feather-ci.yml` (`.github/workflows/feather-ci.yml`)**:
  - Split the monolithic workflow into **3 parallel verification/build jobs + gated `release` job** (`dart-verify`, `kotlin-verify`, `build-apk`, `release`), cutting end-to-end CI latency ~4× while triggering on `main`, SemVer tags (`v[0-9]+.[0-9]+.[0-9]+*`), PRs (including `tooling/build-feather.sh` and `.github/workflows/feather-ci.yml`), and `workflow_dispatch`.
  - `dart-verify`: caches `~/.pub-cache` and Flutter SDK, asserts `kFeatherAppVersion` matches `feather/pubspec.yaml` and `FeatherRuntimeRelease` matches `FeatherRuntimeDownloader.kt`, runs `flutter analyze` + `flutter test --reporter expanded` in `feather/`, and runs `dart analyze` + targeted non-companion/core `dart test` (including `feather_perf_and_resume_test.dart`) in `packages/dsh_client`.
  - `kotlin-verify`: caches Gradle and invokes `gradle :app:testDebugUnitTest -x :app:compileFlutterBuildDebug` directly via `setup-gradle`, skipping redundant Dart compilation for a 45–60s speedup.
  - `build-apk`: fetches the 5 tiny arm64 helpers from a compact release archive on cache miss with **unconditional SHA-256 verification of all 5 `.so` binaries**, validates all 4 signing secrets on release runs (rejecting partial or debug-signed releases), runs `tooling/build-feather.sh --strict --skip-analyze --skip-tests --max-apk-mb 14.0`, writes an APK size breakdown table to `$GITHUB_STEP_SUMMARY`, and uploads artifacts via pinned `actions/upload-artifact` (`v7.0.2`).
  - `release`: gated on `needs: [dart-verify, kotlin-verify, build-apk]`, verifies `github.ref_name == "v${pub_ver}"` and `SHA256SUMS.txt` before publishing the clean SemVer GitHub Release.
- **Gated Legacy & Upstream CI Workflows (`.github/workflows/ci.yml`, `.github/workflows/fork-android-apk.yml`)**:
  - Added `github.repository == 'ccch1mneyyy/dsh-Go'` guards across all jobs in `.github/workflows/ci.yml` (including `ci-ok`) so fork pushes do not trigger 20+ failing upstream jobs.
  - Restricted legacy v1 `.github/workflows/fork-android-apk.yml` to manual `workflow_dispatch` only; `.github/workflows/feather-ci.yml` is now the active APK CI & release workflow.
- **Hardened & Parallel Local Builder (`tooling/build-feather.sh`)**:
  - Fixed `--out` (and value flags) missing-argument handling under `set -u`; added `--skip-pub-get`, `--strict` (hard-fails if `aapt2`/`apksigner`/Gradle is missing), `--max-apk-mb <N>` (default `14.5`), and `--summary-md <path>`.
  - Runs `flutter analyze && flutter test` in parallel with `./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug`.
  - Passes `--obfuscate --split-debug-info=...` for smaller release APKs, verifies both `uses-permission:` and `uses-permission-sdk-23:` against the exact 6 minimal permissions, verifies `kFeatherAppVersion` and `FeatherRuntimeRelease` Dart/Kotlin sync, asserts `libsqlite3.so` is not bundled and `assets/runtime/` has 0 entries, and documents both `bash runtime/build-runtime.sh arm64-v8a` and `python3 -I runtime/tawcroot/build.py` in helper error output.

### Repo Hygiene & Documentation
- Added `android/build/` to `feather/.gitignore`.
- Updated `README.md`, `README.en.md`, `feather/README.md`, `ASSETS.md`, `AGENTS.md`, `CONTRIBUTING.md`, `CONTRIBUTING.en.md`, `SECURITY.md`, `SECURITY.en.md`, and `THIRD_PARTY_NOTICES.md` for `v2.3.0`: fixed stale upstream issue/security links to `mjyoke1111/dsh-Go`, added complete PRoot + Tawcroot build commands, documented `feather/` icons while removing deleted Milestone 3 ONNX speech models from `ASSETS.md`, documented `feather/` tooling & CI in `AGENTS.md`, and aligned `THIRD_PARTY_NOTICES.md` with `feather/pubspec.yaml` and AGPL-3.0 brand art licensing.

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
