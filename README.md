<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a> · <a href="https://mjyoke1111.github.io/dsh-Go/">官网 / Website</a>
</p>

<p align="center">
  <a href="https://mjyoke1111.github.io/dsh-Go/">
    <img src="docs/brand/dsh-feather-banner.png" alt="DSH Feather — Ultra-lightweight multi-platform client inspired by DeepSeek Harness" width="100%">
  </a>
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  极致轻量、跨平台的原生客户端 — <b>Android 签名 APK 仅 <code>12.10 MB</code></b>（较上游缩减 <code>-94.6%</code>）+ <b>Linux x64 原生桌面包 <code>13.78 MB</code></b> + macOS / Windows / iOS 完整原生工程，<br>
  内置 <b>&gt;3,100× 硬件加速 C11/SIMD FFI SSH 加密引擎</b>（<code>2,592–2,657 MB/s</code> Dart FFI / <code>3,766 MB/s</code> 8 路 AES-NI / <code>1,144 MB/s</code> AVX2 ChaCha20 / <code>47 µs</code> X25519）、严格 6 项最小权限与按需 <b>Schema-2 分层本机运行时</b>。
</p>

<p align="center">
  <a href="https://mjyoke1111.github.io/dsh-Go/"><img alt="Website" src="https://img.shields.io/badge/Website-mjyoke1111.github.io%2Fdsh--Go-415FF2?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Latest Release" src="https://img.shields.io/github/v/release/mjyoke1111/dsh-Go?style=flat-square&color=415FF2&labelColor=1F2937&label=Release"></a>
  <a href="#自动化验证矩阵"><img alt="1,672 Tests Passing" src="https://img.shields.io/badge/%E6%B5%8B%E8%AF%95-1%2C672%20%E9%80%9A%E8%BF%87-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="APK 12.10 MB (-94.6%)" src="https://img.shields.io/badge/APK-12.10%20MB%20(--94.6%25)-2563EB?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Multi-Platform" src="https://img.shields.io/badge/Platform-Android%20%7C%20Linux%20%7C%20macOS%20%7C%20Win%20%7C%20iOS-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/%E6%9D%83%E9%99%90-6%20%E9%A1%B9%E6%9C%80%E5%B0%8F%E9%9B%86-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="AGPL-3.0" src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF%E8%AF%81-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img src="https://img.shields.io/github/downloads/mjyoke1111/dsh-Go/total?style=for-the-badge&color=22C55E&label=Total%20Downloads" alt="Total Downloads"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/stargazers"><img src="https://img.shields.io/github/stars/mjyoke1111/dsh-Go?style=for-the-badge&color=FBBF24&label=Stars" alt="GitHub Stars"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/network/members"><img src="https://img.shields.io/github/forks/mjyoke1111/dsh-Go?style=for-the-badge&color=38BDF8&label=Forks" alt="GitHub Forks"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/mjyoke1111/dsh-Go/ci.yml?branch=main&style=for-the-badge&label=CI" alt="CI"></a>
  <a href="https://buymeacoffee.com/mjyoke1111"><img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=071222&labelColor=0B192E" alt="Buy Me a Coffee"></a>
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

| 维度 | 上游基线 (`app/`) | DSH Feather v3 (`feather/` `v3.1.0`) |
| --- | --- | --- |
| **Android Release APK 体积** | `222.71 MB` | **`12.10 MB`**（`12,684,913 B`，**`-94.6%`**；含 `81.2 KB` 43 接口 ARMv8 硬件加密 + SHA-256 + DirFD 原生库、Zopfli 压缩与 ART Baseline Profile） |
| **多平台覆盖** | Android 单平台 | **Android (`12.10 MB` APK) + Linux x64 (`13.78 MB` 原生包) + macOS / Windows / iOS 完整原生工程**（宽屏 `>=900px` 侧栏分栏 + `Ctrl/Cmd+K` 快速切换） |
| **Android 权限数量** | 含无障碍、悬浮窗、相机、语音、存储等 | **严格 6 项最小权限**（`tools:node="remove"` 阻断传递权限，Play Protect 友好） |
| **SSH 隧道硬件加密** | PointyCastle 纯 Dart（`0.8 MB/s`） | **8 路 AES-NI + AVX2 ChaCha20 + SHA-NI + X25519 + 融合 ETM**：Dart FFI AES-128-GCM 达 **`2,592–2,657 MB/s`（`3,107×–3,123×`）**，C11 达 **`3,766 MB/s`** / ARM64 **`2,435 MB/s`**，X25519 **`47 µs`** |
| **本机 Linux / Node / DSH 运行时** | 全量打包进 APK | **Android 按需下载 Schema-2 分层 `r17`**（首次 `~163 MB`，增量升级仅 `~73 MB` / `-55.5%`）；**桌面端直连本机 `dsh web` 子进程** |
| **界面渲染与内存** | 拟物玻璃 + 桌宠 + 语音 | **官方 DeepSeek / DSH Desktop 极简平面**（支持中文/蛇形命名的两级原生 Markdown 快路径、>80 行代码块分块、智能滚动跟随、零泄漏图片粘贴预览、WCAG AA + `320px`） |
| **自动化验证** | 上游全量基线 | **`1,672 / 1,672` 实边界测试全通过**（`0` 失败、`0` 静态分析警告，含真实宿主机 JNI、ASan+UBSan+LSan、实时 FFI、Playwright 官网 QA 与 Xvfb Linux 启动冒烟） |

### 核心亮点

- **&gt;3,100× 硬件加速原生 C11/SIMD FFI SSH 引擎（43 接口）与高并发 `dsh_client`**
  - 零外部依赖的 C11 密码核心（[`feather_crypto.c`](feather/android/app/src/main/cpp/feather_crypto.c)，导出 **43 个 `FEATHER_CRYPTO_API` 符号**；Android 端复用进 `81.2 KB` `libfeather_extract.so`，Linux/Windows 独立编译 `94 KB` `libfeather_crypto.{so,dll}`，macOS/iOS 静态链接并保留全部符号）通过 `dart:ffi` `isLeaf: true` + 单块缓冲池 + `NativeFinalizer` 接入 `packages/dartssh2`，全链消除 PointyCastle 瓶颈：
    - **8 路流水线 AES-GCM v2**（向后兼容 320B v1 ABI）、**8 路 AVX2 ChaCha20-Poly1305**、**x86_64 SHA-NI 硬件 SHA-256**、**64 位 SHA-512**、**预密钥中间态缓存 HMAC-SHA256/512**、**单次调用融合 AES-CTR+HMAC-ETM**、以及 **恒定时间 RFC 7748 X25519 密钥交换**（拒绝低阶全零点），全路径 `fc_secure_wipe` 清理密钥并支持 `41×` 纯 Dart 回退。
  - **Colab x86_64（AMD EPYC 7B12）+ 本地 ARM64 实测吞吐**：
    - **AES-128-GCM**：x86_64 C11 8 路 **`3,765.9 MB/s`**（`4,707×`）；端到端 Dart FFI **`2,592.4–2,656.9 MB/s`**（较 PointyCastle `0.8 MB/s` 提速 **`3,107×–3,123×`**，较纯 Dart `33.2 MB/s` 再提速 **`75×–80×`**）；ARM64 原生 **`2,435.1 MB/s`**。
    - **ChaCha20-Poly1305 / SHA-NI / 融合 ETM / X25519**：AVX2 ChaCha20 **`1,143.7 MB/s`**（`~91×`）；SHA-NI SHA-256 **`1,513.4 MB/s`**（Dart FFI `1,368.0 MB/s`，`23×–40×`）；Dart FFI HMAC-SHA512 **`387.3 MB/s`**（`71.7×`）；融合 CTR+HMAC256-ETM **`735.9 MB/s`**；X25519 **`47.3 µs/op`（`21,154 ops/s`）**（Dart FFI `49–53 µs`，较 TweetNaCl 提速 **`15×–17×`**）。
  - `packages/dsh_client` 与 `feather/lib/state` 同步实现独立 WebSocket 解码 Isolate 通道、连续 `List` 事件日志、二分搜索分支定位、实时上传背压（`waitForWritable`）、断网恢复防死锁与跨会话删除防复活竞态修复。
- **极致轻量的 `12.10 MB` Android APK、极速 C11 解压器与按需 Schema-2 分层运行时（`r17`）**
  - 在集齐全部 43 个 SIMD 加密原语与多平台自适应布局后，结合 `keep.xml` 严格裁剪、字体与着色器裁剪（重编码 `AssetManifest.bin` 与 `FontManifest.json` 零悬空引用）、`-DHUF_FORCE_DECOMPRESS_X1=1`、`-Wl,--icf=all` 与 **Zopfli 40 轮重压缩**（保留 `resources.arsc` 与 `baseline.prof*` `ZIP_STORED` 对齐，节省 `492.2 KB`），签名 APK 保持在 **`12.10 MB`**（较上游缩减 **`-94.6%`**）。
  - `libfeather_extract.so`（`81.2 KB` 压缩体积，16 KB 对齐）进一步消除符号链接管线停顿、内联 0 字节文件、增加 1 KiB 缓冲桶、NEON/SSE2 4K 全零页扫描与 `EMFILE` 池刷新；Android 本机运行时按需拉取固定版本 **Schema-2 分层 [`runtime-arm64-v8a-r17`](https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r17)**（首次 `162.89 MiB` / `~163 MB`，后续引擎增量升级仅 **`73.26 MiB` / `-55.5%`** + `.old` 原子回滚）。
- **跨平台原生生产力界面、生产级品牌视觉与独立双语官网**
  - **桌面与移动双形态**：窄屏单手极简抽屉，宽屏 `>= 900px` 自动展开可调宽 / 可折叠分栏与 **`Ctrl/Cmd+K` 全局快速切换器**；桌面端直连托管宿主机 `dsh web` 与 POSIX `0600` AES-256-GCM 密钥文件，iOS 使用 Apple CryptoKit + Keychain。
  - **增强型两级 Markdown 与滚动体验**：Tier-1 原生快路径全面支持中文 CJK 与 `snake_case` 标识符（缓存 256 条），>80 行代码块自动分块渲染，`ChatMessageList` 区分用户主动滑动与自动跟底避免抢滚动，`ToolCard` 惰性格式化大参数与虚拟化 Diff。
  - **100% 原创 AGPL-3.0 品牌视觉与双语官网**：附带完整矢量与高清视觉资产（[`docs/brand/`](docs/brand/)）及托管于 GitHub Pages 的零外链双语官网 [**mjyoke1111.github.io/dsh-Go**](https://mjyoke1111.github.io/dsh-Go/)（严格 CSP、交互式基准图、6 权限审计表、自动同步最新 Release）。

<p align="center">
  <a href="https://mjyoke1111.github.io/dsh-Go/">
    <img src="docs/brand/dsh-feather-poster.png" alt="DSH Feather v3.1 产品海报" width="100%">
  </a>
</p>

---

## 多平台支持矩阵

| 平台 | 分发形态 | 本地引擎 | 凭据存储 | 硬件 SSH 加密 |
| --- | --- | --- | --- | --- |
| **Android (`arm64-v8a`, API 26+)** | [**签名 APK (`12.10 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | 按需 Schema-2 `r17`（无需 Root / Termux） | Android Keystore AES-256-GCM | ✅ `libfeather_extract.so`（`81.2 KB`，43 个 ARMv8 SIMD 接口） |
| **Linux (`x86_64` GTK3)** | [**原生 Tarball (`13.78 MB`)**](https://github.com/mjyoke1111/dsh-Go/releases/latest) | 宿主机 `dsh web` + 远程 SSH/HTTP | `0600` AES-256-GCM 密钥文件 | ✅ `libfeather_crypto.so`（`94 KB`，43 个 AES-NI/AVX2/SHA-NI 接口） |
| **macOS / Windows** | 完整 `feather/{macos,windows}/` 源码工程 | 宿主机 `dsh web` + 远程 SSH/HTTP | `0600` / 用户目录 AES-256-GCM | ✅ Windows `feather_crypto.dll` / macOS 静态编译 43 接口 + `41×` 回退 |
| **iOS** | 完整 `feather/ios/` 源码工程 | 远程 SSH Tunnel / Direct HTTP | iOS Keychain + Apple CryptoKit | ✅ 静态编译 ARMv8 C11 FFI（43 接口）+ `41×` 纯 Dart 回退 |

---

## 系统架构

<p align="center">
  <img src="docs/brand/dsh-feather-architecture.png" alt="DSH Feather 系统架构图" width="100%">
</p>

<details>
<summary>展开 Mermaid 架构源码</summary>

```mermaid
flowchart LR
  UI["DSH Feather Flutter UI — Adaptive Split-Pane / Ctrl+K / 2-Tier Markdown / Virtualized Diff"] --> State["Riverpod State & SWR Cache — Keystore / CryptoKit / 0600 AES-GCM"]
  State --> Client["packages/dsh_client — Dual-Lane Worker Isolate / Chunked CoW / HTTP+WS Mux"]
  Client -->|"Direct HTTP/WS"| Remote["Remote dsh web Host"]
  Client -->|"Loopback Forward"| SSH["packages/dartssh2 — >3,100x Native C11/SIMD FFI (43 APIs) / X25519 / Fused ETM"]
  SSH --> Remote
  Client -->|"Desktop Subprocess"| DesktopEngine["Host dsh web — Linux / macOS / Windows"]
  Client -->|"Android 127.0.0.1 + Token"| Android["Android Runtime Plugin — 6 Permissions / FGS / WakeLock"]
  Android --> Extractor["libfeather_extract.so — 81.2 KB 43-API ARMv8 Crypto + HW SHA-256 + DirFD + Zstd"]
  Extractor -->|"On-Demand Schema-2 r17 — base 89.6 MiB + engine 73.3 MiB"| Engine["Local Ubuntu 24.04 + Node 24.22.1 + DSH — Direct / Tawcroot / PRoot"]
```

</details>

---

## 下载与安装

### Android（Android 8.0 / API 26+，`arm64-v8a`）
1. 前往 [**GitHub Latest Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest) 或 [**项目官网**](https://mjyoke1111.github.io/dsh-Go/#download) 下载 `dsh-feather-v3.1.0-android-arm64.apk` 及 `SHA256SUMS.txt`。
2. （推荐）安装前校验完整性：
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   ```
   - `dsh-feather-v3.1.0-android-arm64.apk` (`12.10 MB` / `12,684,913 B`) SHA-256：`ccb960e2c3902fba774e9612b46155d1391c5f2fe8d01ec23419379d659d86ad`
3. 安装 APK：包名为 `io.github.mjyoke1111.dsh_feather`（应用名 **DSH Feather**），使用持久化 Release Keystore 签名，支持跨版本直接覆盖升级并与官方 DSH Go 并存。
4. 首次打开即可选择：
   - **远程主机模式**：填写 Direct HTTP Launch URL 或 SSH Tunnel 参数，点击 **Test Connection** 验证保存即用；
   - **本机引擎模式**：点击 **Install Local Engine (~163 MB)** 拉取并校验 Schema-2 分层 `runtime-arm64-v8a-r17`（后续引擎增量升级仅 `~73 MB`），再在 **Settings** 配置模型 API Key。

### Linux x86_64 桌面端
1. 从 [**GitHub Latest Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest) 下载 `dsh-feather-v3.1.0-linux-x64.tar.gz` 与 `SHA256SUMS.txt`。
2. 校验并解压运行（需系统已安装 GTK3 运行库）：
   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   tar -xzf dsh-feather-v3.1.0-linux-x64.tar.gz
   ./dsh-feather-v3.1.0-linux-x64/dsh_feather
   ```
   - `dsh-feather-v3.1.0-linux-x64.tar.gz` (`13.78 MB` / `14,446,447 B`) SHA-256：`fdd16ec2b73949743955078fbb711a40d8da87527515d85745adaf349360b599`
   - 包内已附带 `lib/libfeather_crypto.so`（`94 KB`，自动启用 x86_64 8 路 AES-NI / AVX2 / SHA-NI / X25519 硬件加速）、`io.github.mjyoke1111.dsh_feather.desktop` 与矢量图标 `io.github.mjyoke1111.dsh_feather.svg`。若本机已安装 `dsh` CLI，应用会自动检测并提供本地引擎启停，否则可直接通过 SSH Tunnel / Direct HTTP 连接远程主机。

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

# 4. 构建并打包桌面端原生发布包（Linux / macOS / Windows 对应宿主机执行）
(cd feather && flutter build linux --release --obfuscate --split-debug-info=build/symbols/linux)
bash tooling/package-linux.sh --out dist/
# (cd feather && flutter build macos --release --obfuscate --split-debug-info=build/symbols/macos)
# (cd feather && flutter build windows --release --obfuscate --split-debug-info=build/symbols/windows)
```

Android 构建产物输出至 `dist/dsh-feather-v<version>-android-arm64.apk` 与 `dist/SHA256SUMS.txt`。更多架构与性能工程说明见 [feather/README.md](feather/README.md)。

- 如需使用自有正式签名，请在本地创建 `feather/android/key.properties`（包含 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`，已被 `.gitignore` 忽略，**切勿提交**）；未配置时 release 构建自动回退为 debug 签名。

---

## 自动化验证矩阵

`v3.1.0` 发布前全量通过 **1,672 / 1,672** 项实边界自动化测试（`0` 失败、`0` 静态分析警告），另通过 Android APK 深度审计、Playwright 官网视觉 QA 与 Linux x64 Xvfb 桌面启动冒烟：

| 测试套件 | 结果 | 真实边界覆盖 |
| --- | ---: | --- |
| **原生 C 提取器（ASan + UBSan + LSan）** | **24 / 24 PASS** | ARMv8 硬件/软件 SHA-256、DirFD LRU 零 FD 泄漏、`RLIMIT_NOFILE` 池刷新、Worker `EACCES`、PAX/符号链接上限、Tar-Slip/越界与 5k 文件压测 |
| **原生 C 加密核心（嵌入式 + 独立 ASan/UBSan/LSan）** | **9 / 9 PASS (×2 模式)** | 43 个符号、8 路 AES-GCM v2 + v1 兼容、8 路 AVX2 ChaCha20、SHA-NI/SHA-512、预密钥 CTR/HMAC、融合 ETM、RFC 7748 X25519（含低阶点拒收）与硬件↔软件逐位一致性 |
| **Python 工具链、契约、裁剪、Zopfli 与仓库健康检查** | **48 / 48 PASS** | `check_feather_contract.py`（`v3.1.0`）、`check_repo_health.py`、`prune_flutter_assets`、`recompress_apk_zopfli`、`check_apk_jni` 与 `pins.json`（`android=241, ohos=278`） |
| **Node 运行时 (`runtime/tests/`)** | **51 / 51 PASS** | `boot-cache.mjs`、`direct-dns-addrconfig.mjs`、`direct/dns.mjs`、`direct/modules.mjs` 与 `direct/process-environment.mjs` |
| **GitHub Pages 生产官网 (`site/feather/`)** | **7 / 7 PASS (+9 项静态审计)** | 严格 CSP、嵌套 404 `<base href="/dsh-Go/">`、EN/ZH 100% 键对齐、GitHub URL/文件名/标签白名单校验、品牌资产维度与 Chromium 响应式 QA |
| **`packages/dartssh2`（实时 FFI 硬件加速）** | **780 / 780 PASS** | **实时 `libfeather_crypto.so` FFI 实测 `2,592–2,657 MB/s`（`3,107×–3,123×` vs PointyCastle）**、X25519 KEX、融合 ETM、通道背压（`waitForWritable`）与边界安全 |
| **`packages/dsh_client`（30 套件）** | **432 / 432 PASS** | 双通道 `DshDecoderWorker` Isolate、连续事件日志、二分分支定位、完整黑名单流压缩、零展开错误提取、HTTPS/Multipart/WebSocket 与 SemVer 激活 |
| **Flutter (`feather/`) 严格分析 + E2E + UI** | **205 / 205 PASS** | 桌面桥接/秘钥存储/自适应 `>=900px` 分栏/`Ctrl+K`、CJK/蛇形 Markdown 快路径、智能滚底、并发断连/删会话防竞态、SSH-2.0 E2E、`320×568 @ 1.3×` 与 WCAG AA |
| **Android Kotlin JUnit + 真实宿主机 JNI** | **116 / 116 PASS** | 真实 JVM ↔ JNI ↔ `libfeather_extract.so`（`-Dfeather.requireHostJni=true`）、节流状态落盘、`diagnosticsCacheGen` 防 TOCTOU、Schema-2 逐层下载/回滚与进程监管 |

---

## 仓库目录

| 路径 | 说明 |
| --- | --- |
| [`feather/`](feather/) | **DSH Feather v3 主工程**：跨平台 Flutter 客户端（Android/Linux/macOS/Windows/iOS）、6 权限 Android 工程、43 接口 C11/SIMD 加密与提取器 |
| [`packages/dsh_client/`](packages/dsh_client/) | DeepSeek Harness `dsh web` API 的纯 Dart 客户端、双通道后台解码 Isolate 与高性能事件归约器 |
| [`packages/dartssh2/`](packages/dartssh2/) | 内置纯 Dart + C11/SIMD FFI 硬件加速 SSH-2.0 客户端、X25519 KEX、融合 ETM 与背压端口转发 |
| [`site/feather/`](site/feather/) | **DSH Feather 独立生产官网**（部署至 GitHub Pages，零外链静态站、严格 CSP、EN/ZH 双语与自动化测试） |
| [`docs/brand/`](docs/brand/) | 100% 原创 AGPL-3.0 品牌视觉套件（Logo、Wordmark、Banner、Poster、系统架构图 SVG 与高清 PNG） |
| [`runtime/`](runtime/) | Android Linux 运行时构建脚本（Schema-2 分层 `r17`）、PRoot/Tawcroot 与引擎补丁 |
| [`tooling/`](tooling/) | 工具链初始化、`build-feather.sh`、`package-linux.sh`、`generate_brand_assets.py`、`check_repo_health.py`、资源裁剪、Zopfli 重压缩与产物审计脚本 |
| [`app/`](app/) | 继承自上游的传统完整版 Flutter 工程（作为 v1 参考保留） |
| [`packages/dsh_remote/`](packages/dsh_remote/) | DSHarness Remote 的 Dart 客户端（传统 v1 依赖） |
| [`sdk/plugin-kit/`](sdk/plugin-kit/) · [`examples/plugins/`](examples/plugins/) | 原生插件工具包与示例（MIT） |
| [`docs/`](docs/) | 架构文档、品牌视觉与参考资料 |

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
- 完整署名、第三方组件清单、安全政策、贡献指南、行为准则与变更日志见 [CREDITS.md](CREDITS.md)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)、[SECURITY.md](SECURITY.md)、[CONTRIBUTING.md](CONTRIBUTING.md)、[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) 与 [CHANGELOG.fork.md](CHANGELOG.fork.md)。


## Support

<p align="center">
  If <strong>DSH Feather</strong> saves you time, consider supporting ongoing development:
</p>
<p align="center">
  <a href="https://buymeacoffee.com/mjyoke1111" target="_blank" rel="noopener noreferrer">
    <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="48">
  </a>
</p>
<p align="center"><sub>DSH Feather is an unofficial community client inspired by DeepSeek Harness. Not affiliated with or endorsed by DeepSeek. DeepSeek names and marks belong to their respective owners.</sub></p>
