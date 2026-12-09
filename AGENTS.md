# AGENTS.md

dsh-Go（本 Fork 为 **DSH Feather**，`mjyoke1111/dsh-Go`，官网 [https://mjyoke1111.github.io/dsh-Go/](https://mjyoke1111.github.io/dsh-Go/)）是 DeepSeek Harness 的跨平台原生客户端：当前主工程为 **DSH Feather `v3.1.0`**（`feather/`：Android / Linux / macOS / Windows / iOS 极简 Flutter 客户端 + 43 符号零依赖 C11/SIMD 硬件加速 SSH 加密 `feather_crypto.{h,c}` + 6 权限 Android 宿主 + 按需 Schema-2 分层本机运行时 `runtime-arm64-v8a-r17`），同时保留继承自上游的传统完整版 `app/`（含 PRoot 与鸿蒙 ArkTS 宿主 `app/ohos/`，引擎跑在 App 进程内的 Node 里，见 [docs/architecture.md §3B](docs/architecture.md)）。改动前先读 [CONTRIBUTING.md](CONTRIBUTING.md)（贡献与验证契约）与 [feather/README.md](feather/README.md)。

## 当前已发布基线与跨环境续接（v3.1.0）

无论从任何机器、终端或新会话拉取本仓库继续开发，以下均为当前已验证真源：

- **发布版本与产物**：[`v3.1.0`](https://github.com/mjyoke1111/dsh-Go/releases/tag/v3.1.0)（`feather/pubspec.yaml`: `3.1.0+1`，发布标签钉死至 40 位提交 SHA `9b4080e01b2c7b94b04f266fb1575e6c10cd7d72`）：
  - Android ARM64 签名 APK（`12.10 MB`，`12,684,913 B`，严格 6 项最小权限，`libfeather_extract.so` `81.2 KB` 压缩并导出 43 个 `T feather_*` 符号，40 轮 Zopfli，Play-Protect 清洁）。
  - Linux x86_64 可重定位桌面压缩包（`13.78 MB`，`14,446,447 B`，含 `94 KB` `lib/libfeather_crypto.so`、`0` 缺失 `ldd` 依赖，通过 Xvfb Impeller 冒烟验证）。
  - Android 按需分层运行时：[`runtime-arm64-v8a-r17`](https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r17)（`dsh 0.2.2-rc.1`、`Node 24.22.1`、Ubuntu 24.04.5；13 项 Schema-2 常量由 `tooling/check_feather_contract.py` 强制双端同步）。
  - 全量自动化验证基线：**1,672 / 1,672 通过（0 失败，0 严格分析告警）**；详见 [CHANGELOG.fork.md](CHANGELOG.fork.md) 与 [README.md](README.md)。
- **发布签名与 GitHub Releases 契约**：
  - Android 正式包固定包名 `io.github.mjyoke1111.dsh_feather`（`DSH Feather`），必须使用维护者仓库外的持久化 RSA-2048 Keystore（经本地未跟踪的 `feather/android/key.properties` 注入，切勿提交 `*.jks` 或 `key.properties`）以保证覆盖升级。
  - GitHub Release 的 `target_commitish` 必须使用完整 40 位提交 SHA，并随版本发布统一 `SHA256SUMS.txt`。
- **CI/CD 与 GitHub Pages 实际部署路径**：
  - [`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml) 与 [`.github/workflows/pages.yml`](.github/workflows/pages.yml) 在 `main` 上保持就绪；**若当前仓库/账号的 GitHub Actions 处于禁用状态（dispatch 返回 `HTTP 422`）**，则构建与审计在本地/远端 Linux 环境通过 `tooling/build-feather.sh --strict` 与 `tooling/package-linux.sh` 执行，且 **GitHub Pages 由 `gh-pages` 分支根目录直接托管 `site/feather/public/` 的精确镜像**。修改 `site/feather/public/` 后须同步更新 `gh-pages` 分支并验证线上字节一致（步骤见 [site/feather/README.md](site/feather/README.md)）。
- **已知延后项 / 后续方向**：
  - macOS / Windows / iOS 原生签名二进制发布包需对应 Apple/Windows 构建机（或启用 GitHub Actions 后由 `feather-ci.yml` 自动产出）；目前三端 Runner 与 43 符号原生加密编译配置已就绪并支持源码构建。
  - Android / iOS 真机实测（覆盖升级、后台保活、触控与不同厂商 ROM）仍需真机验证。
  - GitHub Dependabot 对继承自上游的传统 `app/` 与 `runtime/locks/` 锁文件可能报告告警；`feather/`、`packages/` 与 `site/feather/` 为当前主维护面。

## 仓库布局

```
feather/                     DSH Feather v3 主工程：多平台 Flutter 客户端（Android/Linux/macOS/Windows/iOS）、6 权限 Android 工程、C11 硬件加密（feather_crypto.{h,c}）与 Zstd 提取器
packages/dsh_client/         纯 Dart 客户端：HTTP/SSE、mux、后台解码 Isolate、会话导出/检索与删除 API
packages/dartssh2/           内置纯 Dart + C11/FFI 硬件加速 SSH-2.0 客户端与本地端口转发
site/feather/                DSH Feather v3 原创 AGPL-3.0 官方静态站点（部署至 https://mjyoke1111.github.io/dsh-Go/）
docs/brand/                  DSH Feather 原创 AGPL-3.0 品牌视觉套件（SVG 源文件与渲染图）
runtime/                     打补丁的 DSH 引擎运行时（Schema-2 分层 rootfs、PRoot / Tawcroot 辅助二进制与构建脚本）
runtime/bridge/dsh-go-bridge/  App ↔ 引擎的 HTTP 桥（/dsh-go/v1/*，含会话删除路由）
runtime/patches/             引擎补丁及其 pins.json（补丁与版本钉死，targetSets 分 android / ohos）
tooling/                     DSH Feather 构建/打包/审计脚本（build-feather.sh、package-linux.sh、check_feather_contract.py、check_repo_health.py、prune_flutter_assets.py、recompress_apk_zopfli.py）与传统脚本
app/                         继承自上游的传统完整版 Flutter App（v1 参考）：原生界面、Riverpod 状态、l10n、手机操控
app/lib/l10n/parts/          传统 v1 界面文案的中英文 ARB 输入
app/ohos/                    鸿蒙 ArkTS 宿主工程（Android 不读）
packages/dsh_remote/         远程传输：WebRTC / LAN / TURN / 中继（传统 v1 依赖）
runtime/ohos/                鸿蒙本机引擎：Node 宿主、虚拟进程、生命周期、运行时组成
sdk/plugin-kit/              插件 SDK（MIT）
site/home/                   继承自上游的非 AGPL 展示页源码（禁止修改、打包或发布）
docs/                        架构、发布、路线图、用户指南（鸿蒙版在 docs/guide/harmony/，设计在 docs/design/harmonyos/）
```

## 命令

按改动面选择验证，在 PR/报告里写实际执行的命令和结果。完整说明见 [CONTRIBUTING.md](CONTRIBUTING.md)。

```bash
# DSH Feather v3 主工程（优先）
python3 tooling/check_repo_health.py                               # 契约 + GitHub YAML + 文档外链 + 6 权限清单 + LICENSE + Pages 站点全量健康检查
python3 -m unittest tooling/test_check_repo_health.py              # 仓库健康检查单元测试（全量 Python 套件：python3 -m unittest tooling/test_*.py runtime/tests/test_direct_inventory.py）
gcc -std=c11 -O3 -shared -fPIC -DFEATHER_CRYPTO_STANDALONE=1 \
  -Wall -Wextra -Werror -fvisibility=hidden \
  feather/android/app/src/main/cpp/feather_crypto.c -o /tmp/libfeather_crypto.so
(cd feather && flutter pub get && flutter analyze && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so flutter test --reporter expanded)
(cd feather/android && ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true --no-daemon)
bash tooling/build-feather.sh --strict --out dist/                 # 13 项 Schema-2 契约核验 + 并行单测 + 混淆剥离 APK + Zopfli + 严格 6 权限/体积审计
bash tooling/package-linux.sh --out dist-linux                     # 确定性 Linux x64 桌面归档打包 + ldd/符号/sqlite3 审计

# 原生 C11 提取器与加密核心（嵌入 + 独立双模式，ASan + UBSan + LSan）
(cd feather/android/app/src/main/cpp && \
  gcc -std=c11 -O1 -g -fsanitize=address,undefined,leak -fno-omit-frame-pointer \
    -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -DZSTD_DISABLE_ASM=1 -c zstddeclib.c -o /tmp/zstddeclib.o && \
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

# 官网与共享 Dart 包
node site/feather/scripts/check-site.mjs && node --test site/feather/tests/site.test.mjs
(cd packages/dsh_client && dart pub get && dart analyze && dart test)
(cd packages/dartssh2 && dart pub get && dart analyze && FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so dart test)

# 传统 v1 参考工程与运行时脚本
(cd app && flutter pub get && flutter analyze && flutter test)     # 传统 v1 Flutter 应用
(cd packages/dsh_remote && dart pub get && dart analyze && dart test)
(cd sdk/plugin-kit && npm install && npm test)
node --test runtime/tests/*.test.mjs                               # 引擎桥/补丁测试
python3 app/tool/l10n_merge.py --check                             # 文案生成检查
python3 app/tool/guide_sync.py --check                             # 用户指南同步检查
tooling/build-apk.sh --build-name <x.y.z>                          # 构建传统 v1 APK
tooling/ohos/check-arkts.sh --sdk <OpenHarmony SDK> --hms-stubs    # 鸿蒙严格 ArkTS 编译
bash tooling/ohos/run-gates.sh --config <inputs.json> --out <dir>  # 鸿蒙全量门禁（tooling/ohos/GATES.zh.md）
```

DSH Feather v3 的活跃 CI/CD 与 SemVer 多平台发布工作流为 [`.github/workflows/feather-ci.yml`](.github/workflows/feather-ci.yml)（并行执行带实时 `FEATHER_CRYPTO_LIB` 的 `dart-verify`、`node-runtime-verify`、`kotlin-verify`、`build-apk`、`build-linux`、`build-macos`、`build-windows`、`build-ios-unsigned` 以及统一多平台 `release` 发布）；官网静态校验与 GitHub Pages 自动部署由 [`.github/workflows/pages.yml`](.github/workflows/pages.yml) 负责；每周依赖安全更新由 [`.github/dependabot.yml`](.github/dependabot.yml) 管理。上游 `.github/workflows/{ci,ios-*,ohos-*,pr-gate,release-apk,runtime,tawcroot-compat,goldens,phone-delay-benchmark}.yml` 均已按 `github.repository == 'ccch1mneyyy/dsh-Go'` 门控，不在本 Fork 自动触发；`.github/workflows/fork-android-apk.yml` 仅保留手动 `workflow_dispatch` 供传统 v1 参考使用。CI 不碰真机和真实账号，绿了不等于手机上没问题。

## 硬规则

### Fork 隔离、许可与 PR 政策（最高优先级）

- **禁止向上游 `ccch1mneyyy/dsh-Go` 创建外部 PR**（上游不接受任何外部 PR）；所有 DSH Feather 开发与维护留在 `mjyoke1111/dsh-Go`。
- **禁止替用户创建或合并 PR**，除非用户在当次对话里明确要求。
- **禁止修改根目录 `LICENSE`（GNU AGPL-3.0 原文）或上游非 AGPL 遗留目录 `site/home/`**；DSH Feather 官网与品牌素材统一维护在 `site/feather/` 与 `docs/brand/`。

### 源码、生成物与运行时补丁

- 不手改生成物：`app/build/`、`.dart_tool/`、生成的 l10n 产物等；改输入后运行对应生成器。
- 界面文案改 `app/lib/l10n/parts/*.arb`，中英文同步，再跑 `python3 app/tool/l10n_merge.py`；不要手改生成结果。
- 用户指南改 `docs/guide/`，再跑 `python3 app/tool/guide_sync.py`。鸿蒙版指南在 `docs/guide/harmony/`，功能在鸿蒙上有差异时两套都要改。
- 引擎补丁在 `runtime/patches/`：补丁文件与 `pins.json` 保持同步，不手改正被补丁覆盖的产物。新补丁要登记进 `pins.json` 的 `targetSets`（`android`、`ohos` 或两者），没登记的补丁 rtbuild 拒绝构建。
- 插件教学技能改 `sdk/plugin-kit/skill/` 或 SDK 对应输入，再跑 `node sdk/plugin-kit/scripts/sync-skill.mjs`。

### 行为与契约

- 客户端、桥接、插件协议的改动，同时检查另一端的调用方与向后兼容。
- 危险操作（删除会话、权限、凭据）以主机/引擎的实际回答为准，不用本地推断代替；失败要有稳定错误码，不静默吞掉。
- 界面文案中英两版同步（`app/lib/l10n/parts/*.arb` 与对应 `.en.arb`）。
- 双语文档同步：README、CONTRIBUTING、SECURITY、docs/guide 中英两版同步。

### 鸿蒙

- 鸿蒙和 Android 功能一致是目标，前端优先。能实现的功能走同一套 UI；做不到的才用 `androidSystemFeaturesProvider` / `operatingSystemProvider`（`app/lib/state/android_features.dart`）按功能隐藏，不全局放开或关闭，并在鸿蒙指南里写明替代。
- `androidSystemFeaturesProvider` 在鸿蒙和 iOS 上都是 false。只属于鸿蒙的分支判断 `operatingSystemProvider == 'ohos'`，不要用它的 false 代指鸿蒙。
- 鸿蒙改动不能改变 Android 的运行时字节和行为；门禁的 Android 对照（`android-targets`、`android-version-tree`）以 main 为基线。
- ArkTS 按严格模式写：for-of 变量显式类型、子类传给 `Error` 参数要 `as Error`、静态方法不用 `this`。改了 `app/ohos/` 就跑 `check-arkts.sh`。
- 签名材料（`.p12`、证书、profile）只放仓库外（`DSH_OHOS_SIGN`），不入库、不回显。

### 凭据与隐私

- 不记录、不回显、不持久化完整 API key、token、cookie、登录态。
- 诊断包和日志外发前人工检查；自动打码不能当成保证。

### Git 安全

- **每次开工前先拉平基线**：`git fetch origin main` 后把当前分支同步到最新 `origin/main`（能快进就 `git merge --ff-only`），检查、改动和开 PR 都在最新基线上做。不在落后 `main` 的分支上直接叠加任务——否则容易重复实现 `main` 已经修好的东西，白改一遍。
- 拉平前先处理未提交改动：自己的改动先备份（patch 或临时副本）再让分支快进；用户或其他任务的未提交改动不得丢弃、reset、stash 或覆盖，拉不平就停下来问。默认从最新 `origin/main` 建立隔离工作分支。
- 工作提交并合并后，必须清理本次创建的临时工作树与分支；清理前确认提交已合入目标、没有未保存或未推送的成果。不强制删除含改动的工作树，不删除其他任务的分支。
- 合并及清理后，再获取最新 `main`，在干净的主工作树内仅用 fast-forward 同步，并报告最终提交与未清理事项；主工作树有无关改动时保留并说明，不能为了制造“干净”而丢失工作。
- 只暂存明确路径，不用 `git add .` / `git add -A`。
- 未经要求不 commit、不 push、不打 tag、不发布。
- 不 force push `main` 或重写共享历史，除非用户在当前对话里明确要求；重写后必须重建受影响的分支与 PR。

### 真机验证

- Flutter widget 测试需要对应架构的 Flutter 引擎；只有桌面端（x86_64）而设备是 arm64 时，明确写"未运行"及原因。
- 手机操控、PRoot、直接启动、更新安装相关改动必须在真机上验证；桌面结果不能替代。
- 鸿蒙的系统能力（HMS、后台、通知、语音、卡片）只有真机能证明；`--hms-stubs` 只是让调用方编得过的非官方声明，编过不等于能用。

## 代码审查原则

审查 PR 或改动时，以**不引入新 Bug、最小必要改动、保持代码简洁**为核心：

1. **防止回归**：优先检查新增 Bug、竞态、资源泄漏、性能退化、兼容性问题，特别关注共享层（`packages/dsh_client`、bridge、runtime 补丁）对既有主机连接方式的影响。
2. **避免过度设计**：识别重复实现、无必要的抽象、冗余封装和过度防御性编程；只在存在更简单等效方案时报告，不误判必要的安全校验和错误处理。
3. **严格控制范围**：改动应围绕目标与关联 issue，不夹带无关重构、格式化、依赖升级或其他功能修改；必要的测试和文档同步除外。
4. **保证实质价值**：关注无效代码、重复逻辑、无意义拆分和缺乏有效断言的测试；不以代码行数或提交次数判断贡献，不推测贡献者动机。
5. **审查必须有据**：只报告本次改动引入的实质问题，说明具体位置、触发条件和实际影响，优先给最小修复建议。

### 过度防御也是缺陷（写代码时就按这个判）

防御不是越多越好。判断只有一条：**这个分支挡住的事情，真的会发生吗。**

- 只对能说出触发条件的失败加防御；说不出触发条件的分支删掉。
- 能用类型、单点入口或既有调用顺序保证的，不加运行时校验、不加兜底重试、不加多层状态机。
- 错误处理只有两种出口：可恢复的给出可执行结果，不可恢复的明确失败。不许静默吞、不许无限重试、不许为了「更安全」把功能锁死。
- 安全边界（权限、资源收尾、外部输入校验）该严就严，但必须留恢复路径：拒绝之后用户要走得回来，不能永久卡住。
- 新增的状态标记、门禁、握手，必须写清「谁置位、谁清除、清不掉会怎样」；写不清就别加。

### 先做最短能跑通的

- 需求没写的防护不加：多层重试、兜底回退、冗余校验、层层判空、功能开关。
- 不为自己造流程：冻结清单、签名台账、状态快照、验收报告，除非用户要求。
- 不建 v1 / v2 / final 这类并行目录；直接改原文件，历史交给 git。
- 出问题先读真实输出定位根因，不靠加重试掩盖；改一处就重跑确认，通过后再跑几次看稳定。
- 本节与上面硬规则冲突时以硬规则为准（Git 安全、外部 PR 政策、真机验证、双语同步）。

## 技能与流程

- 内部 PR：走 `.agents/skills/pr`（流程、模板、验证记录）。
- 代码审查：走 `.agents/skills/review`（证据优先，只报本次改动引入的实质问题）。
- 缺陷报告：`.agents/skills/bug`；安全审计：`.agents/skills/vuln-check`；大范围审计：`.agents/skills/audit`。

## 编辑本文件

`CLAUDE.md` 是指向 `AGENTS.md` 的符号链接；编辑真身。每条规则保持自包含，细节链接到权威文档。
