<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<h1 align="center">DSH Feather</h1>

<p align="center">
  <b>Inspired by DeepSeek Harness</b><br>
  轻量高效的 Android 移动客户端：内置本机 Linux / Node.js / DSH 运行时，也支持 SSH 与 DSHarness Remote 远程主机。
</p>

<p align="center">
  <a href="https://github.com/mjyoke1111/dsh-Go/releases"><img alt="Android 8+" src="https://img.shields.io/badge/Android-8%2B-0F766E?style=flat-square&logo=android&logoColor=white&labelColor=1F2937"></a>
  <a href="LICENSE"><img alt="许可证 AGPL-3.0" src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF%E8%AF%81-AGPL--3.0-0F766E?style=flat-square&labelColor=1F2937"></a>
  <a href="CREDITS.md"><img alt="上游署名 ccch1mneyyy/dsh-Go" src="https://img.shields.io/badge/Upstream-ccch1mneyyy%2Fdsh--Go-2B3245?style=flat-square&labelColor=1F2937"></a>
</p>

> [!NOTE]
> **项目说明与上游署名**：**DSH Feather**（`mjyoke1111/dsh-Go`）是基于上游 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)（原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)）构建的独立 **AGPL-3.0** 衍生版本，底层运行并连接开源的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)。
> 本项目使用独立的应用包名（`io.github.mjyoke1111.dsh_feather` / 开发版 `io.github.mjyoke1111.dsh_feather.dev`）和原创 AGPL-3.0 品牌与图标素材，可与官方 DSH Go 并存安装、数据完全隔离。详见 [CREDITS.md](CREDITS.md)、[ASSETS.md](ASSETS.md)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [CHANGELOG.fork.md](CHANGELOG.fork.md)。

## 为什么做 DSH Feather

DSH Feather 专注于**低内存、低耗电、克制冷静的移动端体验**，在保留本机与远程 DeepSeek Harness 核心能力的同时，精简重度视觉与常驻开销：

- **低内存与省电核心**：
  - **本机引擎智能休眠**：进入后台闲置 3 分钟或切换到远程主机 15 秒后自动停止空闲本机引擎（有进行中的对话或子代理时绝不中断），回到本机前景时透明恢复。
  - **按轮次持有 WakeLock**：本机与远程前台服务仅在安装、启动或对话运行期间持有 CPU `PARTIAL_WAKE_LOCK`，空闲时立即释放。
  - **更低 GPU 与内存占用**：默认关闭重度高斯模糊与流动动效，限制图片解码缓存上限（`24 MiB / 40 张`）并在后台或内存吃紧时主动回收，收紧本机 Node.js V8 堆内存与 libuv 线程池上限，并对流式输出做自适应合并刷新。
  - **零等待冷启动**：跳过 4.3 秒开屏动画，主界面就绪后立即进入对话。
- **完整的本机与远程 DSH 能力**：
  - **本机运行**：在 App 内安装 Ubuntu、Node.js 与 DSH 运行环境，无需 Root 或另装 Termux。
  - **远程连接**：通过 SSH 或李国宝老师开发的 [DSHarness Remote](https://github.com/liguobao/ds-harness-remote)（MIT）连接电脑或服务器上的 DSH。
  - **对话、工具与工作区**：模型切换、插话与排队、推理/工具步骤折叠、文件与图片附件、语音输入、原生插件界面以及本机网页模式切换。
  - **手机操控**：按需授权后，让本机引擎读取屏幕、点击与输入，保留三档确认与敏感操作保护，随时可暂停或停止。
  - **自适应布局与双语**：支持竖屏手机、横屏与平板，内置中文与英文界面、多套主题配色及分享卡/端到端加密回放链接。

功能随主机和连接方式不同；详见[本机引擎与远程主机](docs/guide/zh/03-engine-hosts.md)与[使用指南](docs/guide/README.md)。

## 下载与安装

系统要求：**Android 8.0（API 26）及以上**（64 位 `arm64-v8a` 手机为主，模拟器支持 `x86_64`；不提供 32 位 ARM 构建）。

1. 前往 [GitHub Releases](https://github.com/mjyoke1111/dsh-Go/releases) 下载最新 `arm64` APK（例如 `dsh-feather-dev-<version>-arm64.apk`）及对应的 `SHA256SUMS.txt` 校验文件。
2. 包名说明：
   - 正式包：`io.github.mjyoke1111.dsh_feather`（应用名 `DSH Feather`）
   - 开发测试包：`io.github.mjyoke1111.dsh_feather.dev`（应用名 `DSH Feather Dev`，青绿色图标，可与正式版及官方 DSH Go 并存安装）
3. 首次启动可选择在手机上准备内置运行环境（预留约 1 GB 空间），或直接连接远程主机（无需安装本机环境）。
4. 为所选主机配置模型提供方与凭据后即可开始对话。

> 提示：本地引擎默认使用 PRoot 兼容启动，当前 Android 构建面向 APK 侧载而非 Google Play。不同签名的安装包不能直接覆盖安装，升级前请确认签名一致并备份重要数据。

## 数据、权限与免责声明

DSH Feather 是社区维护的非官方项目，**与 DeepSeek 官方无任何关联，也不代表 DeepSeek**。使用前请了解：

- **模型与第三方服务**：运行在手机上的是 DSH 引擎，模型请求仍发往你配置的模型提供方，按你的账户条款计费并需要联网。
- **工具与手机操控风险**：本机或远程主机上的命令执行、文件修改及手机操控会产生真实影响，请保留默认确认与敏感保护，谨慎授权，切勿让 AI 无人值守执行不可逆或高风险操作（详见[手机操控指南](docs/guide/zh/04-phone-control.md)）。
- **无担保声明**：在适用法律允许的范围内，本软件按“现状”提供，详见 [LICENSE](LICENSE) 第 15–17 条。

## 从源码构建

以下流程面向 **Linux x86_64**（JDK 17、Flutter 3.47.7、Dart `^3.13.5` 与 Android SDK/NDK）：

```bash
git clone https://github.com/mjyoke1111/dsh-Go.git
cd dsh-Go

bash tooling/setup-toolchain.sh
source tooling/env.sh
flutter --version
java -version

bash runtime/build-runtime.sh arm64-v8a
# 构建 DSH Feather 正式包（不含专有 Live2D 伙伴包）
DSH_BETA_TOKEN_FILE= bash tooling/build-apk.sh --no-companion -f arm64 --keep-daemon

# 构建可并存安装的 DSH Feather Dev 开发包
DSH_BETA_TOKEN_FILE= bash tooling/build-apk.sh --dev --no-companion --no-star -f arm64 --keep-daemon
```

产物位于 `app/build/app/outputs/flutter-apk/`（`--dev` 构建会额外输出 `dsh-feather-dev-<version>-arm64.apk`）。若需仅预览构建命令而不编译，可运行：

```bash
DSH_BETA_TOKEN_FILE= bash tooling/build-apk.sh --dev --dry-run -f arm64
```

未配置 `app/android/key.properties` 时，本地 release 构建默认使用 debug 签名；请勿将签名密钥提交到仓库。

## 仓库目录

| 路径 | 内容 |
| --- | --- |
| `app/` | Flutter 界面、Android Kotlin 原生实现与开发中的 iOS 工程 |
| `packages/dsh_client/` | DSH Web API 的 Dart 客户端 |
| `packages/dsh_remote/` | DSH Remote 的 Dart 客户端 |
| `runtime/` | Android Linux 运行时构建脚本、引擎补丁与 App 桥接 |
| `sdk/plugin-kit/` | 原生插件作者工具包（MIT） |
| `examples/plugins/` | 插件示例（MIT） |
| `docs/guide/`、`docs/plugins/` | 用户指南与插件开发文档 |
| `tooling/` | 工具链、Android APK 构建与验证脚本 |

## 许可证与致谢

本项目源码遵循 **[GNU AGPL-3.0](LICENSE)**；`sdk/` 与 `examples/` 保持 **MIT**。所有非 AGPL 的上游品牌与吉祥物美术素材均已移除并替换为原创 AGPL-3.0 的 DSH Feather 素材，详见 [ASSETS.md](ASSETS.md)。

- **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)**（原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)）：DSH Feather 的上游代码库（AGPL-3.0）。
- **[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)**：DSH Feather 运行和连接的开源 Agent 引擎（Inspired by DeepSeek Harness）。
- **[ds-harness-remote](https://github.com/liguobao/ds-harness-remote)**（MIT）：远程主机连接协议与实现致谢。
- 完整的上游署名与第三方组件许可清单见 [CREDITS.md](CREDITS.md) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

<p align="center"><sub>DSH Feather 是社区开发的非官方客户端，灵感源自 DeepSeek Harness，与 DeepSeek 没有关联，也不代表 DeepSeek。DeepSeek 名称与标识归其所有者所有。</sub></p>
