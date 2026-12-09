# 参与贡献

[English](CONTRIBUTING.en.md) · [项目官网](https://mjyoke1111.github.io/dsh-Go/) · [项目首页](README.md) · [安全政策](SECURITY.md)

感谢关注 **DSH Feather**（`mjyoke1111/dsh-Go`）。本仓库是围绕 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) 独立维护的 **AGPL-3.0** 极简跨平台衍生项目（Android / Linux / macOS / Windows / iOS），主工程位于 `feather/`，官方静态站位于 `site/feather/`。

> [!NOTE]
> 所有针对 DSH Feather 的 Issue 与改动均在本仓库（`mjyoke1111/dsh-Go`）内讨论与维护，请勿将本 Fork 的改动向 `ccch1mneyyy/dsh-Go` 提交外部 PR。同时请勿修改根目录 `LICENSE` 或继承自上游的非 AGPL 目录 `site/home/`。

## 反馈问题与提出建议

- **提交 Bug 或功能建议**：请使用仓库的 [Issue 模板](https://github.com/mjyoke1111/dsh-Go/issues/new/choose)，写明 DSH Feather 版本（如 `3.1.0`）、平台与系统版本（Android / Linux / macOS / Windows / iOS）、连接方式（`Local Engine`、`SSH Tunnel` 或 `Direct HTTP`）以及最小复现步骤。
- **报告安全漏洞**：请勿在公开 Issue 中披露漏洞细节、凭据或私钥，请通过 [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories/new) 私密报告（见 [SECURITY.md](SECURITY.md)）。
- **较大改动先行讨论**：涉及协议、权限边界、原生 C11 加密（`feather_crypto.{h,c}`）、Schema-2 运行时契约或数据存储格式的变更，请先开 Issue 说明问题与方案再实现。

## 开发环境

按 [README.md](README.md#从源码构建-feather) 准备工具链（Linux x86_64 推荐）：

- **Flutter / Dart**：Flutter `3.47.7+`、Dart `^3.13.0`（与 [`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml) 保持一致）。
- **Android / NDK**：JDK 17、Gradle `9.3.1`、Android SDK 36、NDK `28.2.13676358`、CMake `3.22.1`。
- **Linux 桌面与原生 C11 测试**：`gcc` / `clang`、`cmake`、`ninja-build`、`pkg-config`、`libgtk-3-dev`、`liblzma-dev`、`libsecret-1-dev`、`libjsoncpp-dev`、`xvfb`。
- **Node.js & Python**：Node `24+`（用于运行 `site/feather/` 与 `runtime/tests/` 测试）、Python `3.11+` + PyYAML（用于 `tooling/check_repo_health.py` 等工具链审计）。
- 普通开发与测试不需要发布用持久化 Keystore（`feather/android/key.properties` 已被 `.gitignore` 忽略，切勿提交）。

## 改动原则

- **保持精简与权限边界**：严守 [`feather/android/app/src/main/AndroidManifest.xml`](feather/android/app/src/main/AndroidManifest.xml) 的 6 项最小权限边界与 `tools:node="remove"` 防护，不引入冗余权限或重型原生依赖。
- **契约与健康门禁同步**：若修改 `feather/pubspec.yaml` 版本号或 `feather/lib/core/runtime_contract.dart` 中的运行时常量，必须同步更新 `feather/lib/state/update_checker.dart` 与 `feather/android/.../FeatherRuntimeDownloader.kt`（13 项 Schema-2 常量、GitHub YAML、相对文档链接与 6 权限清单均由 `tooling/check_repo_health.py` 自动校验）。
- **原生加密与许可合规**：改动 `feather/android/app/src/main/cpp/feather_crypto.{h,c}` 时须在嵌入与独立（`FEATHER_CRYPTO_STANDALONE=1`）双模式下通过 `-Wall -Wextra -Werror` 与 ASan + UBSan + LSan；保持 `feather/assets/fonts/OFL.txt` 在 Flutter `LicenseRegistry` 中完整登记。
- **品牌与官网边界**：所有原创 AGPL-3.0 品牌素材与静态官网统一维护于 `docs/brand/` 与 `site/feather/`，切勿修改或发布继承自上游的 `site/home/`。
- **测试覆盖**：行为变更与 Bug 修复必须附带可复现的自动化测试；UI 改动需在 `320×568` 小屏、`1.3×` 字号、`>=900px` 桌面分栏与暗/浅双主题下验证零溢出与 WCAG AA 对比度。
- **双语同步与署名合规**：修改面向用户的文档时同步更新中英双版（`README.md` / `README.en.md`、`CONTRIBUTING`、`SECURITY`）；引入第三方代码或素材时必须核对与 AGPL-3.0 的兼容性并在 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [ASSETS.md](ASSETS.md) 中完整署名。

## 验证命令

以下命令从仓库根目录运行；请按改动范围执行对应套件，并在 PR / 报告中如实记录结果：

### 1. DSH Feather v3 主工程（`feather/`）与全仓库健康检查

```bash
# 全仓库健康门禁（Schema-2 契约、GitHub YAML、相对文档链接、6 权限清单、AGPL-3.0 LICENSE、Pages & site/feather）
python3 -m unittest tooling/test_check_repo_health.py
python3 tooling/check_repo_health.py

# 编译独立 libfeather_crypto.so 供 Dart FFI 实时硬件加密测试
gcc -std=c11 -O3 -shared -fPIC -DFEATHER_CRYPTO_STANDALONE=1 \
  -Wall -Wextra -Werror -fvisibility=hidden \
  feather/android/app/src/main/cpp/feather_crypto.c -o /tmp/libfeather_crypto.so

# Dart 静态分析 + 单元测试 / Widget 测试 / 真实回环 HTTP+WS & SSH-2.0 E2E（开启实时 C11/FFI）
(cd feather && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so flutter pub get && flutter analyze && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so flutter test --reporter expanded)

# 原生 C11 加密（嵌入 + 独立双模式）与 Zstandard + Fused SHA-256 提取器测试（ASan + UBSan + LSan）
(cd feather/android/app/src/main/cpp && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 \
    -c zstddeclib.c -o /tmp/zstddeclib.o && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 -Wall -Wextra -Werror \
    feather_extract.c feather_extract_test.c /tmp/zstddeclib.o -lpthread -o /tmp/feather_extract_test && \
  ASAN_OPTIONS=detect_leaks=1 /tmp/feather_extract_test && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 -DFEATHER_CRYPTO_TEST_HOOKS \
    -Wall -Wextra -Werror feather_extract.c feather_crypto.c feather_crypto_test.c /tmp/zstddeclib.o \
    -lpthread -o /tmp/feather_crypto_test_emb && \
  ASAN_OPTIONS=detect_leaks=1 /tmp/feather_crypto_test_emb && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -DFEATHER_CRYPTO_STANDALONE=1 -DFEATHER_CRYPTO_TEST_HOOKS -Wall -Wextra -Werror \
    feather_crypto.c feather_crypto_test.c -o /tmp/feather_crypto_test_sa && \
  ASAN_OPTIONS=detect_leaks=1 /tmp/feather_crypto_test_sa && \
  rm -f /tmp/zstddeclib.o /tmp/feather_extract_test /tmp/feather_crypto_test_emb /tmp/feather_crypto_test_sa)

# Android Kotlin JUnit 4 + 真实宿主机 Linux JNI (.so) 集成测试
(cd feather/android && ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true --no-daemon)

# 一键构建并审计 Android arm64 APK 与确定性 Linux x64 桌面归档
bash tooling/build-feather.sh --strict --out dist/
(cd feather && flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux)
bash tooling/package-linux.sh --out dist-linux
```

### 2. 共享通信包、官网与运行时脚本

```bash
(cd packages/dsh_client && dart pub get && dart analyze && dart test)
(cd packages/dartssh2 && dart pub get && dart analyze && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so dart test)
node site/feather/scripts/check-site.mjs && node --test site/feather/tests/site.test.mjs
node --test runtime/tests/boot-cache.test.mjs runtime/tests/direct-dns-addrconfig.test.mjs runtime/tests/direct/*.test.mjs
```

### 3. CI/CD 工作流说明

- **核心多平台 CI 与 SemVer 发布**：[`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml) 并行执行 `dart-verify`（含实时 `libfeather_crypto.so` FFI 测试）、`node-runtime-verify`（含 `check_repo_health.py`、`site/feather` 与双模式 ASan/UBSan/LSan 加密测试）、`kotlin-verify`、`build-apk`、`build-linux`（调用 `tooling/package-linux.sh`）、`build-macos`、`build-windows`、`build-ios-unsigned`，并在标签发布时合并产出统一多平台资产与 `SHA256SUMS.txt`。
- **官网校验与部署**：[`.github/workflows/pages.yml`](.github/workflows/pages.yml) 在 PR 阶段执行只读静态校验，并在启用 GitHub Actions 时于合入 `main` 或新版本发布后自动部署 `site/feather/public` 至 [GitHub Pages](https://mjyoke1111.github.io/dsh-Go/)；当仓库/账号禁用 Actions 时，构建通过本地/Linux 脚本（`tooling/build-feather.sh --strict`、`tooling/package-linux.sh`）执行，官网通过 `gh-pages` 分支根目录直接发布（步骤见 [site/feather/README.md](site/feather/README.md)）。
- **自动化依赖更新**：[`.github/dependabot.yml`](.github/dependabot.yml) 每周检查 GitHub Actions 与 `feather` / `packages/dsh_client` / `packages/dartssh2` 依赖安全更新。
- 继承自上游的 `app/`（v1 参考工程）及相关工作流（如 `ci.yml`、`ios-*`、`ohos-*`、`runtime.yml` 等）均已门控为仅在上游仓库 `ccch1mneyyy/dsh-Go` 运行。

## 提交检查清单

1. 确认 `git diff` 中不含任何密钥、真实 Token、`key.properties`、`*.jks`、真实聊天记录或构建缓存。
2. 遵循 [行为准则](CODE_OF_CONDUCT.md)，围绕事实、证据与实现展开讨论；使用 AI 辅助编写的代码需由提交者亲自审阅、验证并承担维护责任。
