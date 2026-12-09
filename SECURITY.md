# 安全政策（Security Policy）

[English](SECURITY.en.md) · [项目官网](https://mjyoke1111.github.io/dsh-Go/) · [项目首页](README.md)

请勿在公开 Issue、评论或 Pull Request 中提交漏洞利用细节、API Key、登录令牌、SSH 私钥、真实用户数据或未脱敏日志。

## 支持的版本

| 版本 | 安全更新支持 |
| --- | --- |
| `v3.1.x`（最新正式版） | ✅ 支持 |
| `v3.0.x` | ⚠️ 请升级至最新 `v3.1.x`（持久化签名可无缝覆盖安装） |
| `v2.0.x` – `v2.7.x` | ⚠️ 请升级至最新 `v3.1.x`（持久化签名可无缝覆盖安装） |
| 传统 `v1.x` / `app/` | ❌ 不再维护 |

## 如何私密报告漏洞

本仓库已启用 GitHub **Private Vulnerability Reporting**：

1. 打开仓库的 [**Security Advisories**](https://github.com/mjyoke1111/dsh-Go/security/advisories/new) 页面，点击 **Report a vulnerability** 提交私密报告。
2. 如无法访问该入口，可先开一个**不含任何漏洞细节**的公开 Issue 询问私密联系方式，等待维护者响应后再传递细节。

## 报告建议包含的信息

- DSH Feather 版本号（见 **Settings › About**）及涉及的提交或组件（`feather/`、`packages/dsh_client/`、`packages/dartssh2/`、`feather_crypto.{h,c}`、`libfeather_extract.so` / `libfeather_crypto.{so,dll}`、`site/feather/` 或 `runtime/`）。
- 平台与系统版本（Android `arm64-v8a` / Linux / macOS / Windows / iOS）与连接模式（`Local Engine`、`SSH Tunnel` 或 `Direct HTTP`）。
- 安全影响、前置条件与最小复现步骤（请使用虚构测试凭据与脱敏日志）。
- 如怀疑自己的真实 API Key、Token 或 SSH 私钥已泄露，请优先在对应服务商处吊销并轮换。

## DSH Feather 安全边界说明

- **6 项最小权限**：合并后的 Android 清单严格限制在 6 项必要权限并配合 `tools:node="remove"` 防护，彻底剥离无障碍、悬浮窗、录屏、相机、麦克风、位置及全盘存储权限（由 `tooling/check_repo_health.py` 与构建 `aapt2` 门禁双重审计）。
- **跨平台凭据加密**：Android 经 Keystore **AES-256-GCM** 在后台线程加密存储；iOS 经 **Apple CryptoKit + Keychain** 加密存储；Linux / macOS / Windows 经 Fail-Closed **AES-256-GCM 密钥文件（POSIX `0600` 权限与父目录符号链接强校验）**加密存储，绝不静默回退明文；加密 PEM 私钥口令仅用于本地解钥，永不发送到远程密码认证回调。
- **原生 C11 密码与传输完整性校验**：零依赖原生 C11 密码核心（`feather_crypto.{h,c}`，导出 43 符号：AES-GCM v1/v2、ChaCha20-Poly1305、AES-CTR、SHA-256/512、HMAC-SHA256/512、融合 ETM、恒定时间 X25519）采用恒定时间标签校验与敏感内存清零（`feather_buf_wipe_free` / `feather_buf_wipe_free_auto`），在嵌入与独立双模式下强制通过 ASan + UBSan + LSan；SSH 连接启用 **TOFU 主机指纹钉扎与 MITM 拦截**；按需下载的 Schema-2 运行时包强制 HTTPS（阻断降级）并经原生 C **单遍融合 FIPS 180-4 SHA-256** 与 `O_NOFOLLOW` 防 Tar-Slip / 符号链接越界校验。
- **静态官网与供应链安全**：官网（`site/feather/`）采用严格零内联 CSP、零外部运行时 CDN/字体/统计资源，经 `site/feather/scripts/check-site.mjs` 与 `site.test.mjs` 校验后通过 commit-SHA 钉死的 `.github/workflows/pages.yml` 或精确镜像的 `gh-pages` 分支发布至 GitHub Pages，与上游未启用的 `site/home/` 完全隔离；`.github/dependabot.yml` 每周巡检 Actions 与 Pub 依赖更新。
- **使用范围**：请仅在自有设备与获授权环境中复现问题；本机运行 Agent 引擎仍会将模型请求发送至你配置的第三方 LLM API 服务商。

## 响应与披露

维护者将在私密渠道内核实复现、评估影响并协调修复发布与公开披露时间。本项目为社区开源维护，不设固定 SLA 或赏金计划。
