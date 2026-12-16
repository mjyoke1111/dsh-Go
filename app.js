(() => {
  'use strict';

  const STORAGE_LANG = 'dsh-feather-lang';
  const STORAGE_THEME = 'dsh-feather-theme';
  const PLATFORM_ORDER = ['android', 'linux', 'macos', 'windows', 'ios'];
  const TRUSTED_RELEASE_HOSTS = new Set([
    'github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  ]);
  const SAFE_ASSET_NAME_RE = /^[A-Za-z0-9._-]+$/;
  const SAFE_TAG_NAME_RE = /^[vV][0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?$/;
  const SAFE_SHA256_RE = /^[a-f0-9]{64}$/i;

  const I18N = {
    en: {
      pageTitle: 'DSH Feather · Ultra-lightweight multi-platform client inspired by DeepSeek Harness',
      skipToContent: 'Skip to content',
      ariaBrandHome: 'DSH Feather home',
      ariaPrimaryNav: 'Primary navigation',
      ariaLanguage: 'Language',
      ariaTheme: 'Color theme',
      ariaTargetPlatform: 'Target platform',
      ariaBenchmarkWorkload: 'Benchmark workload',
      ariaBenchmarkResults: 'Benchmark comparison results',
      ariaRuntimeMode: 'Runtime execution mode',
      ariaLayerBar: 'Base layer 89.63 MiB and Engine layer 73.26 MiB',
      ariaProjectLinks: 'Project links',
      altHeroStage: 'DSH Feather adaptive desktop split-pane, mobile chat canvas, native C11/SIMD crypto bars, and 6-permission shield overview',
      altArchitecture: 'DSH Feather system architecture connecting Flutter UI, Riverpod SWR cache, dsh_client worker isolate, dartssh2 C11/SIMD FFI, desktop host bridge, and Android Schema-2 runtime',
      navDownload: 'Download',
      navBenchmarks: 'Benchmarks',
      navSecurity: 'Security',
      navArchitecture: 'Architecture',
      themeLight: 'Light',
      themeDark: 'Dark',
      heroTitle: 'Native speed for DeepSeek Harness',
      heroCopy: 'A 12 MB multi-platform client with hardware SSH acceleration, six Android permissions, and on-demand local runtime.',
      heroCtaDefault: 'Download DSH Feather',
      heroCtaPlatform: {
        android: 'Download Android APK',
        linux: 'Download Linux x64 tarball',
        macos: 'Build for macOS',
        windows: 'Build for Windows',
        ios: 'Build for iOS',
      },
      downloadTitle: 'Get DSH Feather for your platform',
      downloadCopy: 'Signed binaries ship for Android and Linux x64 alongside full native source runners for macOS, Windows, and iOS. Every package verifies with SHA-256.',
      releaseFallbackStatus: 'Release v3.1.0',
      releaseHydratedStatus: 'Synced from GitHub Releases: {tag}',
      defaultAndroidSummary: 'Signed release APK with 6 minimal permissions, embedded ARMv8 hardware crypto, and on-demand Schema-2 local runtime.',
      defaultAndroidArch: 'arm64-v8a, Android 8.0+ (API 26+)',
      defaultAndroidEngine: 'On-demand Schema-2 r17 (~163 MB fresh, ~73 MB deltas)',
      defaultAndroidCredentials: 'Android Keystore AES-256-GCM',
      defaultAndroidCrypto: 'libfeather_extract.so (81.2 KB, 43 ARMv8 SIMD APIs)',
      defaultAndroidCta: 'Download Android APK',
      specArtifact: 'Package',
      specArchitecture: 'Target',
      specSize: 'Size',
      specRuntime: 'Local engine',
      specCredentials: 'Credentials',
      specCrypto: 'SSH crypto',
      allReleasesLink: 'Inspect release notes and checksums on GitHub',
      installCommandsLabel: 'Verify and install',
      sha256Label: 'SHA-256 digest',
      copyCommand: 'Copy command',
      copySha: 'Copy SHA-256',
      copiedCommand: 'Install command copied to clipboard.',
      copiedSha: 'SHA-256 digest copied to clipboard.',
      copyFailed: 'Clipboard access blocked. Select the text manually.',
      benchmarksTitle: 'Hardware-accelerated SSH and lean footprint',
      benchmarksCopy: 'A zero-dependency C11 crypto core dispatches at runtime to ARMv8 Crypto or x86_64 AES-NI over dart:ffi, falling back automatically to fast pure Dart.',
      benchTabAes: 'AES-128-GCM',
      benchTabChacha: 'ChaCha20-Poly1305',
      benchTabShaHmac: 'SHA-256 & HMAC',
      benchTabX25519: 'X25519 KEX',
      benchTabFootprint: 'APK Footprint',
      benchDefaultHeadline: 'Hardware-accelerated SSH tunnel crypto',
      benchDefaultMethodology: 'Verified v3.1.0 Colab measurements: x86_64 C11 8-way AES-NI reaches 3,765.9 MB/s (4,707x), end-to-end Dart FFI reaches 2,592.4 MB/s (3,107x vs PointyCastle 0.8 MB/s baseline), ARM64 C11 reaches 2,435.1 MB/s, and pure-Dart FastAesGcmCipher delivers 33.2 MB/s (41x).',
      benchAesC11: 'x86_64 C11 8-way AES-NI (4,707x)',
      benchAesFfi: 'End-to-End Dart FFI x86_64 (3,107x)',
      benchAesArm64: 'ARM64 Native C11 (AES/PMULL)',
      benchAesDart: 'Pure-Dart FastAesGcmCipher (41x)',
      benchAesBase: 'PointyCastle Baseline (1x)',
      securityTitle: 'Minimal permissions and fail-closed secrets',
      securityCopy: 'DSH Feather declares exactly six Android permissions, strips transitive plugin storage and camera claims at manifest merge time, and enforces the boundary with an aapt2 release gate.',
      colPermission: 'Android permission',
      colPurpose: 'Purpose',
      permInternet: 'Connects to remote DeepSeek Harness hosts, SSH tunnels, model APIs, and on-demand runtime archives.',
      permNetwork: 'Observes Wi-Fi and cellular transitions to trigger fast reconnects and resumable downloads.',
      permFgs: 'Keeps the local on-device engine and runtime downloads alive without background eviction.',
      permFgsSpecial: 'Declares the Android 14+ compliant special-use local developer runtime service type.',
      permNotify: 'Displays live local engine status with a one-tap stop control in the notification shade.',
      permWakeLock: 'Holds a partial wake lock only during active agent turns with automatic release on idle.',
      strippedTitle: 'Explicitly stripped high-risk permissions',
      strippedCopy: 'Accessibility services, system alert overlay windows, MediaProjection screen capture, location, camera, microphone, broad external storage access, unknown-source package installs, and usage statistics are removed via tools:node="remove" and verified on every build.',
      pillarAndroidTitle: 'Android Keystore',
      pillarAndroidCopy: 'Seals API keys and SSH secrets off the main thread with AES-256-GCM and fails closed without plaintext fallback.',
      pillarAppleTitle: 'Apple CryptoKit',
      pillarAppleCopy: 'iOS stores host credentials inside native Keychain items encrypted with Apple CryptoKit and bounded read-only lookup.',
      pillarDesktopTitle: 'Desktop POSIX 0600',
      pillarDesktopCopy: 'Linux, macOS, and Windows protect stored tokens in fail-closed AES-256-GCM keyfiles guarded by 0600 permissions and symlink checks.',
      pillarExtractTitle: 'Fused SHA-256 and O_NOFOLLOW',
      pillarExtractCopy: 'libfeather_extract.so hashes raw Zstandard streams in one pass with ARMv8 hardware SHA-256 and blocks Tar-Slip and symlink escapes.',
      archTitle: 'Layered local runtime without APK bloat',
      archCopy: 'One shared Flutter, Riverpod, and Dart client stack adapts to on-demand Android Schema-2 extraction or direct desktop host supervision.',
      archModeAndroid: 'Android Schema-2 runtime',
      archModeDesktop: 'Desktop host bridge',
      archAndroidTitle: 'Split-layer Zstandard rootfs for smaller incremental updates',
      archAndroidCopy: 'Fresh installs fetch Ubuntu 24.04 + Node.js 24.22.1 once as the cached Base layer, while future DeepSeek Harness releases only replace the Engine layer with atomic .old rollback.',
      layerBaseLabel: 'Base layer · 89.63 MiB',
      layerEngineLabel: 'Engine layer · 73.26 MiB',
      archStatFreshTitle: 'Initial on-demand runtime',
      archStatFreshCopy: '162.89 MiB fresh install streamed directly through ZSTD_DStream with zero duplicate flash copies, freeing 89.6 MiB of peak temporary space.',
      archStatDeltaTitle: 'Fast engine-only upgrades',
      archStatDeltaCopy: '73.26 MiB engine delta skips the cached base archive completely when SHA-256 matches, cutting download size by 55.5% and extraction time by 2.14x.',
      archStatLibTitle: 'Native extraction and crypto core',
      archStatLibCopy: '81.2 KB 16 KB ELF-aligned libfeather_extract.so unifies 6-thread DirFD LRU extraction, hardware SHA-256, and 43 SIMD SSH crypto APIs.',
      archDesktopTitle: 'Direct host supervision across Linux, macOS, and Windows',
      archDesktopCopy: 'Desktop builds skip rootfs downloads altogether. DesktopProcessRuntimeBridge launches and monitors your local dsh web binary directly while connecting over loopback with zero compression overhead.',
      archDeskProcTitle: 'Safe process lifecycle',
      archDeskProcCopy: 'Serialized startup, hardened command quoting, clean shutdown on exit, and Windows taskkill /T /F tree cleanup.',
      archDeskCryptoTitle: 'Desktop hardware crypto library',
      archDeskCryptoCopy: '94 KB standalone libfeather_crypto.so and feather_crypto.dll accelerate remote SSH tunnels via 8-way AES-NI, PCLMULQDQ, AVX2, SHA-NI, and X25519.',
      archDeskUiTitle: 'Adaptive workspace',
      archDeskUiCopy: 'Viewports at 900 px and wider expand a resizable split-pane sidebar with Ctrl/Cmd+K switching and two-tier Markdown rendering.',
      footerLicense: 'Released under GNU AGPL-3.0. Independent derivative of ccch1mneyyy/dsh-Go with 100% original AGPL-3.0 vector artwork.',
      footerDisclaimer: 'Inspired by DeepSeek Harness. Unofficial community client, not affiliated with or endorsed by DeepSeek.',
      footerGitHub: 'GitHub repository',
      footerReleases: 'Releases',
      footerDocs: 'Documentation',
      footerSecurity: 'Security policy',
      footerCredits: 'Upstream credits',
      footerUpstream: 'Upstream ccch1mneyyy/dsh-Go',
      footerHarness: 'DeepSeek Harness',
      footerAgpl: 'GNU AGPL-3.0',
      badgeDownloads: 'Total Downloads: 160+',
      badgeRelease: 'Latest Release: v3.1.0',
      badgeStars: 'GitHub Stars',
      badgeForks: 'GitHub Forks',
      badgeLicense: 'GNU AGPL-3.0',
    },
    zh: {
      pageTitle: 'DSH Feather · 受 DeepSeek Harness 启发的极速轻量跨平台原生客户端',
      skipToContent: '跳至正文',
      ariaBrandHome: 'DSH Feather 首页',
      ariaPrimaryNav: '主导航',
      ariaLanguage: '界面语言',
      ariaTheme: '外观主题',
      ariaTargetPlatform: '目标平台',
      ariaBenchmarkWorkload: '性能基准测试项',
      ariaBenchmarkResults: '性能基准对比结果',
      ariaRuntimeMode: '运行时执行模式',
      ariaLayerBar: '基础层 89.63 MiB 与引擎层 73.26 MiB 体积占比',
      ariaProjectLinks: '项目链接',
      altHeroStage: 'DSH Feather 自适应桌面分栏界面、移动端对话画布、原生 C11/SIMD 加密性能对比图与 6 项最小权限护盾总览',
      altArchitecture: 'DSH Feather 系统架构图：连接 Flutter 界面、Riverpod SWR 缓存、dsh_client 后台 Isolate、dartssh2 C11/SIMD FFI、桌面宿主机桥接与 Android Schema-2 运行时',
      navDownload: '下载',
      navBenchmarks: '性能基准',
      navSecurity: '权限与安全',
      navArchitecture: '系统架构',
      themeLight: '浅色',
      themeDark: '深色',
      heroTitle: '极速轻量的 DeepSeek Harness 原生客户端',
      heroCopy: '仅 12 MB 的跨平台原生客户端，内置硬件 SSH 加速、6 项最小 Android 权限与按需本机运行时。',
      heroCtaDefault: '下载 DSH Feather',
      heroCtaPlatform: {
        android: '下载 Android APK',
        linux: '下载 Linux x64 压缩包',
        macos: '获取 macOS 构建指引',
        windows: '获取 Windows 构建指引',
        ios: '获取 iOS 构建指引',
      },
      downloadTitle: '选择你的平台下载或构建',
      downloadCopy: '提供 Android 与 Linux x64 签名发布包，并附带 macOS、Windows 与 iOS 完整原生工程，全部产物支持 SHA-256 校验。',
      releaseFallbackStatus: '发布版本 v3.1.0',
      releaseHydratedStatus: '已同步 GitHub Releases：{tag}',
      defaultAndroidSummary: '签名发布 APK，仅需 6 项最小权限，内置 ARMv8 硬件加密与按需拉取的 Schema-2 分层本机运行时。',
      defaultAndroidArch: 'arm64-v8a，Android 8.0+ (API 26+)',
      defaultAndroidEngine: '按需拉取 Schema-2 r17（首次约 163 MB，增量约 73 MB）',
      defaultAndroidCredentials: 'Android Keystore AES-256-GCM',
      defaultAndroidCrypto: 'libfeather_extract.so（81.2 KB，43 个 ARMv8 SIMD 接口）',
      defaultAndroidCta: '下载 Android APK',
      specArtifact: '交付产物',
      specArchitecture: '目标平台',
      specSize: '体积',
      specRuntime: '本机引擎',
      specCredentials: '凭据存储',
      specCrypto: 'SSH 硬件加密',
      allReleasesLink: '在 GitHub 查看完整发布说明与校验和',
      installCommandsLabel: '校验与安装命令',
      sha256Label: 'SHA-256 摘要',
      copyCommand: '复制命令',
      copySha: '复制 SHA-256',
      copiedCommand: '已复制安装命令到剪贴板。',
      copiedSha: '已复制 SHA-256 摘要到剪贴板。',
      copyFailed: '剪贴板权限受限，请手动选中复制。',
      benchmarksTitle: '硬件加速 SSH 加密与极致轻量体积',
      benchmarksCopy: '零外部依赖的 C11 密码核心在运行时动态分派 ARMv8 Crypto 或 x86_64 AES-NI，通过 dart:ffi 零拷贝调用，并自动回退至高速纯 Dart 引擎。',
      benchTabAes: 'AES-128-GCM',
      benchTabChacha: 'ChaCha20-Poly1305',
      benchTabShaHmac: 'SHA-256 与 HMAC',
      benchTabX25519: 'X25519 密钥交换',
      benchTabFootprint: '安装包体积',
      benchDefaultHeadline: '硬件加速的 SSH 隧道加密吞吐',
      benchDefaultMethodology: 'v3.1.0 Colab 实测数据：x86_64 原生 C11 8 路 AES-NI 达 3,765.9 MB/s（4,707 倍），端到端 Dart FFI 达 2,592.4 MB/s（较 PointyCastle 0.8 MB/s 基线提速 3,107 倍），ARM64 原生 C11 达 2,435.1 MB/s，纯 Dart FastAesGcmCipher 回退达 33.2 MB/s（41 倍）。',
      benchAesC11: 'x86_64 原生 C11 8 路 AES-NI（4,707 倍）',
      benchAesFfi: '端到端 Dart FFI x86_64（3,107 倍）',
      benchAesArm64: 'ARM64 原生 C11（AES/PMULL）',
      benchAesDart: '纯 Dart FastAesGcmCipher（41 倍）',
      benchAesBase: 'PointyCastle 原始基线（1 倍）',
      securityTitle: '严格六项最小权限与失败关闭凭据保护',
      securityCopy: 'DSH Feather 仅声明 6 项必要 Android 权限，在清单合并阶段主动剔除插件传递的存储与相机权限，并在发布构建中执行 aapt2 强制门禁。',
      colPermission: 'Android 权限',
      colPurpose: '用途说明',
      permInternet: '用于连接远程 DeepSeek Harness 主机、SSH 隧道、模型 API 及按需下载运行时包。',
      permNetwork: '监听 Wi-Fi 与蜂窝网络切换，触发快速重连与断点续传。',
      permFgs: '在运行本机引擎与下载运行时期间维持前台服务，防止后台被系统回收。',
      permFgsSpecial: '符合 Android 14+ 规范地声明本地开发运行时特殊用途前台服务。',
      permNotify: '展示本机引擎运行状态，并提供通知栏一键停止控制。',
      permWakeLock: '仅在活跃 Agent 轮次期间持有部分唤醒锁，空闲后自动释放。',
      strippedTitle: '彻底剔除的高风险权限',
      strippedCopy: '无障碍服务、悬浮窗绘制、MediaProjection 录屏、定位、相机、麦克风、外部存储全盘读写、安装未知来源应用与使用情况统计均通过 tools:node="remove" 移除并在每次构建校验。',
      pillarAndroidTitle: 'Android Keystore',
      pillarAndroidCopy: '在后台线程使用 AES-256-GCM 加密 API 密钥与 SSH 凭据，异常时严格失败关闭，绝不回退明文。',
      pillarAppleTitle: 'Apple CryptoKit',
      pillarAppleCopy: 'iOS 端通过原生 Keychain 与 Apple CryptoKit 加密保护远程主机凭据，并限制只读查询路径。',
      pillarDesktopTitle: '桌面端 POSIX 0600',
      pillarDesktopCopy: 'Linux、macOS 与 Windows 使用受 0600 权限与符号链接校验保护的 AES-256-GCM 密钥文件存储凭据。',
      pillarExtractTitle: '融合 SHA-256 与 O_NOFOLLOW',
      pillarExtractCopy: 'libfeather_extract.so 在单遍流式解压内执行 ARMv8 硬件 SHA-256 校验，并拦截 Tar-Slip 与符号链接越界。',
      archTitle: '按需分层本机运行时，拒绝安装包膨胀',
      archCopy: '统一的 Flutter、Riverpod 与 Dart 客户端栈按平台无缝适配 Android Schema-2 分层解压或桌面宿主机进程托管。',
      archModeAndroid: 'Android Schema-2 运行时',
      archModeDesktop: '桌面宿主机桥接',
      archAndroidTitle: '双层 Zstandard 根文件系统，显著缩减后续增量更新',
      archAndroidCopy: '首次安装一次性缓存 Ubuntu 24.04 + Node.js 24.22.1 基础层，后续 DeepSeek Harness 升级仅替换引擎层并保留 .old 原子回滚能力。',
      layerBaseLabel: '基础层 · 89.63 MiB',
      layerEngineLabel: '引擎层 · 73.26 MiB',
      archStatFreshTitle: '按需拉取的初始本机运行时',
      archStatFreshCopy: '首次安装 162.89 MiB，通过 ZSTD_DStream 流式直解且零重复落盘拷贝，峰值临时存储占用减少 89.6 MiB。',
      archStatDeltaTitle: '极速引擎层增量升级',
      archStatDeltaCopy: '引擎增量包仅 73.26 MiB，基础层 SHA-256 匹配时直接跳过下载，升级流量降低 55.5%，解压提速 2.14 倍。',
      archStatLibTitle: '原生流式解压与密码核心',
      archStatLibCopy: '仅 81.2 KB 的 16 KB ELF 对齐 libfeather_extract.so 同时承载 6 线程 DirFD LRU 解压、硬件 SHA-256 与 43 个 SIMD 加密 API。',
      archDesktopTitle: '跨 Linux、macOS 与 Windows 直接托管宿主机引擎',
      archDesktopCopy: '桌面端无需下载根文件系统。DesktopProcessRuntimeBridge 直接拉起并监管本机 dsh web 进程，通过回环零压缩通道高速通信。',
      archDeskProcTitle: '安全子进程生命周期',
      archDeskProcCopy: '串行化启动、加固命令参数转义、退出时自动回收，并在 Windows 使用 taskkill /T /F 清理进程树。',
      archDeskCryptoTitle: '桌面端硬件加速密码库',
      archDeskCryptoCopy: '仅 94 KB 的独立 libfeather_crypto.so 与 feather_crypto.dll 通过 8 路 AES-NI、PCLMULQDQ、AVX2、SHA-NI 与 X25519 加速远程 SSH 隧道。',
      archDeskUiTitle: '宽屏自适应工作区',
      archDeskUiCopy: '900 px 及以上宽屏自动展开可调宽分栏侧边栏，支持 Ctrl/Cmd+K 快速切换与两级原生 Markdown 渲染。',
      footerLicense: '基于 GNU AGPL-3.0 协议开源。衍生自上游 ccch1mneyyy/dsh-Go，全部品牌矢量素材为 100% 原创 AGPL-3.0 作品。',
      footerDisclaimer: '受 DeepSeek Harness 启发。本软件为社区维护的非官方客户端，与 DeepSeek 官方无关联亦未获其背书。',
      footerGitHub: 'GitHub 仓库',
      footerReleases: '历史发布',
      footerDocs: '工程文档',
      footerSecurity: '安全策略',
      footerCredits: '上游致谢',
      footerUpstream: '上游 ccch1mneyyy/dsh-Go',
      footerHarness: 'DeepSeek Harness',
      footerAgpl: 'GNU AGPL-3.0 协议',
      badgeDownloads: '总下载量: 160+',
      badgeRelease: '最新版本: v3.1.0',
      badgeStars: 'GitHub 星标',
      badgeForks: 'GitHub 复刻数',
      badgeLicense: 'GNU AGPL-3.0 协议',
    },
  };

  const state = {
    lang: 'en',
    theme: 'dark',
    platform: 'android',
    benchId: 'aes128gcm',
    archMode: 'android',
    data: null,
    hydratedTag: null,
  };

  function pickText(value, lang) {
    if (typeof value === 'string') return value;
    if (value && typeof value === 'object') {
      if (typeof value[lang] === 'string') return value[lang];
      if (typeof value.en === 'string') return value.en;
    }
    return '';
  }

  function isTrustedReleaseUrl(rawUrl) {
    if (typeof rawUrl !== 'string' || rawUrl.length === 0) return false;
    try {
      const parsed = new URL(rawUrl);
      if (parsed.protocol !== 'https:') return false;
      if (parsed.username || parsed.password) return false;
      return TRUSTED_RELEASE_HOSTS.has(parsed.hostname.toLowerCase());
    } catch (_) {
      return false;
    }
  }

  function isSafeAssetName(name) {
    return (
      typeof name === 'string' &&
      SAFE_ASSET_NAME_RE.test(name) &&
      !name.includes('..') &&
      !name.startsWith('-')
    );
  }

  function isSafeReleaseTag(tag) {
    return typeof tag === 'string' && SAFE_TAG_NAME_RE.test(tag) && !tag.includes('..');
  }

  function updateSourceBuildTag(command, tag) {
    if (typeof command !== 'string' || !isSafeReleaseTag(tag)) return command;
    return command.replace(
      /(git clone --branch )([vV][0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?)/,
      `$1${tag}`,
    );
  }

  function detectVisitorPlatform() {
    const uaDataPlatform = (navigator.userAgentData && navigator.userAgentData.platform) || '';
    const raw = `${uaDataPlatform} ${navigator.userAgent || ''}`.toLowerCase();
    if (raw.includes('android')) return 'android';
    if (raw.includes('iphone') || raw.includes('ipad') || raw.includes('ipod')) return 'ios';
    if (raw.includes('mac')) return 'macos';
    if (raw.includes('win')) return 'windows';
    if (raw.includes('linux')) return 'linux';
    return 'android';
  }

  function detectInitialLang() {
    try {
      const saved = localStorage.getItem(STORAGE_LANG);
      if (saved === 'en' || saved === 'zh') return saved;
    } catch (_) {
      // Ignore storage access restrictions
    }
    const navLang = (navigator.language || 'en').toLowerCase();
    return navLang.startsWith('zh') ? 'zh' : 'en';
  }

  function detectInitialTheme() {
    try {
      const saved = localStorage.getItem(STORAGE_THEME);
      if (saved === 'light' || saved === 'dark') return saved;
    } catch (_) {
      // Ignore storage access restrictions
    }
    if (window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches) {
      return 'light';
    }
    return 'dark';
  }

  function formatSize(bytes) {
    if (!Number.isFinite(bytes) || bytes <= 0) return null;
    return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
  }

  function formatNumber(val, unit) {
    if (unit === 'ops/s') {
      return `${Math.round(val).toLocaleString('en-US')} ${unit}`;
    }
    if (unit === 'us/op') {
      if (Number.isInteger(val)) {
        return `${val.toLocaleString('en-US')} ${unit}`;
      }
      return `${val.toLocaleString('en-US', { minimumFractionDigits: 1, maximumFractionDigits: 1 })} ${unit}`;
    }
    if (unit === 'MB') {
      return `${val.toFixed(2)} ${unit}`;
    }
    return `${val.toLocaleString('en-US', { minimumFractionDigits: 1, maximumFractionDigits: 1 })} ${unit}`;
  }

  function applyTheme(theme) {
    state.theme = theme;
    document.documentElement.setAttribute('data-theme', theme);
    const metaTheme = document.querySelector('meta[name="theme-color"]');
    if (metaTheme) {
      metaTheme.setAttribute('content', theme === 'light' ? '#FFFFFF' : '#13151A');
    }
    document.querySelectorAll('[data-theme-select]').forEach((btn) => {
      const active = btn.getAttribute('data-theme-select') === theme;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });
    try {
      localStorage.setItem(STORAGE_THEME, theme);
    } catch (_) {
      // Ignore storage access restrictions
    }
  }

  function applyLang(lang) {
    state.lang = lang;
    const dict = I18N[lang] || I18N.en;
    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
    document.title = dict.pageTitle;

    document.querySelectorAll('[data-lang-select]').forEach((btn) => {
      const active = btn.getAttribute('data-lang-select') === lang;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });

    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.getAttribute('data-i18n');
      if (key && typeof dict[key] === 'string') {
        el.textContent = dict[key];
      }
    });

    document.querySelectorAll('[data-i18n-aria]').forEach((el) => {
      const key = el.getAttribute('data-i18n-aria');
      if (key && typeof dict[key] === 'string') {
        el.setAttribute('aria-label', dict[key]);
      }
    });

    document.querySelectorAll('[data-i18n-alt]').forEach((el) => {
      const key = el.getAttribute('data-i18n-alt');
      if (key && typeof dict[key] === 'string') {
        el.setAttribute('alt', dict[key]);
      }
    });

    const heroCta = document.getElementById('hero-primary-cta');
    if (heroCta && dict.heroCtaPlatform && dict.heroCtaPlatform[state.platform]) {
      heroCta.textContent = dict.heroCtaPlatform[state.platform];
    }

    updateReleaseStatus();
    renderPlatform();
    renderBenchmarks();

    try {
      localStorage.setItem(STORAGE_LANG, lang);
    } catch (_) {
      // Ignore storage access restrictions
    }
  }

  function updateReleaseStatus() {
    const el = document.getElementById('release-status');
    if (!el) return;
    const dict = I18N[state.lang] || I18N.en;
    if (state.hydratedTag) {
      el.textContent = dict.releaseHydratedStatus.replace('{tag}', state.hydratedTag);
    } else if (state.data && state.data.releaseTag) {
      el.textContent = state.lang === 'zh'
        ? `发布版本 ${state.data.releaseTag}`
        : `Release ${state.data.releaseTag}`;
    } else {
      el.textContent = dict.releaseFallbackStatus;
    }
  }

  function renderPlatform() {
    if (!state.data || !state.data.platforms) return;
    const p = state.data.platforms[state.platform] || state.data.platforms.android;
    if (!p) return;
    const lang = state.lang;

    document.querySelectorAll('#platform-tabs [data-platform]').forEach((tab) => {
      const active = tab.getAttribute('data-platform') === p.id;
      tab.classList.toggle('is-active', active);
      tab.setAttribute('aria-selected', active ? 'true' : 'false');
    });

    const panel = document.getElementById('platform-panel');
    if (panel) panel.setAttribute('aria-labelledby', `tab-${p.id}`);

    const setText = (id, text) => {
      const node = document.getElementById(id);
      if (node && typeof text === 'string') node.textContent = text;
    };

    setText('platform-name', pickText(p.label, lang));
    setText('platform-summary', pickText(p.summary, lang));
    setText('platform-artifact', pickText(p.artifactName, lang));
    setText('platform-arch', pickText(p.arch, lang));
    setText('platform-size', pickText(p.sizeLabel, lang));
    setText('platform-engine', pickText(p.localEngine, lang));
    setText('platform-credentials', pickText(p.credentialStore, lang));
    setText('platform-crypto', pickText(p.cryptoEngine, lang));
    setText('platform-command', pickText(p.installCommand, lang));
    setText('platform-sha256', pickText(p.sha256, lang));

    const dlLink = document.getElementById('platform-download-link');
    if (dlLink) {
      if (isTrustedReleaseUrl(p.downloadUrl)) {
        dlLink.href = p.downloadUrl;
      }
      dlLink.textContent = pickText(p.ctaLabel, lang);
    }

    const heroCta = document.getElementById('hero-primary-cta');
    const dict = I18N[lang] || I18N.en;
    if (heroCta && dict.heroCtaPlatform && dict.heroCtaPlatform[p.id]) {
      heroCta.textContent = dict.heroCtaPlatform[p.id];
    }

    const feedback = document.getElementById('copy-feedback');
    if (feedback) feedback.textContent = '';
  }

  function renderBenchmarks() {
    if (!state.data || !Array.isArray(state.data.benchmarks)) return;
    const lang = state.lang;
    const bench = state.data.benchmarks.find((b) => b.id === state.benchId) || state.data.benchmarks[0];
    if (!bench) return;

    document.querySelectorAll('#benchmark-tabs [data-bench]').forEach((tab) => {
      const id = tab.getAttribute('data-bench');
      const active = id === bench.id;
      tab.classList.toggle('is-active', active);
      tab.setAttribute('aria-selected', active ? 'true' : 'false');
      const matched = state.data.benchmarks.find((b) => b.id === id);
      if (matched && matched.label) {
        tab.textContent = pickText(matched.label, lang);
      }
    });

    const panel = document.getElementById('benchmark-panel');
    if (panel) panel.setAttribute('aria-labelledby', `bench-tab-${bench.id}`);

    const headlineEl = document.getElementById('bench-headline');
    if (headlineEl) headlineEl.textContent = pickText(bench.headline, lang);

    const methodEl = document.getElementById('bench-methodology');
    if (methodEl) methodEl.textContent = pickText(bench.methodology, lang);

    const listEl = document.getElementById('bench-bars');
    if (!listEl) return;

    const maxVal = Math.max(...bench.entries.map((entry) => entry.value), 1);
    const fragment = document.createDocumentFragment();

    bench.entries.forEach((entry, idx) => {
      const li = document.createElement('li');
      li.className = 'bench-item';

      const head = document.createElement('div');
      head.className = 'bench-row-head';

      const label = document.createElement('span');
      label.className = 'bench-label';
      label.textContent = pickText(entry.label, lang);

      const value = document.createElement('span');
      value.className = idx === 0 ? 'bench-value bench-value--lead' : 'bench-value';
      value.textContent = formatNumber(entry.value, bench.unit);

      head.appendChild(label);
      head.appendChild(value);

      const track = document.createElement('div');
      track.className = 'bench-track';
      track.setAttribute('role', 'progressbar');
      track.setAttribute('aria-label', label.textContent);
      track.setAttribute('aria-valuemin', '0');
      track.setAttribute('aria-valuemax', String(maxVal));
      track.setAttribute('aria-valuenow', String(entry.value));

      const fill = document.createElement('div');
      fill.className = `bench-fill bench-fill--${entry.tier || 'baseline'}`;
      const ratio = Math.max(0.015, Math.min(1, entry.value / maxVal));
      fill.style.setProperty('--bar-ratio', String(ratio));

      track.appendChild(fill);
      li.appendChild(head);
      li.appendChild(track);
      fragment.appendChild(li);
    });

    listEl.replaceChildren(fragment);
  }

  function applyArchMode(mode) {
    state.archMode = mode;
    document.querySelectorAll('#arch-tabs [data-arch]').forEach((tab) => {
      const active = tab.getAttribute('data-arch') === mode;
      tab.classList.toggle('is-active', active);
      tab.setAttribute('aria-selected', active ? 'true' : 'false');
    });

    const panel = document.getElementById('arch-panel');
    if (panel) panel.setAttribute('aria-labelledby', `arch-tab-${mode}`);

    const androidPane = document.getElementById('arch-pane-android');
    const desktopPane = document.getElementById('arch-pane-desktop');
    if (androidPane) androidPane.classList.toggle('is-hidden', mode !== 'android');
    if (desktopPane) desktopPane.classList.toggle('is-hidden', mode !== 'desktop');
  }

  async function copyToClipboard(text, messageKey) {
    const feedback = document.getElementById('copy-feedback');
    const dict = I18N[state.lang] || I18N.en;
    try {
      if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
        await navigator.clipboard.writeText(text);
      } else {
        const ta = document.createElement('textarea');
        ta.value = text;
        ta.className = 'sr-copy-buffer';
        ta.setAttribute('readonly', '');
        document.body.appendChild(ta);
        ta.select();
        const ok = document.execCommand('copy');
        document.body.removeChild(ta);
        if (!ok) throw new Error('execCommand copy failed');
      }
      if (feedback) feedback.textContent = dict[messageKey];
    } catch (_) {
      if (feedback) feedback.textContent = dict.copyFailed;
    }
  }

  function enableTablistKeyboard(containerSelector, onActivate) {
    const container = document.querySelector(containerSelector);
    if (!container) return;
    container.addEventListener('keydown', (event) => {
      const tabs = Array.from(container.querySelectorAll('[role="tab"]'));
      const current = tabs.indexOf(document.activeElement);
      if (current === -1) return;

      let next = current;
      if (event.key === 'ArrowRight') next = (current + 1) % tabs.length;
      else if (event.key === 'ArrowLeft') next = (current - 1 + tabs.length) % tabs.length;
      else if (event.key === 'Home') next = 0;
      else if (event.key === 'End') next = tabs.length - 1;
      else return;

      event.preventDefault();
      tabs[next].focus();
      onActivate(tabs[next]);
    });
  }

  function applyReleaseData(data, release) {
    if (!data || !data.platforms || !release || !Array.isArray(release.assets)) {
      return { hydrated: false, tag: null };
    }
    if (!isSafeReleaseTag(release.tag_name)) {
      return { hydrated: false, tag: null };
    }

    const apk = release.assets.find(
      (a) => a && typeof a.name === 'string' && a.name.endsWith('-android-arm64.apk'),
    );
    const linuxTar = release.assets.find(
      (a) => a && typeof a.name === 'string' && a.name.endsWith('-linux-x64.tar.gz'),
    );

    let updatedAny = false;

    if (apk && data.platforms.android && isSafeAssetName(apk.name) && isTrustedReleaseUrl(apk.browser_download_url)) {
      const p = data.platforms.android;
      p.artifactName = apk.name;
      p.downloadUrl = apk.browser_download_url;
      const formatted = formatSize(apk.size);
      if (formatted) p.sizeLabel = formatted;
      if (typeof apk.digest === 'string' && apk.digest.startsWith('sha256:')) {
        const hex = apk.digest.slice(7);
        if (SAFE_SHA256_RE.test(hex)) p.sha256 = hex;
      }
      p.installCommand = `sha256sum -c --ignore-missing SHA256SUMS.txt\nadb install -r ${apk.name}`;
      updatedAny = true;
    }

    if (
      linuxTar &&
      data.platforms.linux &&
      isSafeAssetName(linuxTar.name) &&
      isTrustedReleaseUrl(linuxTar.browser_download_url)
    ) {
      const p = data.platforms.linux;
      const dirName = linuxTar.name.replace(/\.tar\.gz$/, '');
      if (isSafeAssetName(dirName)) {
        p.artifactName = linuxTar.name;
        p.downloadUrl = linuxTar.browser_download_url;
        const formatted = formatSize(linuxTar.size);
        if (formatted) p.sizeLabel = formatted;
        if (typeof linuxTar.digest === 'string' && linuxTar.digest.startsWith('sha256:')) {
          const hex = linuxTar.digest.slice(7);
          if (SAFE_SHA256_RE.test(hex)) p.sha256 = hex;
        }
        p.installCommand = `sha256sum -c --ignore-missing SHA256SUMS.txt\ntar -xzf ${linuxTar.name}\n./${dirName}/dsh_feather`;
        updatedAny = true;
      }
    }

    if (!updatedAny) {
      return { hydrated: false, tag: null };
    }

    for (const sourceId of ['macos', 'windows', 'ios']) {
      const sp = data.platforms[sourceId];
      if (sp && typeof sp.installCommand === 'string') {
        sp.installCommand = updateSourceBuildTag(sp.installCommand, release.tag_name);
      }
    }

    return { hydrated: true, tag: release.tag_name };
  }

  async function hydrateFromGitHubReleases() {
    if (!state.data || !state.data.repository || !state.data.repository.apiLatestUrl) return;
    const controller = new AbortController();
    const timer = window.setTimeout(() => controller.abort(), 5000);
    try {
      const res = await fetch(state.data.repository.apiLatestUrl, {
        headers: { Accept: 'application/vnd.github+json' },
        signal: controller.signal,
      });
      if (!res.ok) return;
      const release = await res.json();
      const result = applyReleaseData(state.data, release);
      if (!result.hydrated) return;

      state.hydratedTag = result.tag;
      updateReleaseStatus();
      renderPlatform();
    } catch (_) {
      // Gracefully keep local site-data.json values when offline or rate-limited
    } finally {
      window.clearTimeout(timer);
    }
  }

  function wireScrollHeader() {
    const header = document.getElementById('site-header');
    if (!header) return;
    let ticking = false;
    const sync = () => {
      header.classList.toggle('site-header--scrolled', window.scrollY > 12);
      ticking = false;
    };
    sync();
    window.addEventListener(
      'scroll',
      () => {
        if (!ticking) {
          ticking = true;
          window.requestAnimationFrame(sync);
        }
      },
      { passive: true },
    );
  }

  async function init() {
    state.platform = detectVisitorPlatform();
    if (!PLATFORM_ORDER.includes(state.platform)) state.platform = 'android';

    wireScrollHeader();
    applyTheme(detectInitialTheme());

    document.querySelectorAll('[data-lang-select]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const lang = btn.getAttribute('data-lang-select');
        if (lang === 'en' || lang === 'zh') applyLang(lang);
      });
    });

    document.querySelectorAll('[data-theme-select]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const theme = btn.getAttribute('data-theme-select');
        if (theme === 'light' || theme === 'dark') applyTheme(theme);
      });
    });

    document.querySelectorAll('#platform-tabs [data-platform]').forEach((tab) => {
      tab.addEventListener('click', () => {
        const id = tab.getAttribute('data-platform');
        if (id && PLATFORM_ORDER.includes(id)) {
          state.platform = id;
          renderPlatform();
        }
      });
    });
    enableTablistKeyboard('#platform-tabs', (tab) => {
      const id = tab.getAttribute('data-platform');
      if (id) {
        state.platform = id;
        renderPlatform();
      }
    });

    document.querySelectorAll('#benchmark-tabs [data-bench]').forEach((tab) => {
      tab.addEventListener('click', () => {
        const id = tab.getAttribute('data-bench');
        if (id) {
          state.benchId = id;
          renderBenchmarks();
        }
      });
    });
    enableTablistKeyboard('#benchmark-tabs', (tab) => {
      const id = tab.getAttribute('data-bench');
      if (id) {
        state.benchId = id;
        renderBenchmarks();
      }
    });

    document.querySelectorAll('#arch-tabs [data-arch]').forEach((tab) => {
      tab.addEventListener('click', () => {
        const mode = tab.getAttribute('data-arch');
        if (mode === 'android' || mode === 'desktop') applyArchMode(mode);
      });
    });
    enableTablistKeyboard('#arch-tabs', (tab) => {
      const mode = tab.getAttribute('data-arch');
      if (mode === 'android' || mode === 'desktop') applyArchMode(mode);
    });

    const copyCmdBtn = document.getElementById('copy-command-btn');
    if (copyCmdBtn) {
      copyCmdBtn.addEventListener('click', () => {
        const el = document.getElementById('platform-command');
        if (el) copyToClipboard(el.textContent || '', 'copiedCommand');
      });
    }

    const copyShaBtn = document.getElementById('copy-sha-btn');
    if (copyShaBtn) {
      copyShaBtn.addEventListener('click', () => {
        const el = document.getElementById('platform-sha256');
        if (el) copyToClipboard(el.textContent || '', 'copiedSha');
      });
    }

    try {
      const response = await fetch('./site-data.json');
      if (response.ok) {
        state.data = await response.json();
      }
    } catch (_) {
      // Static markup remains functional even if site-data.json fails to fetch
    }

    applyLang(detectInitialLang());
    applyArchMode('android');

    // Hydrate live release metadata asynchronously after initial render
    hydrateFromGitHubReleases();
  }

  if (typeof globalThis !== 'undefined' && typeof globalThis.__DSH_FEATHER_TEST_HOOK__ === 'function') {
    globalThis.__DSH_FEATHER_TEST_HOOK__({
      I18N,
      pickText,
      isTrustedReleaseUrl,
      isSafeAssetName,
      isSafeReleaseTag,
      updateSourceBuildTag,
      applyReleaseData,
      formatNumber,
      formatSize,
    });
    return;
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
