/// Shared contract between the Feather Android runtime plugin
/// (`io.github.mjyoke1111.dsh_feather/runtime`) and the Flutter app.
///
/// Both Dart (`lib/runtime/`) and Kotlin (`runtime/FeatherRuntimePlugin.kt`)
/// speak the exact channel names, method names, JSON keys, and pinned release
/// asset coordinates defined here.
library;

/// MethodChannel for runtime lifecycle & management commands.
const String kFeatherRuntimeMethodChannel = 'io.github.mjyoke1111.dsh_feather/runtime';

/// EventChannel pushing live `Map<String, Object?>` runtime status & network events.
const String kFeatherRuntimeEventChannel = 'io.github.mjyoke1111.dsh_feather/runtime_events';

/// MethodChannel method names for Android Keystore secret encryption/decryption.
const String kFeatherMethodEncryptSecret = 'encryptSecret';
const String kFeatherMethodDecryptSecret = 'decryptSecret';

/// EventChannel `type` key emitted when Android network connectivity changes.
const String kFeatherEventTypeNetworkChanged = 'networkChanged';

/// Pinned standalone arm64-v8a local runtime release hosted on GitHub Releases.
/// Downloading this on demand keeps the APK ~15 MB instead of ~200 MB.
class FeatherRuntimeRelease {
  const FeatherRuntimeRelease._();

  static const String releaseTag = 'runtime-arm64-v8a-r15';
  static const String runtimeVersion = 'r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-6c3ae176638c';
  static const String dshVersion = '0.2.2-rc.1';
  static const String nodeVersion = '24.22.1';

  static const String manifestUrl =
      'https://github.com/mjyoke1111/dsh-Go/releases/download/runtime-arm64-v8a-r15/manifest.json';
  static const String manifestSha256 = '46be2b4db940ada77ff5c6f22afbe976153113547648d43bc2495c8c347e6266';

  static const String rootfsUrl =
      'https://github.com/mjyoke1111/dsh-Go/releases/download/runtime-arm64-v8a-r15/rootfs-arm64-v8a.tar.xz';
  static const String rootfsSha256 = '7469551c7c19f0c8d16dc4c558762fca09fc95f1d2d99db8cd8d7367a4ba9082';
  static const int rootfsSizeBytes = 155648540;
}

/// Lifecycle phase of the on-device local DSH runtime.
enum RuntimePhase {
  notInstalled('not_installed'),
  downloading('downloading'),
  extracting('extracting'),
  installed('installed'),
  starting('starting'),
  running('running'),
  stopping('stopping'),
  error('error');

  const RuntimePhase(this.wire);

  final String wire;

  static RuntimePhase parse(Object? raw) {
    final s = raw is String ? raw : '';
    for (final value in values) {
      if (value.wire == s) return value;
    }
    return RuntimePhase.notInstalled;
  }

  bool get isBusy => this == downloading || this == extracting || this == starting || this == stopping;
  bool get isInstalled =>
      this == installed || this == starting || this == running || this == stopping;
}

/// Immutable snapshot returned by `status` and streamed on `runtime_events`.
class RuntimeStatus {
  const RuntimeStatus({
    required this.phase,
    this.progress = 0.0,
    this.downloadedBytes = 0,
    this.totalBytes = FeatherRuntimeRelease.rootfsSizeBytes,
    this.detail,
    this.baseUrl,
    this.token,
    this.workspaceDir,
    this.runtimeVersion,
    this.dshVersion,
    this.v8HeapCapMb,
    this.errorMessage,
    this.launchMethod,
  });

  factory RuntimeStatus.initial() => const RuntimeStatus(phase: RuntimePhase.notInstalled);

  factory RuntimeStatus.fromMap(Map<Object?, Object?> map) {
    double toDouble(Object? v) => v is num ? v.toDouble().clamp(0.0, 1.0) : 0.0;
    int toInt(Object? v, [int fallback = 0]) => v is num ? v.toInt() : fallback;
    int? toNullableInt(Object? v) => v is num ? v.toInt() : null;
    String? toStr(Object? v) => v is String && v.isNotEmpty ? v : null;

    return RuntimeStatus(
      phase: RuntimePhase.parse(map['phase']),
      progress: toDouble(map['progress']),
      downloadedBytes: toInt(map['downloadedBytes']),
      totalBytes: toInt(map['totalBytes'], FeatherRuntimeRelease.rootfsSizeBytes),
      detail: toStr(map['detail']),
      baseUrl: toStr(map['baseUrl']),
      token: toStr(map['token']),
      workspaceDir: toStr(map['workspaceDir']),
      runtimeVersion: toStr(map['runtimeVersion']),
      dshVersion: toStr(map['dshVersion']),
      v8HeapCapMb: toNullableInt(map['v8HeapCapMb']),
      errorMessage: toStr(map['errorMessage']),
      launchMethod: toStr(map['launchMethod']),
    );
  }

  final RuntimePhase phase;

  /// Normalized progress in `0.0..1.0` during `downloading` / `extracting`.
  final double progress;
  final int downloadedBytes;
  final int totalBytes;

  /// Human-readable short progress label (e.g. `"Downloading 42 / 148 MB"`).
  final String? detail;

  /// `http://127.0.0.1:<port>` when `phase == running`.
  final String? baseUrl;

  /// Launch token for `DshClient.connect(baseUri:, token:)` when `phase == running`.
  final String? token;

  /// Default on-device workspace path inside app storage.
  final String? workspaceDir;

  /// Installed runtime version string if present.
  final String? runtimeVersion;

  /// Installed DSH CLI version string if present.
  final String? dshVersion;

  /// Active V8 heap cap in MiB applied by PerformanceRules (256 / 384 / 512).
  final int? v8HeapCapMb;

  /// Error explanation when `phase == error`.
  final String? errorMessage;

  /// Active launch backend (`direct` / `proot` / `tawcroot`).
  final String? launchMethod;

  bool get isRunning => phase == RuntimePhase.running && baseUrl != null && token != null;

  Map<String, Object?> toMap() => {
    'phase': phase.wire,
    'progress': progress,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    if (detail != null) 'detail': detail,
    if (baseUrl != null) 'baseUrl': baseUrl,
    if (token != null) 'token': token,
    if (workspaceDir != null) 'workspaceDir': workspaceDir,
    if (runtimeVersion != null) 'runtimeVersion': runtimeVersion,
    if (dshVersion != null) 'dshVersion': dshVersion,
    if (v8HeapCapMb != null) 'v8HeapCapMb': v8HeapCapMb,
    if (errorMessage != null) 'errorMessage': errorMessage,
    if (launchMethod != null) 'launchMethod': launchMethod,
  };

  RuntimeStatus copyWith({
    RuntimePhase? phase,
    double? progress,
    int? downloadedBytes,
    int? totalBytes,
    String? detail,
    String? baseUrl,
    String? token,
    String? workspaceDir,
    String? runtimeVersion,
    String? dshVersion,
    int? v8HeapCapMb,
    String? errorMessage,
    String? launchMethod,
  }) {
    return RuntimeStatus(
      phase: phase ?? this.phase,
      progress: progress ?? this.progress,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      detail: detail ?? this.detail,
      baseUrl: baseUrl ?? this.baseUrl,
      token: token ?? this.token,
      workspaceDir: workspaceDir ?? this.workspaceDir,
      runtimeVersion: runtimeVersion ?? this.runtimeVersion,
      dshVersion: dshVersion ?? this.dshVersion,
      v8HeapCapMb: v8HeapCapMb ?? this.v8HeapCapMb,
      errorMessage: errorMessage ?? this.errorMessage,
      launchMethod: launchMethod ?? this.launchMethod,
    );
  }
}
