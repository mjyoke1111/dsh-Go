# 参与贡献

[English](CONTRIBUTING.en.md) · [项目首页](README.md) · [安全政策](SECURITY.md)

感谢关注 **DSH Feather**（`mjyoke1111/dsh-Go`）。本仓库是围绕 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) 独立维护的 **AGPL-3.0** 轻量移动端衍生项目，主工程位于 `feather/`。

> [!NOTE]
> 所有针对 DSH Feather 的 Issue 与改动均在本仓库（`mjyoke1111/dsh-Go`）内讨论与维护，请勿将本 Fork 的改动向 `ccch1mneyyy/dsh-Go` 提交外部 PR。

## 反馈问题与提出建议

- **提交 Bug 或功能建议**：请使用仓库的 [Issue 模板](https://github.com/mjyoke1111/dsh-Go/issues/new/choose)，写明 DSH Feather 版本、Android 版本与 ABI、连接方式（`Local Engine`、`SSH Tunnel` 或 `Direct HTTP`）以及最小复现步骤。
- **报告安全漏洞**：请勿在公开 Issue 中披露漏洞细节、凭据或私钥，请通过 [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories/new) 私密报告（见 [SECURITY.md](SECURITY.md)）。
- **较大改动先行讨论**：涉及协议、权限边界、Schema-2 运行时契约或数据存储格式的变更，请先开 Issue 说明问题与方案再实现。

## 开发环境

按 [README.md](README.md#从源码构建-feather) 准备工具链（Linux x86_64 推荐）：

- **Flutter / Dart**：Flutter `3.47.7+`、Dart `^3.13.0`（与 `.github/workflows/feather-ci.yml` 保持一致）。
- **Android / NDK**：JDK 17、Gradle `9.3.1`、Android SDK 36、NDK `28.2.13676358`、CMake `3.22.1`。
- **Node.js**：Node `22+`（用于运行 `runtime/tests/*.test.mjs`）。
- 普通开发与测试不需要发布用持久化 Keystore（`feather/android/key.properties` 已被 `.gitignore` 忽略，切勿提交）。

## 改动原则

- **保持精简与权限边界**：严守 `feather/android/app/src/main/AndroidManifest.xml` 的 6 项最小权限边界，不引入冗余权限或重型原生依赖。
- **契约同步**：若修改 `feather/pubspec.yaml` 版本号或 `feather/lib/core/runtime_contract.dart` 中的运行时常量，必须同步更新 `feather/lib/state/update_checker.dart` 与 `feather/android/.../FeatherRuntimeDownloader.kt`（13 项 Schema-2 常量由 CI 与 `tooling/build-feather.sh` 自动门禁校验）。
- **测试覆盖**：行为变更与 Bug 修复必须附带可复现的自动化测试；UI 改动需在 `320×568` 小屏、`1.3×` 字号与暗/浅双主题下验证零溢出与 WCAG AA 对比度。
- **双语同步与署名合规**：修改面向用户的文档时同步更新中英双版（`README.md` / `README.en.md`、`CONTRIBUTING`、`SECURITY`）；引入第三方代码或素材时必须核对与 AGPL-3.0 的兼容性并在 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 中完整署名。

## 验证命令

以下命令从仓库根目录运行；请按改动范围执行对应套件，并在 PR / 报告中如实记录结果：

### 1. DSH Feather v2 主工程（`feather/`）

```bash
# Dart 静态分析 + 单元测试 / Widget 测试 / 真实回环 HTTP+WS & SSH-2.0 E2E
(cd feather && flutter pub get && flutter analyze && flutter test --reporter expanded)

# 原生 C Zstandard + Fused SHA-256 提取器测试（ASan + UBSan）
(cd feather/android/app/src/main/cpp && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 \
    -c zstddeclib.c -o /tmp/zstddeclib.o && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 -Wall -Wextra -Werror \
    feather_extract.c feather_extract_test.c /tmp/zstddeclib.o -lpthread -o /tmp/feather_extract_test && \
  /tmp/feather_extract_test && rm -f /tmp/zstddeclib.o /tmp/feather_extract_test)

# Android Kotlin JUnit 4 + 真实宿主机 Linux JNI (.so) 集成测试
(cd feather/android && ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true --no-daemon)

# 一键全量契约核验、并行单测、混淆剥离 APK 构建与 6 权限/体积严格审计
bash tooling/build-feather.sh --strict --out dist/
```

### 2. 共享通信包与运行时脚本

```bash
(cd packages/dsh_client && dart pub get && dart analyze && dart test)
(cd packages/dartssh2 && dart pub get && dart analyze && dart test)
node --test runtime/tests/*.test.mjs
```

### 3. CI 工作流说明

- DSH Feather v2 的活跃 CI / 发布工作流为 [`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml)（并行执行 `dart-verify`、`kotlin-verify`、`build-apk` 及 SemVer 标签 `release`）。
- 继承自上游的 `app/`（v1 参考工程）及相关工作流（如 `ci.yml`、`ios-*`、`ohos-*`、`runtime.yml` 等）均已门控为仅在上游仓库 `ccch1mneyyy/dsh-Go` 运行。

## 提交检查清单

1. 确认 `git diff` 中不含任何密钥、真实 Token、`key.properties`、`*.jks`、真实聊天记录或构建缓存。
2. 遵循 [行为准则](CODE_OF_CONDUCT.md)，围绕事实、证据与实现展开讨论；使用 AI 辅助编写的代码需由提交者亲自审阅、验证并承担维护责任。
