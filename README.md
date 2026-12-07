<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="feather/assets/brand/dsh_feather.svg" width="88" height="88" alt="DSH Feather">
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  极致轻量的 Android 移动客户端 — <code>12.60 MB</code> 签名 APK（较上游缩减 <code>-94.3%</code>）、严格 6 项最小权限、<br>
  <b>50× SSH AES-GCM</b>、<b>ARMv8 硬件 SHA-256</b> 原生解压器与按需 <b>Schema-2 分层本机运行时</b>。
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Latest Release" src="https://img.shields.io/github/v/release/mjyoke1111/dsh-Go?style=flat-square&color=415FF2&labelColor=1F2937&label=Release"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="APK 12.60 MB" src="https://img.shields.io/badge/APK-12.60%20MB%20(-94.3%25)-2563EB?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases/latest"><img alt="Android 8+ arm64" src="https://img.shields.io/badge/Android-8%2B%20arm64--v8a-0F766E?style=flat-square&logo=android&logoColor=white&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/%E6%9D%83%E9%99%90-6%20%E9%A1%B9%E6%9C%80%E5%B0%8F%E9%9B%86-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="AGPL-3.0" src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF%E8%AF%81-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="Upstream ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

<p align="center">
  <a href="#为什么选择-dsh-feather-v2">核心特性</a> ·
  <a href="#系统架构">系统架构</a> ·
  <a href="#下载与安装">下载与安装</a> ·
  <a href="#安全与-6-项最小权限审计">权限审计</a> ·
  <a href="#从源码构建-feather">源码构建</a> ·
  <a href="#自动化验证矩阵">验证矩阵</a> ·
  <a href="#许可证与致谢">致谢</a>
</p>

> [!NOTE]
> **项目说明与上游署名（GNU AGPL-3.0）**：**DSH Feather**（`mjyoke1111/dsh-Go`）是基于上游 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)（原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)）构建的独立 **AGPL-3.0** 衍生项目，底层运行并连接开源的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)。
> 主工程 `feather/` 采用从零重写的轻量架构、独立包名 `io.github.mjyoke1111.dsh_feather` 与 100% 原创 AGPL-3.0 矢量标识，可与官方 DSH Go 并存安装且数据完全隔离。详见 [CREDITS.md](CREDITS.md)、[ASSETS.md](ASSETS.md)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [CHANGELOG.fork.md](CHANGELOG.fork.md)。

---

## 为什么选择 DSH Feather v2

| 维度 | 上游基线 (`app/`) | DSH Feather v2 (`feather/` `v2.7.0`) |
| --- | --- | --- |
| **Release APK 体积** | `222.71 MB` | **`12.60 MB`**（`13,215,319 B`，**`-94.3%`**；内置 `63.7 KB` ARMv8 硬件 SHA-256 + DirFD 原生解压器与 ART Baseline Profile） |
| **Android 权限数量** | 含无障碍、悬浮窗、相机、语音、存储等 | **严格 6 项最小权限**（`tools:node="remove"` 阻断传递权限，Play Protect 友好） |
| **本机 Linux / Node / DSH 运行时** | 全量打包进 APK | **按需下载 Schema-2 分层 `r17`**（首次 `~163 MB`，零冗余重读，后续引擎增量升级仅 `~73 MB` / **`-55.5%`** + 原子回滚） |
| **SSH 隧道与传输引擎** | 标准 PointyCastle 加解密 | **自研 `FastAesGcmCipher` 实测提速 `50.2×–54.3×`**（`35–39 MB/s`）、有界 `ChunkBuffer`、TOFU 钉扎与 `TCP_NODELAY` |
| **界面与稳定性** | 拟物玻璃 + 桌宠 + 语音 | **官方 DeepSeek / DSH Desktop 极简平面**（虚拟化 Diff/代码查看器、全局崩溃边界、脱敏诊断导出、WCAG AA + `320px` 零溢出） |
| **自动化验证** | 上游全量基线 | **`1,379 / 1,379` 实边界测试全通过**（含真实回环 SSH-2.0 E2E 与宿主机 JNI `.so` 集成测试） |

### 核心亮点

- **极致轻量的安装包、ARMv8 硬件 SHA-256 与 Schema-2 分层本机运行时（`r17`）**
  - APK 仅内置 5 个总计约 `0.25 MB` 的 PRoot / Tawcroot arm64 辅助二进制与 **`63.7 KB` 压缩体积的 16 KB 对齐原生 C/JNI 解压器**（`libfeather_extract.so`，仅链接 `libc.so`）：运行时动态分派 **ARMv8-A 硬件加密指令 SHA-256** + **引用计数 DirFD LRU 缓存** + 6 线程写入池（5k 文件 ASan 压测提速 **`3.15×`**），配合 Dart `--obfuscate --split-debug-info`、R8 全量裁剪与扩展版 ART Baseline Profile（`baseline.prof`）。
  - 需要本机运行 Agent 时，一键按需拉取固定版本 **Schema-2 分层 [`runtime-arm64-v8a-r17`](https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r17)**（`base` `89.63 MiB` Ubuntu 24.04 + Node.js `24.22.1`；`engine` `73.26 MiB` DSH `0.2.2-rc.1` + 3 项上游 SSE 修复；首次共 `162.89 MiB` / `~163 MB`，8 MiB 低内存解压窗口）。支持 **HTTP Keep-Alive 复用的 4–6 线程 `Range` 续传**、**逐层下载→解压→清理（峰值闪存占用 `-89.63 MiB`）**与**单遍融合 SHA-256 零冗余重读（省去 `162.89 MiB` Java 二次校验）**；后续仅升级引擎时自动复用基础层，**仅下载 `~73 MB`（节省 `55.5%` / `91.47 MiB`，解压提速 `2.14×`）**并具备 `.old` 原子备份回滚保护。只连接远程主机时无需下载任何本机运行时。
- **官方 DeepSeek / DSH Desktop 极简平面与虚拟化桌面级效率工具**
  - **克制冷静的平面视觉与生产级韧性**：哑光纯纸浅色（`#FFFFFF` / `#F7F8FA`）与深炭黑（`#13151A` / `#1A1D24`）双主题、1px 锐利分隔线、零模糊/阴影、移除冷启动 2s 阻塞网关秒开即用；内置全局 `FlutterError`/`PlatformDispatcher` 崩溃边界、`FeatherErrorCard` 降级卡片、20 条自动脱敏错误环形缓冲与 `/perf` 一键 **`Copy Redacted Report`**；全量通过 **WCAG AA 对比度**与 **`320×568` + `300px` 软键盘 + `1.3×` 字号**测试。
  - **虚拟化桌面级生产力体验**：工具卡片内置 **单遍早退解析 + 虚拟化 `ListView.builder` Unified Diff 渲染器**（无 250 行截断、绿 `+` / 红 `-`、`@@` 块头、`+N / -M` 统计与 `Raw`/`Diff` 切换）、`> 32 KB` 纯文本虚拟化预览、**对话大纲与轮次跳转**（`/outline`）、**会话统计与真实 `.md`/`.json` 文件导出**（`/export`）、侧栏 **会话置顶与 `All`/`Pinned`/`Running` 筛选**、模型选择器 **近期常用模型 LRU 快速条**、40 行分块虚拟化全屏代码查看器（缩放 + 换行）、虚拟化引擎日志（`/logs`）、全局本地缓存搜索、自定义 Prompt 模板（`/templates`）、`DeepThink` 胶囊、重新生成 / 编辑重发 / 分支对话与硬件键盘快捷键（`Ctrl/Cmd+Enter`、`Esc`）。
- **50× 加速 SSH Tunnel 与 Direct HTTP 远程主机**
  - 内置纯 Dart `dartssh2` SSH 端口转发（密码与加密 PEM 私钥，口令严格隔离永不外泄）及 Direct HTTP/WS 直连：自研预置键 + 4 KiB Shoup 查表 **`FastAesGcmCipher` 实测提速 `50.2×–54.3×`**（`35–39 MB/s`）、有界 `<= 128 KiB` `ChunkBuffer`、修复 32× `WINDOW_ADJUST` 放大与 512 KiB 隧道背压、端到端 `TCP_NODELAY`、并行化 **Android Keystore AES-256-GCM** 凭据加密、**SSH TOFU 主机指纹钉扎与管理**、**2× 加速保活断链检测（~20s）**与 `NetworkCallback` 自动重连。
  - 主机编辑器内置 **Test Connection** 实时验证，连接控制面板内置 **实时 RTT 延迟胶囊与 `Ping` 探测**。
- **120Hz Warp 核心与 O(1) 流式状态机**
  - **120Hz O(Δ) 流式与零空闲动画开销**：`16 ms / 32 ms / 120 ms` 自适应防抖 + `ChatTranscript.durableItems` / `liveDraftItems` O(1) 双 Sliver 隔离 + `O(Δ)` 增量 Markdown 分块（含链接定义完结复核与 `> 80` 行代码自动折叠）+ 已落盘思维链零 Ticker + O(1) 草稿增量字节计账与 O(1) 会话内搜索；`dsh_client` 5,000 事件重放提速 **`11.1×`**（`288.24 ms` → **`25.96 ms`**）；24 MiB 会话 / 16 MiB 附件字节有界 LRU 缓存 + `resumeFromSeq` 游标续传 + 首帧 SWR 本地缓存实现 0ms 切换与乐观即显。
  - 本机引擎支持 `.dsh-clean-stop` 快速重启、`5 ms` 初始就绪探测、后台闲置 3 分钟 / 切换远程主机 15 秒自动休眠、按轮次持有 `PARTIAL_WAKE_LOCK`、自适应 V8 堆内存上限（`256 / 384 / 512 MiB`）与 `/perf` 全链路性能诊断页（帧耗时 p95 / 卡顿帧、图片缓存、Schema-2 状态、解压 `MiB/s`、RTT、Node 24 编译缓存、脱敏崩溃日志与 TOFU 密钥管理）。

---

## 系统架构

```mermaid
flowchart LR
  UI["DSH Feather Flutter UI — 120Hz Dual-Sliver / Diff / Outline / Export"] --> State["Riverpod State & SWR Cache — Keystore AES-256-GCM / LRU / Drafts"]
  State --> Client["packages/dsh_client — HTTP+WS Mux / 11x Transcript Reducer"]
  Client -->|"Direct HTTP/WS"| Remote["Remote dsh web Host"]
  Client -->|"Loopback Forward"| SSH["packages/dartssh2 — 50x FastAesGcm / TOFU / TCP_NODELAY"]
  SSH --> Remote
  Client -->|"127.0.0.1 + Token"| Android["Android Runtime Plugin — 6 Permissions / FGS / WakeLock"]
  Android --> Extractor["libfeather_extract.so — 63.7 KB ARMv8 HW SHA-256 + DirFD + Zstd + 6T Tar"]
  Extractor -->|"On-Demand Schema-2 r17 — base 89.6 MiB + engine 73.3 MiB"| Engine["Local Ubuntu 24.04 + Node 24.22.1 + DSH — Direct / Tawcroot / PRoot"]
```

---

## 下载与安装

系统要求：**Android 8.0（API 26）及以上**，64 位 **`arm64-v8a`** 设备。

1. 前往 [**GitHub Latest Release**](https://github.com/mjyoke1111/dsh-Go/releases/latest) 下载 `dsh-feather-v<version>-android-arm64.apk` 及对应的 `SHA256SUMS.txt`。
2. （推荐）安装前校验安装包完整性：
   ```bash
   sha256sum -c SHA256SUMS.txt
   ```
3. 安装 APK：包名为 `io.github.mjyoke1111.dsh_feather`（应用名 **DSH Feather**），使用持久化 Release Keystore 签名，支持跨版本直接覆盖升级并与官方 DSH Go 并存。
4. 首次打开即可选择工作模式：
   - **远程主机模式**：点击顶部主机胶囊或 **Connect Remote / SSH Host**，填写 Direct HTTP Launch URL 或 SSH Tunnel 参数，点击 **Test Connection** 验证通过后保存即用；
   - **本机引擎模式**：点击 **Install Local Engine (~163 MB)** 一键拉取并校验 Schema-2 分层 `runtime-arm64-v8a-r17`（后续引擎升级仅约 `~73 MB`），随后在 **Settings** 中配置 DeepSeek API Key 或自定义 OpenAI / Anthropic 兼容 Provider。

> [!TIP]
> 本机运行时在 App 私有目录内通过 `direct` → `tawcroot` → `proot` 自动择优启动，**无需 Root，也无需 Termux**。若仅连接远程电脑/服务器，完全无需下载本机运行时。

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
- **数据安全**：远程 Token、API/SSH 凭据经 Android Keystore **AES-256-GCM** 加密存储（主线程外执行、失败关闭）；SSH 连接启用 **TOFU 指纹钉扎**；运行时压缩包经 **融合 SHA-256 + `O_NOFOLLOW` 防 Tar-Slip** 解压。安全问题请通过仓库 [Security Advisories](https://github.com/mjyoke1111/dsh-Go/security/advisories) 私密报告（见 [SECURITY.md](SECURITY.md)）。

---

## 从源码构建 (`feather/`)

面向 **Linux x86_64**（JDK 17、Flutter `3.47+`、Dart `^3.13.0`、Android SDK 36 与 NDK `28.2.13676358`）：

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

# 1. 可选：初始化仓库固定版本的 Flutter / JDK / Android 工具链
bash tooling/setup-toolchain.sh
source tooling/env.sh

# 2. 构建 5 个 PRoot / Tawcroot arm64 辅助二进制（约 0.25 MB，输出到 runtime/out*/jniLibs）
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# 3. 执行 13 项 Dart/Kotlin 契约核验、并行单测、R8 + Dart 混淆剥离构建与严格 6 权限/体积审计
bash tooling/build-feather.sh --strict --out dist/
```

构建产物输出至 `dist/dsh-feather-v<version>-android-arm64.apk` 与 `dist/SHA256SUMS.txt`。更多架构与性能工程说明见 [feather/README.md](feather/README.md)。

- 如需使用自有正式签名，请在本地创建 `feather/android/key.properties`（包含 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`，已被 `.gitignore` 忽略，**切勿提交**）；未配置时 release 构建自动回退为 debug 签名。

---

## 自动化验证矩阵

`v2.7.0` 发布前全量通过 **1,379 / 1,379** 项实边界自动化测试（`0` 失败、`0` 静态分析警告）：

| 测试套件 | 结果 | 真实边界覆盖 |
| --- | ---: | --- |
| **原生 C 提取器（ASan + UBSan + LSan）** | **21 / 21 PASS** | ARMv8 硬件/软件 SHA-256 向量、DirFD LRU 零 FD 泄漏、Schema-2 覆写层、Tar-Slip/符号链接越界、Fuzz 与 5k 文件压测（`3.15×` 提速） |
| **Android Kotlin JUnit + 真实宿主机 JNI** | **106 / 106 PASS** | 真实 JVM ↔ JNI ↔ `libfeather_extract.so`、启动回退与竞态、Schema-2 逐层下载/增量回滚、`.dsh-clean-stop` 与真实 `/bin/sh` 进程监管 |
| **Flutter (`feather/`) 分析 + E2E + UI** | **147 / 147 PASS** | 真实进程内 **SSH-2.0 + `direct-tcpip` → `MockDshServer` E2E**、HTTP/WS E2E、崩溃边界脱敏、O(Δ) Markdown、虚拟化 Diff、`320×568 @ 1.3×` 暗色与 WCAG AA |
| **`packages/dsh_client`（29 套件）** | **300 / 300 PASS** | `durableItems`/`liveDraftItems`、O(1) Mux 队列、Transcript 预言机/Fuzz、HTTPS Host、Multipart、WebSocket 与 SemVer 激活 |
| **`packages/dartssh2`** | **760 / 760 PASS** | **`FastAesGcmCipher` NIST 向量与 `50.2×–54.3×` 吞吐基准**、有界 `ChunkBuffer`、ChaCha 分包、`WINDOW_ADJUST`、`SSHKeepAlive`（25 项上游平台跳过） |
| **Node 运行时 (`runtime/tests/`)** | **45 / 45 PASS** | `boot-cache.mjs`、`direct/dns.mjs`、`direct/modules.mjs` 与 `direct/process-environment.mjs`（含 `NODE_COMPILE_CACHE`） |

---

## 仓库目录

| 路径 | 说明 |
| --- | --- |
| [`feather/`](feather/) | **DSH Feather v2 主工程**：轻量 Flutter 客户端、6 权限 Android 工程、C/JNI 提取器与 Schema-2 运行时插件 |
| [`packages/dsh_client/`](packages/dsh_client/) | DeepSeek Harness `dsh web` API 的纯 Dart 客户端与高性能事件归约器 |
| [`packages/dartssh2/`](packages/dartssh2/) | 内置纯 Dart SSH-2.0 客户端与本地端口转发 |
| [`runtime/`](runtime/) | Android Linux 运行时构建脚本（Schema-2 分层 `r17`）、PRoot/Tawcroot 与引擎补丁 |
| [`tooling/`](tooling/) | 工具链初始化、`build-feather.sh` 构建与严格产物审计脚本 |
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
