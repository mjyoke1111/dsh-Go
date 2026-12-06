<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  14.33 MB 极致轻量的 Android 移动客户端：官方 DeepSeek / DSH Desktop 风格界面、按需下载的 SHA-256 校验本机 Linux / Node.js / DSH 运行时，以及内置 SSH Tunnel 与 Direct HTTP 远程连接。
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img alt="APK 14.33 MB (-93.6%)" src="https://img.shields.io/badge/APK-14.33%20MB%20(-93.6%25)-415FF2?style=flat-square&labelColor=1F2937"></a>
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
| Release APK 体积 | `222.71 MB` | **`14.33 MB`（-93.6%）** |
| Android 权限数量 | 含无障碍 / 悬浮窗 / 语音 / 相机 / 存储等 | **仅 6 项最小权限（Play Protect 友好）** |
| 本机 Linux / Node / DSH 运行时 | 打包进 APK | **按需下载 `runtime-arm64-v8a-r15`（HTTP Range 断点续传 + SHA-256 强校验）** |
| 签名与升级 | 开发版临时密钥 | **持久化 Release Keystore（跨版本无缝覆盖升级）** |
| 界面风格 | 拟物玻璃 + 桌宠 + 语音 | **官方 DeepSeek / DSH Desktop 极简平面风格** |

- **14.33 MB 极简安装包与按需本机运行时**：
  - APK 仅内置 5 个总计约 `0.25 MB` 的 PRoot / Tawcroot 辅助二进制，不再捆绑 148 MB rootfs 与重度语音/OCR/桌宠依赖。
  - 需要本机运行 Agent 时，一键按需拉取固定版本 **`runtime-arm64-v8a-r15`**（Ubuntu 24.04 + Node.js 24.22.1 + DSH CLI），支持 **HTTP `Range` 断点续传**与 **manifest + rootfs 双重 SHA-256 校验**；若只连接远程服务器，则无需下载任何本机运行时。
- **Play Protect 友好的 6 项最小权限审计**：
  - 彻底移除无障碍服务（Accessibility）、悬浮窗（Overlay）、手机操控、相机、麦克风、位置及媒体/存储读取权限，并通过 `tools:node="remove"` 阻止第三方插件隐式合并敏感权限。
  - 最终清单严格仅包含 6 项必要权限：`INTERNET`、`ACCESS_NETWORK_STATE`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_SPECIAL_USE`、`POST_NOTIFICATIONS`、`WAKE_LOCK`。
- **官方 DeepSeek / DSH Desktop 风格日常体验**：
  - **克制冷静的平面视觉**：哑光纯纸浅色（`#FFFFFF` / `#F7F8FA`）与深炭黑（`#13151A` / `#1A1D24`）双主题、1px 锐利分隔线、零模糊/阴影、零开屏等待，启动直入对话画布。
  - **高频效率工具**：输入框旁一键 **`DeepThink`** 深度思考切换胶囊、顶部实时可折叠 **`Tasks`** 任务清单条、悬浮回底 `↓` 按钮、顶部快捷菜单（`/compact` 压缩上下文、整段对话导出为 Markdown、最近一轮 Token 统计）、用户消息长按复制与发送失败一键重试。
  - **完整 Agent 工作流**：支持模型与推理强度切换、流式思考折叠块、工具调用卡片、敏感命令审批与交互式提问、图片与文件附件上传以及历史消息分页加载。
- **SSH Tunnel 与 Direct HTTP 远程主机**：
  - 内置纯 Dart `dartssh2` SSH 端口转发（支持密码与 PEM 私钥导入）及 Direct HTTP/WS 直连。
  - 主机编辑弹窗内置实时 **Test Connection** 连通性测试，保存前即可验证延迟与 Token 鉴权。
- **高性能与极低开销（v2.2.0 Hyper-Speed Core）**：
  - **增量流式 Markdown 分块与 LRU 语法高亮缓存**：长回复按安全块边界拆分为独立 `RepaintBoundary` 缓存块，流式输出仅重绘末尾尾块；96 项 LRU 语法缓存与未闭合代码块延迟着色彻底消除流式掉帧。
  - **精准 Riverpod `.select(...)` 隔离与零开销折叠卡片**：流式 Token 更新不触发顶栏、输入框、抽屉或任务条重建；折叠状态的工具调用卡片与思考块零 JSON 格式化、零富文本布局；会话列表与分组结果按天缓存并采用 `ListView.builder` 虚拟化渲染。
  - **后台 Isolate 解码与端到端 `TCP_NODELAY`**：启用 `dsh_client` 后台 Worker Isolate 卸载会话列表、模型目录与 Provider 元数据的 HTTP/JSON 解码；SSH 远端与本地转发双端启用 `TCP_NODELAY` 消除 Nagle 延迟抖动。
  - **本机运行时多核提速与 Node 24 字节码编译缓存**：按 CPU 核数自适应 4 线程并行 XZ 解压、路径规范化缓存加速 25,000+ 文件 tar 解包（软链安全实时失效）、启用 Node 24 原生 `NODE_COMPILE_CACHE` 提速热启动与休眠唤醒，6 GB 以上大内存机型释放完整 V8 TurboFan JIT 与 4 线程 libuv 线程池，并开启 R8 全量优化与资源压缩。
  - 本机引擎支持后台闲置 3 分钟 / 切换远程主机 15 秒自动休眠，按轮次持有 `PARTIAL_WAKE_LOCK`，设置页内置 **Check for Updates**（SemVer 2.0.0）与持久化 Release Keystore 无痛升级。

## 下载与安装

系统要求：**Android 8.0（API 26）及以上**，64 位 **`arm64-v8a`** 设备。

1. 前往 [GitHub Releases](https://github.com/mjyoke1111/dsh-Go/releases) 下载最新正式版本（如 `v2.2.0`）的 `dsh-feather-v<version>-android-arm64.apk` 及 `SHA256SUMS.txt` 校验文件。
2. 应用包名为 `io.github.mjyoke1111.dsh_feather`（应用名 `DSH Feather`），使用持久化 Release 密钥签名，可直接覆盖升级并可与官方 DSH Go 共存。
3. 打开应用即可：
   - **远程模式**：点击顶部主机栏或「Connect Remote / SSH Host」，填写 Direct HTTP / Launch URL 或 SSH Tunnel 参数，点击 **Test Connection** 验证通过后保存即可对话；
   - **本机模式**：点击「Install Local Engine (~148 MB)」按需下载并校验 `runtime-arm64-v8a-r15` 运行时，随后在 Settings 配置 DeepSeek API Key 或自定义 OpenAI/Anthropic 兼容 Provider。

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

# 2. 构建本机 PRoot / Tawcroot 辅助二进制（约 0.25 MB，放至 runtime/out*/jniLibs）
bash runtime/build-runtime.sh arm64-v8a

# 3. 一键执行静态分析、Flutter + Kotlin 单测、R8 + 符号剥离 Release APK 构建与 6 权限审计
bash tooling/build-feather.sh --out dist/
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
| `runtime/` | Android Linux 运行时构建脚本（`runtime-arm64-v8a-r15`）、PRoot/Tawcroot 与引擎补丁 |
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
