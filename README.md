<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="feather/assets/brand/dsh_feather.svg" width="88" height="88" alt="DSH Feather">
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  极致轻量、跨平台的原生客户端 — <b>Android 签名 APK 仅 <code>12.00 MB</code></b>（较上游缩减 <code>-94.6%</code>）+ <b>Linux x64 原生桌面包 <code>13.64 MB</code></b> + macOS / Windows / iOS 工程，<br>
  内置 <b>&gt;1,200× 硬件加速 C/FFI SSH 加密</b>（<code>984–1,091 MB/s</code> Dart FFI / <code>2,299 MB/s</code> ARM64）、严格 6 项最小权限与按需 <b>Schema-2 分层本机运行时</b>。
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Latest Release" src="https://img.shields.io/github/v/release/mjyoke1111/dsh-Go?style=flat-square&color=415FF2&labelColor=1F2937&label=Release"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="APK 12.00 MB" src="https://img.shields.io/badge/APK-12.00%20MB%20(-94.6%25)-2563EB?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Multi-Platform" src="https://img.shields.io/badge/Platform-Android%20%7C%20Linux%20%7C%20macOS%20%7C%20Win%20%7C%20iOS-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/%E6%9D%83%E9%99%90-6%20%E9%A1%B9%E6%9C%80%E5%B0%8F%E9%9B%86-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="AGPL-3.0" src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF%E8%AF%81-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

<p align="center">
  <a href="#为什么选择-dsh-feather-v3">核心特性</a> ·
  <a href="#多平台支持矩阵">多平台矩阵</a> ·
  <a href="#系统架构">系统架构</a> ·
  <a href="#下载与安装">下载与安装</a> ·
  <a href="#安全与-6-项最小权限审计">权限与安全</a> ·
  <a href="#从源码构建-feather">源码构建</a> ·
  <a href="#自动化验证矩阵">验证矩阵</a> ·
  <a href="#许可证与致谢">致谢</a>
</p>

> [!NOTE]
> **项目说明与上游署名（GNU AGPL-3.0）**：**DSH Feather**（`mjyoke1111/dsh-Go`）是基于上游 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)（原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)）构建的独立 **AGPL-3.0** 衍生项目，底层运行并连接开源的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)。
> 主工程 `feather/` 采用从零重写的轻量跨平台架构、独立包名 `io.github.mjyoke1111.dsh_feather` 与 100% 原创 AGPL-3.0 矢量标识，Android 端可与官方 DSH Go 并存安装且数据完全隔离。详见 [CREDITS.md](CREDITS.md)、[ASSETS.md](ASSETS.md)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [CHANGELOG.fork.md](CHANGELOG.fork.md)。

---

## 为什么选择 DSH Feather v3

| 维度 | 上游基线 (`app/`) | DSH Feather v3 (`feather/` `v3.0.0`) |
| --- | --- | --- |
| **Android Release APK 体积** | `222.71 MB` | **`12.00 MB`**（`12,582,425 B`，**`-94.6%`**；含 `73.3 KB` ARMv8 硬件加密 + SHA-256 + DirFD 原生库、Zopfli 压缩与 ART Baseline Profile） |
| **多平台覆盖** | Android 单平台 | **Android (`12.00 MB` APK) + Linux x64 (`13.64 MB` 原生包) + macOS / Windows / iOS 完整工程**（宽屏 `>=900px` 侧栏分栏 + `Ctrl/Cmd+K` 快速切换） |
| **Android 权限数量** | 含无障碍、悬浮窗、相机、语音、存储等 | **严格 6 项最小权限**（`tools:node="remove"` 阻断传递权限，Play Protect 友好） |
| **SSH 隧道硬件加密** | PointyCastle 纯 Dart（`0.8–0.9 MB/s`） | **原生 C11/FFI 硬件 AES-NI / ARMv8 Crypto 实测提速 `1,266×–1,279×`**（Dart FFI `984.5–1,090.8 MB/s`，ARM64 原生 `2,299.0 MB/s`）+ 纯 Dart `50×` 回退 |
| **本机 Linux / Node / DSH 运行时** | 全量打包进 APK | **Android 按需下载 Schema-2 分层 `r17`**（首次 `~163 MB`，增量升级仅 `~73 MB` / `-55.5%`）；**桌面端直连本机 `dsh web` 子进程** |
| **界面渲染与内存** | 拟物玻璃 + 桌宠 + 语音 | **官方 DeepSeek / DSH Desktop 极简平面**（两级原生 Markdown 快路径、零泄漏图片粘贴预览、虚拟化 Diff/代码查看器、WCAG AA + `320px` 零溢出） |
| **自动化验证** | 上游全量基线 | **`1,467 / 1,467` 实边界测试全通过**（`0` 失败、`0` 静态分析警告，含真实宿主机 JNI、SSH-2.0 E2E 与 Xvfb Linux 桌面启动冒烟） |

### 核心亮点

- **&gt;1,200× 硬件加速原生 C11/FFI SSH 加密引擎与低内存 `dsh_client`**
  - 零外部依赖的 C11 密码核心（[`feather_crypto.c`](feather/android/app/src/main/cpp/feather_crypto.c)，Android 端复用进 `libfeather_extract.so` 仅增 `~10 KB`，Linux/Windows 桌面端独立编译 `47 KB` `libfeather_crypto.{so,dll}`）通过 `dart:ffi` `isLeaf: true` + 单块缓冲池 + `NativeFinalizer` 零拷贝接入 `packages/dartssh2`，运行时动态分派 **ARMv8-A AES/PMULL/SHA2** 与 **x86_64 AES-NI/PCLMULQDQ/SSSE3/AVX2/SHA**，并在不支持硬件的平台上无缝回退至 `50×` 纯 Dart `FastAesGcmCipher`。
  - 实测吞吐：端到端 Dart FFI（x86_64 AES-NI）AES-128-GCM 达 **`984.5–1,090.8 MB/s`**（较 PointyCastle `0.8–0.9 MB/s` 提速 **`1,266×–1,279×`**，较纯 Dart `FastAesGcmCipher` 再提速 **`29.1×–33.4×`**）；ARM64 原生 C 核心 AES-128-GCM **`2,299.0 MB/s`**、AES-256-GCM **`1,890.4 MB/s`**、AES-128-CTR **`3,410.3 MB/s`**、HMAC-SHA256 **`1,377.5 MB/s`**。
  - `packages/dsh_client` 同步升级持久化 `DshDecoderWorker` 后台 Isolate（`TransferableTypedData` 零拷贝）、64 元素分块写时复制 `_DurableFold`、增量重同步追加、流式事件压缩、回环 `Accept-Encoding: identity` 与零拷贝 NDJSON 解析。
- **极致轻量的 `12.00 MB` Android APK 与按需 Schema-2 分层本机运行时（`r17`）**
  - 在新增全套硬件加密引擎与跨平台自适应布局的前提下，通过严格资源裁剪（`keep.xml`）、清理 7 个冗余拉丁现代数学 OTF 字体与未使用 `ink_sparkle.frag`（同步重编码 `AssetManifest.bin` 与 `FontManifest.json` 零悬空引用）、`META-INF` 剥离与 **Zopfli 重压缩**（保留 `resources.arsc` 与 `baseline.prof*` `ZIP_STORED` 对齐，节省 `487.7 KB`），将签名 APK 进一步压缩至 **`12.00 MB`**（较 `v2.7.0` 再降 `632 KB`，较上游缩减 **`-94.6%`**）。
  - Android 本机运行时保持一键按需拉取固定版本 **Schema-2 分层 [`runtime-arm64-v8a-r17`](https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r17)**（首次 `162.89 MiB` / `~163 MB`，后续引擎增量升级仅 **`73.26 MiB` / `-55.5%`** + `.old` 原子回滚）；`libfeather_extract.so`（`73.3 KB` 压缩体积，16 KB 对齐）继续提供单遍融合 **ARMv8 硬件 SHA-256 + DirFD LRU + 6 线程 POSIX `O_NOFOLLOW`** 解压。
- **真正的多平台支持与桌面级自适应生产力界面**
  - **桌面与移动双形态**：窄屏保留单手极简抽屉，宽度 `>= 900px` 自动展开可拖拽调宽 / 可折叠左侧会话分栏，内置 **`Ctrl/Cmd+K` 全局会话与命令快速切换器**、`Ctrl/Cmd+Enter` 发送与 `Esc` 中止。
  - **原生桌面运行时与凭据保护**：Linux / macOS / Windows 通过 `DesktopProcessRuntimeBridge` 自动检测并托管宿主机 `dsh web` 进程；凭据经 Fail-Closed **AES-256-GCM 密钥文件（POSIX `0600` 强校验）**加密存储；iOS 原生 `AppDelegate.swift` 通过 **Apple CryptoKit + Keychain** 保护凭据。
  - **两级原生 Markdown 快路径与内存优化**：纯文本/行内格式直接走原生 `Text.rich` 跳过重型 Markdown 解析器；平坦合并 `_FlatSyntaxSpanRenderer` 降低 span 对象数量；修复 `ComposerBar` 附件预览 `Image.memory` 内存泄漏（`ResizeImage` + 显式缓存驱逐）并支持系统剪贴板/输入法图片直接粘贴；集成虚拟化 Unified Diff、`/outline` 对话大纲、`/export` 真实 `.md`/`.json` 导出、`/perf` 帧耗时 p95 与脱敏报告一键复制。

---

## 多平台支持矩阵

| 平台 | 分发形态 | 本地引擎 | 凭据存储 | 硬件 SSH 加密 |
| --- | --- | --- | --- | --- |
| **Android (`arm64-v8a`, API 26+)** | [**签名 APK (`12.00 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | 按需 Schema-2 `r17`（无需 Root / Termux） | Android Keystore AES-256-GCM | ✅ `libfeather_extract.so`（ARMv8 Crypto） |
| **Linux (`x86_64` GTK3)** | [**原生 Tarball (`13.64 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | 宿主机 `dsh web` + 远程 SSH/HTTP | `0600` AES-256-GCM 密钥文件 | ✅ `libfeather_crypto.so`（AES-NI / AVX2） |
| **macOS / Windows** | 完整 `feather/{macos,windows}/` 源码工程 | 宿主机 `dsh web` + 远程 SSH/HTTP | `0600` / 用户目录 AES-256-GCM | ✅ Windows `feather_crypto.dll` / macOS 自动编译或 `50×` 回退 |
| **iOS** | 完整 `feather/ios/` 源码工程 | 远程 SSH Tunnel / Direct HTTP | iOS Keychain + Apple CryptoKit | ✅ `50×` 纯 Dart `FastAesGcmCipher` |

---

## 系统架构

```mermaid
flowchart LR
  UI["DSH Feather Flutter UI — Adaptive Split-Pane / Ctrl+K / 2-Tier Markdown / Virtualized Diff"] --> State["Riverpod State & SWR Cache — Keystore / CryptoKit / 0600 AES-GCM"]
  State --> Client["packages/dsh_client — Worker Isolate / Chunked CoW Fold / HTTP+WS Mux"]
  Client -->|"Direct HTTP/WS"| Remote["Remote dsh web Host"]
  Client -->|"Loopback Forward"| SSH["packages/dartssh2 — >1,200x Native C11/FFI Crypto / TOFU / TCP_NODELAY"]
  SSH --> Remote
  Client -->|"Desktop Subprocess"| DesktopEngine["Host dsh web — Linux / macOS / Windows"]
  Client -->|"Android 127.0.0.1 + Token"| Android["Android Runtime Plugin — 6 Permissions / FGS / WakeLock"]
  Android --> Extractor["libfeather_extract.so — 73.3 KB ARMv8 Crypto + HW SHA-256 + DirFD + Zstd"]
  Extractor -->|"On-Demand Schema-2 r17 — base 89.6 MiB + engine 73.3 MiB"| Engine["Local Ubuntu 24.04 + Node 24.22.1 + DSH — Direct / Tawcroot / PRoot"]
```

---

## 下载与安装

### Android（Android 8.0 / API 26+，`arm64-v8a`）
1. 前往 [**GitHub Latest Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest) 下载 `dsh-feather-v3.0.0-android-arm64.apk` 及 `SHA256SUMS.txt`。
2. （推荐）安装前校验完整性：
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   ```
3. 安装 APK：包名为 `io.github.mjyoke1111.dsh_feather`（应用名 **DSH Feather**），使用持久化 Release Keystore 签名，支持跨版本直接覆盖升级并与官方 DSH Go 并存。
4. 首次打开即可选择：
   - **远程主机模式**：填写 Direct HTTP Launch URL 或 SSH Tunnel 参数，点击 **Test Connection** 验证保存即用；
   - **本机引擎模式**：点击 **Install Local Engine (~163 MB)** 拉取并校验 Schema-2 分层 `runtime-arm64-v8a-r17`（后续引擎增量升级仅 `~73 MB`），再在 **Settings** 配置模型 API Key。

### Linux x86_64 桌面端
1. 从 [**GitHub Latest Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest) 下载 `dsh-feather-v3.0.0-linux-x64.tar.gz` 与 `SHA256SUMS.txt`。
2. 校验并解压运行（需系统已安装 GTK3 运行库）：
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   tar -xzf dsh-feather-v3.0.0-linux-x64.tar.gz
   ./dsh-feather-v3.0.0-linux-x64/dsh_feather
   ```
   包内已附带 `lib/libfeather_crypto.so`（自动启用 x86_64 AES-NI 硬件加速）、`io.github.mjyoke1111.dsh_feather.desktop` 与矢量图标 `dsh_feather.svg`。若本机已安装 `dsh` CLI，应用会自动检测并提供本地引擎启停，否则可直接通过 SSH Tunnel / Direct HTTP 连接远程主机。

---

## 安全与 6 项最小权限审计

DSH Feather 通过 [`AndroidManifest.xml`](feather/android/app/src/main/AndroidManifest.xml) 与 `tools:node="remove"` 阻断第三方插件传递权限，并在构建阶段以 `aapt2` 严格门禁校验最终产物：

| Android 权限 | 用途说明 |
| --- | --- |
| `INTERNET` | 连接远程 DSH 主机、SSH 隧道、模型 API 及按需拉取运行时包 |
| `ACCESS_NETWORK_STATE` | 监听 Wi-Fi / 蜂窝网络切换（`NetworkCallback`）并触发快速重连与下载续传 |
| `FOREGROUND_SERVICE` | 本机引擎运行与下载期间维持前台服务，避免后台被系统回收 |
| `FOREGROUND_SERVICE_SPECIAL_USE` | Android 14+ 合规声明本机本地开发引擎前台服务类型 |
| `POST_NOTIFICATIONS` | 展示本机引擎运行状态与可随时停止的前台通知 |
| `WAKE_LOCK` | 仅在活跃 Agent 轮次内按需持有 `PARTIAL_WAKE_LOCK`（带安全续期与自动释放） |

- **彻底移除的高风险权限**：无障碍服务（Accessibility）、悬浮窗（`SYSTEM_ALERT_WINDOW`）、录屏（MediaProjection）、位置、相机、麦克风、外部存储全盘读写（`MANAGE_EXTERNAL_STORAGE`）、安装未知应用（`REQUEST_INSTALL_PACKAGES`）及使用情况统计。
- **跨平台数据与传输安全**：Android 使用 Keystore **AES-256-GCM**（后台线程、失败关闭）；iOS 使用 **Apple CryptoKit + Keychain**；Linux/macOS/Windows 使用 Fail-Closed **AES-256-GCM 密钥文件（POSIX `0600` 与符号链接检查）**；SSH 连接启用 **TOFU 指纹钉扎**与 PEM 口令隔离；运行时包经 **单遍融合 SHA-256 + `O_NOFOLLOW`** 校验解压。漏洞报告请通过 [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories) 私密提交（见 [SECURITY.md](SECURITY.md)）。

---

## 从源码构建 (`feather/`)

面向 **Linux x86_64**（JDK 17、Flutter `3.47+`、Dart `^3.13.0`、Android SDK 36 与 NDK `28.2.13676358`）：

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

# 1. 可选：初始化仓库固定版本的 Flutter / JDK / Android 工具链
bash tooling/setup-toolchain.sh
source tooling/env.sh

# 2. 构建 Android 端 5 个 PRoot / Tawcroot arm64 辅助二进制（约 0.25 MB）
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# 3. 构建 Android 签名 APK（含契约校验、单测、字体裁剪、Zopfli 重压缩与严格 6 权限/体积门禁）
bash tooling/build-feather.sh --strict --out dist/

# 4. 构建桌面端原生发布包（Linux / macOS / Windows 对应宿主机执行）
cd feather
flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux
# flutter build macos --release --obfuscate --split-debug-info=build/symbols/macos
# flutter build windows --release --obfuscate --split-debug-info=build/symbols/windows
```

Android 构建产物输出至 `dist/dsh-feather-v<version>-android-arm64.apk` 与 `dist/SHA256SUMS.txt`。更多架构与性能工程说明见 [feather/README.md](feather/README.md)。

- 如需使用自有正式签名，请在本地创建 `feather/android/key.properties`（包含 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`，已被 `.gitignore` 忽略，**切勿提交**）；未配置时 release 构建自动回退为 debug 签名。

---

## 自动化验证矩阵

`v3.0.0` 发布前全量通过 **1,467 / 1,467** 项实边界自动化测试（`0` 失败、`0` 静态分析警告），另通过 Android APK 严格门禁与 Linux x64 Xvfb 桌面启动冒烟：

| 测试套件 | 结果 | 真实边界覆盖 |
| --- | ---: | --- |
| **原生 C 提取器（ASan + UBSan + LSan）** | **21 / 21 PASS** | ARMv8 硬件/软件 SHA-256 向量、DirFD LRU 零 FD 泄漏、Schema-2 覆写层、Tar-Slip/符号链接越界、Fuzz 与 5k 文件压测 |
| **原生 C 加密核心（ARM64 + x86_64 ASan/UBSan）** | **6 / 6 PASS** | 26 项 NIST AES-GCM 硬件/软件向量、ChaCha20-Poly1305、AES-CTR、RFC 4231 HMAC-SHA256、100 随机长度硬件↔软件逐位一致性与吞吐基准 |
| **Python 工具链契约、资源裁剪与 Zopfli 审计** | **33 / 33 PASS** | `check_feather_contract.py`（`v3.0.0` + 13 常量）、`prune_flutter_assets`（`AssetManifest.bin` 编解码）、`recompress_apk_zopfli`、`check_apk_jni` 与 `pins.json`（`android=241, ohos=278`） |
| **Node 运行时 (`runtime/tests/`)** | **51 / 51 PASS** | `boot-cache.mjs`、`direct-dns-addrconfig.mjs`、`direct/dns.mjs`、`direct/modules.mjs` 与 `direct/process-environment.mjs` |
| **`packages/dartssh2`（实时 FFI 硬件加速）** | **764 / 764 PASS** | **实时 `libfeather_crypto.so` FFI 实测 `984.5–1,090.8 MB/s`（`1,266×–1,279×` vs PointyCastle）**、纯 Dart parity、越界/短包防护、有界 `ChunkBuffer`、`SSHKeepAlive`（25 项上游跳过） |
| **`packages/dsh_client`（29 套件）** | **308 / 308 PASS** | 持久化 `DshDecoderWorker` Isolate、64 分块 CoW 折叠、增量重同步、流式压缩、HTTPS Host、Multipart、WebSocket 与 SemVer 激活 |
| **Flutter (`feather/`) 严格分析 + E2E + UI** | **178 / 178 PASS** | 桌面子进程/秘钥存储/自适应 `>=900px` 分栏/`Ctrl+K`、两级 Markdown 快路径、SSH-2.0 + HTTP/WS 实回环 E2E、崩溃边界、`320×568 @ 1.3×` 与 WCAG AA |
| **Android Kotlin JUnit + 真实宿主机 JNI** | **106 / 106 PASS** | 真实 JVM ↔ JNI ↔ `libfeather_extract.so`（`-Dfeather.requireHostJni=true`）、启动回退与竞态、Schema-2 逐层下载/回滚与真实 `/bin/sh` 进程监管 |

---

## 仓库目录

| 路径 | 说明 |
| --- | --- |
| [`feather/`](feather/) | **DSH Feather v3 主工程**：跨平台 Flutter 客户端（Android/Linux/macOS/Windows/iOS）、6 权限 Android 工程、C11 硬件加密与提取器 |
| [`packages/dsh_client/`](packages/dsh_client/) | DeepSeek Harness `dsh web` API 的纯 Dart 客户端、后台解码 Isolate 与高性能事件归约器 |
| [`packages/dartssh2/`](packages/dartssh2/) | 内置纯 Dart + C11/FFI 硬件加速 SSH-2.0 客户端与本地端口转发 |
| [`runtime/`](runtime/) | Android Linux 运行时构建脚本（Schema-2 分层 `r17`）、PRoot/Tawcroot 与引擎补丁 |
| [`tooling/`](tooling/) | 工具链初始化、`build-feather.sh` 构建、契约校验、资源裁剪、Zopfli 重压缩与产物审计脚本 |
| [`app/`](app/) | 继承自上游的传统完整版 Flutter 工程（作为 v1 参考保留） |
| [`packages/dsh_remote/`](packages/dsh_remote/) | DSHarness Remote 的 Dart 客户端（传统 v1 依赖） |
| [`sdk/plugin-kit/`](sdk/plugin-kit/) · [`examples/plugins/`](examples/plugins/) | 原生插件工具包与示例（MIT） |
| [`docs/`](docs/) | 架构文档与参考资料 |

---

## 免责声明

DSH Feather 是社区维护的非官方项目，**与 DeepSeek 官方无任何关联，也不代表 DeepSeek**。

- **第三方模型与计费**：模型请求直接发往你在设置中配置的 API 提供方（DeepSeek 或自定义路由），遵循对应服务条款并由你的账户计费。
- **Agent 工具执行风险**：本机或远程主机上的命令执行与文件修改具有真实影响，请保留默认审批提示并谨慎授权敏感操作。
- **无担保声明**：在适用法律允许范围内，本软件按“现状”提供，详见 [LICENSE](LICENSE) 第 15–17 条。

## 许可证与致谢

本项目源码遵循 **[GNU AGPL-3.0](LICENSE)**；`sdk/` 与 `examples/` 保持 **MIT**。所有非 AGPL 的上游品牌标识与吉祥物素材均已移除并替换为原创 AGPL-3.0 的 DSH Feather 矢量图标，详见 [ASSETS.md](ASSETS.md)。

- **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)**（原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)）：DSH Feather 的上游 GNU AGPL-3.0 代码库与运行时架构基础。
- **[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)**：DSH Feather 运行与连接的开源 Agent 引擎（*Inspired by DeepSeek Harness*）。
- **[ds-harness-remote](https://github.com/liguobao/ds-harness-remote)**（MIT）：远程主机连接协议与参考实现。
- **[facebook/zstd](https://github.com/facebook/zstd)**（BSD-3-Clause）：`libfeather_extract.so` 所使用的纯解码器 Zstandard 实现。
- 完整署名、第三方组件清单、安全政策、贡献指南与变更日志见 [CREDITS.md](CREDITS.md)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)、[SECURITY.md](SECURITY.md)、[CONTRIBUTING.md](CONTRIBUTING.md) 与 [CHANGELOG.fork.md](CHANGELOG.fork.md)。

<p align="center"><sub>DSH Feather is an unofficial community client inspired by DeepSeek Harness. Not affiliated with or endorsed by DeepSeek. DeepSeek names and marks belong to their respective owners.</sub></p>
