# DSH Feather (`feather/`)

Clean-slate, multi-platform, high-speed native client for [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) targeting **Android, Linux, macOS, Windows, and iOS**, built on `packages/dsh_client` and hardware-accelerated `packages/dartssh2`.

## Architecture & Performance Engineering (`v3.0.0`)

DSH Feather `v3.0.0` achieves **`12.00 MB`** signed Android APK size (`12,582,425 B`, **`-94.6%`** vs upstream `222.71 MB` and `-632 KB` lighter than `v2.7.0`), ships a **`13.64 MB`** relocatable Linux x86_64 desktop bundle (`14,306,484 B`) alongside full macOS/Windows/iOS runners, accelerates SSH AES-128-GCM by **`1,266×–1,279×` vs PointyCastle** (`984.5–1,090.8 MB/s` end-to-end Dart FFI on x86_64 AES-NI; **`2,299.0 MB/s`** native ARM64 AES-128-GCM), unpacks on-demand **Schema-2 layered `r17` Zstandard runtimes** via our 16 KB-aligned C11/JNI library (`libfeather_extract.so`, `73.3 KB` compressed), passes **1,467 / 1,467 automated real-boundary tests (`0` failures, `0` strict analyzer issues)**, and preserves **6 minimal Play-Protect-clean Android permissions**.

### 1. >1,200× Native C11/FFI SSH Crypto & Low-Memory `dsh_client`
- **Zero-Dependency C11 Hardware Crypto (`android/app/src/main/cpp/feather_crypto.{h,c}`, `packages/dartssh2/lib/src/utils/native_crypto*.dart`)**: Exports 14 `FEATHER_CRYPTO_API` symbols (`feather_crypto_caps`, `feather_buf_{alloc,free,wipe_free}`, `feather_aes_gcm_{key_init,encrypt_ctx,decrypt_ctx,encrypt,decrypt}`, `feather_chacha20_poly1305_{encrypt,decrypt,decrypt_len}`, `feather_aes_ctr_crypt`, `feather_hmac_sha256`), embedded into Android's `libfeather_extract.so` and compiled standalone as `libfeather_crypto.{so,dll}` (`47 KB`) on Linux/Windows. Dispatches at runtime to ARMv8-A AES/PMULL/SHA2 and x86_64 AES-NI/PCLMULQDQ/SSSE3/AVX2/SHA via LTO-safe `__attribute__((target(...), noinline))`, bound via `dart:ffi` `isLeaf: true` + single-slab allocator + `NativeFinalizer` with automatic fallback to `50×` pure-Dart `FastAesGcmCipher`.
- **`packages/dsh_client` Core Upgrades (`worker_isolate.dart`, `transcript.dart`, `connection.dart`, `mux.dart`)**: Persistent lazy `DshDecoderWorker` isolate (`TransferableTypedData`), 64-element chunked copy-on-write `_DurableFold`, incremental resync append, `compactForTranscript` stream compaction, memoized `Message.isFinalAnswer`, reverse `_recomputeTitle()`, `maxConnectionsPerHost = 6` + loopback `Accept-Encoding: identity`, and zero-copy NDJSON decoding.

### 2. Multi-Platform Runtime, Fail-Closed Secrets & Adaptive Desktop UI
- **Cross-Platform Platform Layer (`lib/core/feather_platform.dart`, `lib/core/direct_http_endpoint.dart`, `lib/runtime/desktop_*.dart`, `ios/Runner/AppDelegate.swift`)**: `DesktopProcessRuntimeBridge` spawns and supervises host `dsh web` on Linux/macOS/Windows (with safe command quoting & Windows `taskkill /T /F`); `DesktopSecretStore` encrypts credentials fail-closed with AES-256-GCM keyfiles (POSIX `0600` + symlink checks); iOS encrypts via Apple CryptoKit + Keychain; shared `resolveDirectHttpEndpoint` validates Direct HTTP URLs uniformly across connection/test/save paths.
- **Adaptive Split-Pane, Quick Switcher & 2-Tier Markdown (`lib/ui/chat/chat_page.dart`, `quick_switcher_dialog.dart`, `markdown_view.dart`, `composer_bar.dart`, `chat_message_items.dart`)**: Width `>= 900px` renders a resizable, collapsible split-pane sidebar with `Ctrl/Cmd+K` Quick Switcher; `FeatherMarkdownFastPath` renders plain/inline prose directly with `Text.rich` while preserving an invariant `SelectionArea`; `_FlatSyntaxSpanRenderer` coalesces highlight spans; `ComposerBar` eliminates `Image.memory` cache leaks (`ResizeImage` + explicit eviction) and supports native IME/clipboard image paste via `contentInsertionConfiguration`; `AssistantTurn` avoids wasted rebuilds and string allocations.

### 3. APK Size Diet, Strict Resource Shrinking & Android Runtime (`r17`)
- **APK Diet (`android/app/src/main/res/raw/keep.xml`, `tooling/prune_flutter_assets.py`, `tooling/recompress_apk_zopfli.py`, `tooling/build-feather.sh`)**: Enables strict resource shrinking + `optimizedResourceShrinking`, strips 7 unused Latin Modern math OTF weights & unused `ink_sparkle.frag` while rewriting `AssetManifest.bin` + `FontManifest.json` cleanly, drops `META-INF/androidx/**` & `vcsInfo`, and applies Zopfli recompression (`advzip -z -4`, `-487.7 KB`) while keeping `resources.arsc` & `baseline.prof*` `ZIP_STORED` and re-verifying `zipalign` + `apksigner`.
- **Android Local Engine (`android/app/src/main/kotlin/.../runtime/`)**: Schema-2 layered `r17` downloader (`~163 MB` fresh, `~73 MB` / `-55.5%` future engine deltas + atomic `.old` rollback), ARMv8 HW SHA-256 + DirFD LRU + 6-thread POSIX `O_NOFOLLOW` extractor, `.dsh-clean-stop` fast cold boot, `NODE_COMPILE_CACHE`, and 6-permission `aapt2` gate.

## Quick Commands

```bash
# 1. Verify Dart/Kotlin contract & Python tooling
python3 tooling/check_feather_contract.py
python3 -m unittest tooling/test_build_apk_runtime.py tooling/test_check_apk_jni.py \
  tooling/test_recompress_apk_zopfli.py tooling/test_prune_flutter_assets.py \
  runtime/tests/test_direct_inventory.py

# 2. Build Android 5 arm64 helpers (~0.25 MB) + signed 12.00 MB APK with strict audits
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py
bash tooling/build-feather.sh --strict --out dist/

# 3. Build native Linux x86_64 release bundle (includes libfeather_crypto.so)
cd feather
flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux

# 4. Run strict Flutter analysis + unit/widget/E2E tests
flutter pub get && flutter analyze && flutter test

# 5. Run Android Kotlin JUnit + real host-Linux JNI tests
cd feather/android
./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true --no-daemon
```
