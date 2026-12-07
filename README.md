<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  12.49 MB 极致轻量的 Android 移动客户端：官方 DeepSeek / DSH Desktop 风格界面、内置 55.2 KB 原生 C/JNI Zstandard 多线程解压引擎的 SHA-256 校验本机 Linux / Node.js / DSH 运行时（`r16`，实测 `2.82s` / `272.6 MiB/s` 解压完整 31,602 项 rootfs），以及 Keystore 加密 + TOFU 校验的 SSH Tunnel / Direct HTTP 远程连接。
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img alt="APK 12.49 MB (-94.4%)" src="https://img.shields.io/badge/APK-12.49%20MB%20(-94.4%25)-415FF2?style=flat-square&labelColor=1F2937"></a>
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img alt="Android 8+" src="https://img.shields.io/badge/Android-8%2B%20arm64-0F766E?style=flat-square&logo=android&logoColor=white&labelColor=1F2937"></a>
  <a href="feather/android/app/src/main/AndroidManifest.xml"><img alt="6 Minimal Permissions" src="https://img.shields.io/badge/%E6%9D%83%E9%99%90-6%20%E9%A1%B9%E6%9C%80%E5%B0%8F%E9%9B%86-15803D?style=flat-square&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="许可证 AGPL-3.0" src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF%E8%AF%81-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="上游署名 ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

> [!NOTE]
> **项目说明与上游署名（GNU AGPL-3.0）**：**DSH Feather**（`mjyoke1111/dsh-Go`）是基于上游 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)（原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)）构建的独立 **AGPL-3.0** 衍生项目，底层运行并连接开源的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)。
> DSH Feather v2（`feather/`）采用从零重写的极简客户端架构、独立包名 `io.github.mjyoke1111.dsh_feather` 与 100% 原创 AGPL-3.0 视觉标识，可与官方 DSH Go 并存安装、数据完全隔离。完整致谢与变更记录见 [CREDITS.md](CREDITS.md)、[ASSETS.md](ASSETS.md)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [CHANGELOG.fork.md](CHANGELOG.fork.md)。

## DSH Feather v2 (`feather/`) 核心特性

| 维度 | 上游基线 (`app/`) | DSH Feather v2 (`feather/`) |
| --- | --- | --- |
| Release APK 体积 | `222.71 MB` | **`12.49 MB`（相比上游减少 94.4%；内置 55.2 KB 原生 Zstd 解压器与 ART Baseline Profile，1,300 项全栈自动化测试验证）** |
| Android 权限数量 | 含无障碍 / 悬浮窗 / 语音 / 相机 / 存储等 | **仅 6 项最小权限（Play Protect 友好）** |
| 本机 Linux / Node / DSH 运行时 | 打包进 APK | **按需下载 `runtime-arm64-v8a-r16`（`.tar.zst` Zstandard + HTTP Range 断点续传 + SHA-256 强校验）** |
| 签名与升级 | 开发版临时密钥 | **持久化 Release Keystore（跨版本无缝覆盖升级）** |
| 界面风格 | 拟物玻璃 + 桌宠 + 语音 | **官方 DeepSeek / DSH Desktop 极简平面风格** |

- **12.49 MB 极简安装包（`-94.4%`）与按需 `r16` Zstandard 本机运行时**：
  - APK 仅内置 5 个总计约 `0.25 MB` 的 PRoot / Tawcroot 辅助二进制与 **`55.2 KB` 压缩体积的 16 KB 对齐原生 C/JNI Zstd+Tar 解压器（`libfeather_extract.so`）**；移除 `image_picker`（统一由 `file_picker` 处理图片选择）与重复 `JetBrainsMono-Regular.ttf`（复用 `gpt_markdown` 内置字体），开启 Dart `--obfuscate --split-debug-info`、R8 全量优化与 ART Baseline Profile（`baseline.prof`）。
  - 需要本机运行 Agent 时，一键按需拉取固定版本 **`runtime-arm64-v8a-r16`**（`164.73 MiB` `rootfs-arm64-v8a.tar.zst`，Ubuntu 24.04 + Node.js 24.22.1 + DSH CLI + 3 项上游 LLM SSE 修复），支持 **HTTP `Range` 分段并行续传**与 **manifest + rootfs 双重 SHA-256 校验**；`zstd -dc` 实测较 `xz -dc` 解压提速 **`6.16×`**，原生 C 解压器实测仅用 **`2.82s`（`272.6 MiB/s`）** 解压完整 `805.9 MB / 31,602` 项真实 `r16` rootfs（`aarch64` 合成压测达 `209.3 MiB/s` / `44,745 files/s`）。若只连接远程服务器，则无需下载任何本机运行时。
- **Play Protect 友好的 6 项最小权限审计**：
  - 彻底移除无障碍服务（Accessibility）、悬浮窗（Overlay）、手机操控、相机、麦克风、位置及媒体/存储读取权限，并通过 `tools:node="remove"` 阻止第三方插件隐式合并敏感权限。
  - 最终清单严格仅包含 6 项必要权限：`INTERNET`、`ACCESS_NETWORK_STATE`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_SPECIAL_USE`、`POST_NOTIFICATIONS`、`WAKE_LOCK`。
- **官方 DeepSeek / DSH Desktop 风格日常体验**：
  - **克制冷静的平面视觉**：哑光纯纸浅色（`#FFFFFF` / `#F7F8FA`）与深炭黑（`#13151A` / `#1A1D24`）双主题、1px 锐利分隔线、零模糊/阴影、零开屏等待，启动直入对话画布。
  - **高频效率工具（v2.5.0 Desktop-Class Power UX & WCAG AA）**：输入框旁一键 **`DeepThink`** 深度思考切换胶囊、**0ms 乐观消息即显**、**按主机隔离持久化草稿**、**可搜索模型选择器**、**可编辑自定义 Provider**、**全屏可缩放 + 自动换行代码查看器（`A-`/`A+` + `Wrap` + 行号槽 + 一键复制）**、**思考块一键复制与展开状态保留**、**全局本地缓存内容搜索与命中摘要**、**内置与自定义 Prompt 模板（空态快捷胶囊 + `/templates`）**、**实时性能与诊断页（`/perf`：原生解压器状态、语法缓存命中率、Node 24 编译缓存清理与 SSH TOFU 指纹管理）**、**实时可刷新引擎日志页**、扩展 **`/` 斜杠命令面板**（`/templates`、`/perf`、`/export`、`/logs`）、**对话内搜索多轮精准跳转与加载历史零跳动**、**重新生成 / 编辑重发 / 分支对话**、实时 **TTFT · tok/s 与紧凑 Token 遥测**、硬件键盘快捷键（`Ctrl/Cmd+Enter`、`Esc`）与 **320px 小屏 + WCAG AA 暗/浅色高对比度适配**。
  - **完整 Agent 工作流**：支持模型与推理强度切换、流式思考折叠块、工具调用卡片、敏感命令审批与交互式提问、图片与文件附件上传以及历史消息分页加载。
- **SSH Tunnel 与 Direct HTTP 远程主机**：
  - 内置纯 Dart `dartssh2` SSH 端口转发（支持密码与 PEM 私钥导入）及 Direct HTTP/WS 直连。
  - 主机编辑弹窗内置实时 **Test Connection** 连通性测试，保存前即可验证延迟与 Token 鉴权。
- **高性能与极低开销（v2.2.0–v2.4.0 Hyper-Speed Core）**：
  - **120Hz 流式防抖、11× 提速 Transcript 引擎与 0ms 会话切换**：流式防抖升级至 **`16 ms / 32 ms / 120 ms`** 120Hz 节奏，启动首帧后自动预热等宽字体；`dsh_client` 实测 5,000 事件重放从 `288.24 ms` 降至 **`25.96 ms`（11.1× 提速）**；内置 LRU 内存会话缓存 + `resumeFromSeq` 游标续传 + 首帧 SWR 本地缓存与全局内容搜索索引，冷启动与切换历史会话瞬时可见。
  - **已稳定/流式双 Sliver 隔离与 O(1) Markdown 分块**：`CustomScrollView` 将已落盘消息与末尾流式尾块彻底隔离（含 `findChildIndexCallback`），流式更新零重建已落盘消息；`FeatherMarkdownSplitter` 增加单行纯文本 O(1) 快速通道，21 种高亮语法按需懒注册，`FeatherSyntaxCache` 支持缩放复用与命中率遥测，流式输出跳过 `SelectionArea` 开销。
  - **分段并行下载 + 原生 C Zstd 多线程解压 + 全链路安全加固**：本机运行时支持 **4–6 线程 HTTP Range 动态分块下载**与流水线 SHA-256 校验、**原生 C/JNI `ZSTD_DStream` + 6 线程 `O_NOFOLLOW` POSIX 写入池**（8 MiB 窗口低内存占用，保留 `.tar.xz`/`.tar.gz` 兼容）与 **ART Baseline Profile**；主机凭据采用 **Android Keystore AES-256-GCM** 加密存储，SSH 隧道启用 **TOFU 主机指纹钉扎与可视化管理**、AEAD 加密器复用与断网保活超时自恢复（`NetworkCallback` + 退避重连）。
  - 本机引擎支持后台闲置 3 分钟 / 切换远程主机 15 秒自动休眠，按轮次持有 `PARTIAL_WAKE_LOCK`，设置页内置 **Check for Updates**（SemVer 2.0.0）与持久化 Release Keystore 无痛升级。

## 下载与安装

系统要求：**Android 8.0（API 26）及以上**，64 位 **`arm64-v8a`** 设备。

1. 前往 [GitHub Releases](https://github.com/mjyoke1111/dsh-Go/releases) 下载最新正式版本（如 `v2.5.0`）的 `dsh-feather-v<version>-android-arm64.apk` 及 `SHA256SUMS.txt` 校验文件。
2. 应用包名为 `io.github.mjyoke1111.dsh_feather`（应用名 `DSH Feather`），使用持久化 Release 密钥签名，可直接覆盖升级并可与官方 DSH Go 共存。
3. 打开应用即可：
   - **远程模式**：点击顶部主机栏或「Connect Remote / SSH Host」，填写 Direct HTTP / Launch URL 或 SSH Tunnel 参数，点击 **Test Connection** 验证通过后保存即可对话；
   - **本机模式**：点击「Install Local Engine (~165 MB)」按需下载并校验 `runtime-arm64-v8a-r16` Zstandard 运行时，随后在 Settings 配置 DeepSeek API Key 或自定义 OpenAI/Anthropic 兼容 Provider。

> 提示：DSH Feather 面向 GitHub Releases 直接侧载分发。本机运行时默认通过兼容的 PRoot / Tawcroot 在 App 私有目录运行，无需 Root 或 Termux。

## 数据、权限与免责声明

DSH Feather 是社区维护的非官方项目，**与 DeepSeek 官方无任何关联，也不代表 DeepSeek**。

- **第三方模型与计费**：模型请求发往你在设置中配置的 API 提供方（DeepSeek 或自定义 Provider），遵循对应服务条款并由你的账户计费。
- **Agent 工具执行风险**：本机或远程主机上的命令执行与文件修改具有真实影响，请保留默认审批提示并谨慎授权高风险命令。
- **无担保声明**：在适用法律允许范围内，本软件按“现状”提供，详见 [LICENSE](LICENSE) 第 15–17 条。

## 从源码构建 (`feather/`)

以下流程面向 **Linux x86_64**（JDK 17、Flutter 3.47+、Dart `^3.13.0` 与 Android SDK/NDK）：

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

# 1. 可选：初始化仓库固定版本的 Flutter / JDK / Android 工具链
bash tooling/setup-toolchain.sh
source tooling/env.sh

# 2. 构建 5 个本机 PRoot / Tawcroot arm64 辅助二进制（约 0.25 MB，输出到 runtime/out*/jniLibs）
bash runtime/build-runtime.sh arm64-v8a
python3 -I runtime/tawcroot/build.py

# 3. 一键执行 Dart/Kotlin 契约核验、并行单测、R8 + Dart 混淆剥离构建与严格 6 权限/体积审计
bash tooling/build-feather.sh --strict --out dist/
```

产物位于 `dist/dsh-feather-v<version>-android-arm64.apk`（以及 `feather/build/app/outputs/flutter-apk/app-release.apk`）。更多架构与性能细节见 [feather/README.md](feather/README.md)。

- 如需使用自己的正式签名，请在 `feather/android/key.properties` 中配置 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`（切勿提交到 Git）；未配置时本地 release 构建会自动回退为 debug 签名。
- CI 构建同样支持在仓库 Secrets 中配置持久化 Release Keystore，确保正式发布包之间的平滑覆盖升级。

## 仓库目录

| 路径 | 内容 |
| --- | --- |
| `feather/` | **DSH Feather v2 主工程**：极简 Flutter 客户端、6 权限 Android 工程与按需运行时插件 |
| `packages/dsh_client/` | DeepSeek Harness `dsh web` API 的 Dart 客户端与事件归约器 |
| `packages/dartssh2/` | 内置 SSH 客户端与本地端口转发实现 |
| `runtime/` | Android Linux 运行时构建脚本（`runtime-arm64-v8a-r16`）、PRoot/Tawcroot 与引擎补丁 |
| `app/` | 继承自上游的传统完整版 Flutter 工程（作为 v1 参考保留） |
| `packages/dsh_remote/` | DSHarness Remote 的 Dart 客户端 |
| `sdk/plugin-kit/` | 原生插件作者工具包（MIT） |
| `examples/plugins/` | 插件示例（MIT） |
| `docs/guide/`、`docs/plugins/` | 用户指南与插件开发文档 |
| `tooling/` | 工具链安装、APK 构建与产物验证脚本 |

## 许可证与致谢

本项目源码遵循 **[GNU AGPL-3.0](LICENSE)**；`sdk/` 与 `examples/` 保持 **MIT**。所有非 AGPL 的上游品牌与吉祥物美术素材均已移除并替换为原创 AGPL-3.0 的 DSH Feather 矢量图标与品牌素材，详见 [ASSETS.md](ASSETS.md)。

- **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)**（原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)）：DSH Feather 的上游代码库与运行时架构基础（GNU AGPL-3.0）。
- **[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)**：DSH Feather 运行和连接的开源 Agent 引擎（*Inspired by DeepSeek Harness*）。
- **[ds-harness-remote](https://github.com/liguobao/ds-harness-remote)**（MIT）：远程主机连接协议与参考实现致谢。
- 完整的上游署名、第三方组件许可清单与 Fork 变更日志见 [CREDITS.md](CREDITS.md)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [CHANGELOG.fork.md](CHANGELOG.fork.md)。

<p align="center"><sub>DSH Feather 是社区开发的非官方客户端，灵感源自 DeepSeek Harness，与 DeepSeek 没有关联，也不代表 DeepSeek。DeepSeek 名称与标识归其所有者所有。</sub></p>
