import 'dart:async';

import 'package:dartssh2/dartssh2.dart' show NativeSshCrypto;
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/feather_platform.dart';
import '../runtime/runtime_bridge.dart';
import '../ui/chat/markdown_view.dart' show FeatherSyntaxCache;
import 'chat_state.dart';
import 'connection_state.dart';
import 'crash_log.dart';
import 'drafts_state.dart';
import 'shared_prefs_provider.dart';
import 'ssh_tunnel.dart';
import 'update_checker.dart' show kFeatherAppVersion;

export 'crash_log.dart' show FeatherCrashEntry;

/// Formats a byte count into a concise human-readable label (`B`, `KB`, `MB`, `GB`).
String formatDiagnosticsBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(2)} GB';
}

/// Local runtime & storage metrics returned by [FeatherRuntimeDiagnostics].
class RuntimeDiagnostics {
  const RuntimeDiagnostics({
    required this.nativeExtractorAvailable,
    this.platformName,
    this.binaryPath,
    this.processPid,
    this.launchMethod,
    this.runtimeVersion,
    this.v8HeapCapMb,
    this.rootfsBytes = 0,
    this.compileCacheBytes = 0,
    this.compileCacheFiles = 0,
    this.runtimeSchemaVersion = 1,
    this.baseLayerCached = false,
    this.lastExtractMs = 0,
    this.lastExtractBytes = 0,
    this.lastExtractEntries = 0,
    this.nativeLoadError,
  });

  factory RuntimeDiagnostics.fromMap(Map<Object?, Object?> map) {
    int toInt(Object? v, [int fallback = 0]) => v is num ? v.toInt() : fallback;
    int? toNullableInt(Object? v) => v is num ? v.toInt() : null;
    String? toStr(Object? v) => v is String && v.isNotEmpty ? v : null;

    final rawSchema = toInt(map['runtimeSchemaVersion'], 1);
    return RuntimeDiagnostics(
      nativeExtractorAvailable: map['nativeExtractorAvailable'] == true,
      platformName: toStr(map['platformName']),
      binaryPath: toStr(map['binaryPath']),
      processPid: toNullableInt(map['processPid']),
      launchMethod: toStr(map['launchMethod']),
      runtimeVersion: toStr(map['runtimeVersion']),
      v8HeapCapMb: toNullableInt(map['v8HeapCapMb']),
      rootfsBytes: toInt(map['rootfsBytes']),
      compileCacheBytes: toInt(map['compileCacheBytes']),
      compileCacheFiles: toInt(map['compileCacheFiles']),
      runtimeSchemaVersion: rawSchema > 0 ? rawSchema : 1,
      baseLayerCached: map['baseLayerCached'] == true,
      lastExtractMs: toInt(map['lastExtractMs']),
      lastExtractBytes: toInt(map['lastExtractBytes']),
      lastExtractEntries: toInt(map['lastExtractEntries']),
      nativeLoadError: toStr(map['nativeLoadError']),
    );
  }

  final bool nativeExtractorAvailable;
  final String? platformName;
  final String? binaryPath;
  final int? processPid;
  final String? launchMethod;
  final String? runtimeVersion;
  final int? v8HeapCapMb;
  final int rootfsBytes;
  final int compileCacheBytes;
  final int compileCacheFiles;
  final int runtimeSchemaVersion;
  final bool baseLayerCached;
  final int lastExtractMs;
  final int lastExtractBytes;
  final int lastExtractEntries;
  final String? nativeLoadError;

  double? get lastExtractMiBPerSec => (lastExtractMs > 0 && lastExtractBytes > 0)
      ? (lastExtractBytes / (1024 * 1024)) / (lastExtractMs / 1000.0)
      : null;

  RuntimeDiagnostics copyWith({
    bool? nativeExtractorAvailable,
    String? platformName,
    String? binaryPath,
    int? processPid,
    String? launchMethod,
    String? runtimeVersion,
    int? v8HeapCapMb,
    int? rootfsBytes,
    int? compileCacheBytes,
    int? compileCacheFiles,
    int? runtimeSchemaVersion,
    bool? baseLayerCached,
    int? lastExtractMs,
    int? lastExtractBytes,
    int? lastExtractEntries,
    String? nativeLoadError,
  }) {
    return RuntimeDiagnostics(
      nativeExtractorAvailable: nativeExtractorAvailable ?? this.nativeExtractorAvailable,
      platformName: platformName ?? this.platformName,
      binaryPath: binaryPath ?? this.binaryPath,
      processPid: processPid ?? this.processPid,
      launchMethod: launchMethod ?? this.launchMethod,
      runtimeVersion: runtimeVersion ?? this.runtimeVersion,
      v8HeapCapMb: v8HeapCapMb ?? this.v8HeapCapMb,
      rootfsBytes: rootfsBytes ?? this.rootfsBytes,
      compileCacheBytes: compileCacheBytes ?? this.compileCacheBytes,
      compileCacheFiles: compileCacheFiles ?? this.compileCacheFiles,
      runtimeSchemaVersion: runtimeSchemaVersion ?? this.runtimeSchemaVersion,
      baseLayerCached: baseLayerCached ?? this.baseLayerCached,
      lastExtractMs: lastExtractMs ?? this.lastExtractMs,
      lastExtractBytes: lastExtractBytes ?? this.lastExtractBytes,
      lastExtractEntries: lastExtractEntries ?? this.lastExtractEntries,
      nativeLoadError: nativeLoadError ?? this.nativeLoadError,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RuntimeDiagnostics &&
      other.nativeExtractorAvailable == nativeExtractorAvailable &&
      other.platformName == platformName &&
      other.binaryPath == binaryPath &&
      other.processPid == processPid &&
      other.launchMethod == launchMethod &&
      other.runtimeVersion == runtimeVersion &&
      other.v8HeapCapMb == v8HeapCapMb &&
      other.rootfsBytes == rootfsBytes &&
      other.compileCacheBytes == compileCacheBytes &&
      other.compileCacheFiles == compileCacheFiles &&
      other.runtimeSchemaVersion == runtimeSchemaVersion &&
      other.baseLayerCached == baseLayerCached &&
      other.lastExtractMs == lastExtractMs &&
      other.lastExtractBytes == lastExtractBytes &&
      other.lastExtractEntries == lastExtractEntries &&
      other.nativeLoadError == nativeLoadError;

  @override
  int get hashCode => Object.hash(
    nativeExtractorAvailable,
    platformName,
    binaryPath,
    processPid,
    launchMethod,
    runtimeVersion,
    v8HeapCapMb,
    rootfsBytes,
    compileCacheBytes,
    compileCacheFiles,
    runtimeSchemaVersion,
    baseLayerCached,
    lastExtractMs,
    lastExtractBytes,
    lastExtractEntries,
    nativeLoadError,
  );
}

/// Combined runtime metrics, platform & crypto capabilities, in-memory cache
/// telemetry, frame metrics, redacted crash log, and SSH TOFU known-hosts
/// inventory exposed by [diagnosticsProvider].
class FeatherDiagnosticsState {
  const FeatherDiagnosticsState({
    this.loading = false,
    this.native,
    this.platformName,
    this.binaryPath,
    this.processPid,
    this.cryptoAcceleration = 'Pure Dart AES-GCM',
    this.memoryTranscriptCount = 0,
    this.syntaxCacheEntries = 0,
    this.syntaxCacheHits = 0,
    this.syntaxCacheMisses = 0,
    this.draftCount = 0,
    this.knownSshHostCount = 0,
    this.knownSshHosts = const [],
    this.connectionLatencyMs,
    this.lastActionMessage,
    this.imageCacheBytes = 0,
    this.imageCacheCount = 0,
    this.frameP95Ms,
    this.jankFrameCount = 0,
    this.crashCount = 0,
    this.recentErrors = const [],
  });

  final bool loading;
  final RuntimeDiagnostics? native;
  final String? platformName;
  final String? binaryPath;
  final int? processPid;
  final String cryptoAcceleration;
  final int memoryTranscriptCount;
  final int syntaxCacheEntries;
  final int syntaxCacheHits;
  final int syntaxCacheMisses;
  final int draftCount;
  final int knownSshHostCount;
  final List<KnownSshHost> knownSshHosts;
  final int? connectionLatencyMs;
  final String? lastActionMessage;
  final int imageCacheBytes;
  final int imageCacheCount;
  final double? frameP95Ms;
  final int jankFrameCount;
  final int crashCount;
  final List<FeatherCrashEntry> recentErrors;

  /// Syntax highlighting cache hit rate in `0.0..1.0` (`0.0` with zero lookups).
  double get syntaxCacheHitRate {
    final total = syntaxCacheHits + syntaxCacheMisses;
    if (total <= 0) return 0.0;
    return syntaxCacheHits / total;
  }

  FeatherDiagnosticsState copyWith({
    bool? loading,
    RuntimeDiagnostics? native,
    bool clearNative = false,
    String? platformName,
    String? binaryPath,
    bool clearBinaryPath = false,
    int? processPid,
    bool clearProcessPid = false,
    String? cryptoAcceleration,
    int? memoryTranscriptCount,
    int? syntaxCacheEntries,
    int? syntaxCacheHits,
    int? syntaxCacheMisses,
    int? draftCount,
    int? knownSshHostCount,
    List<KnownSshHost>? knownSshHosts,
    int? connectionLatencyMs,
    bool clearConnectionLatencyMs = false,
    String? lastActionMessage,
    bool clearLastActionMessage = false,
    int? imageCacheBytes,
    int? imageCacheCount,
    double? frameP95Ms,
    bool clearFrameP95Ms = false,
    int? jankFrameCount,
    int? crashCount,
    List<FeatherCrashEntry>? recentErrors,
  }) {
    return FeatherDiagnosticsState(
      loading: loading ?? this.loading,
      native: clearNative ? null : (native ?? this.native),
      platformName: platformName ?? this.platformName,
      binaryPath: clearBinaryPath ? null : (binaryPath ?? this.binaryPath),
      processPid: clearProcessPid ? null : (processPid ?? this.processPid),
      cryptoAcceleration: cryptoAcceleration ?? this.cryptoAcceleration,
      memoryTranscriptCount: memoryTranscriptCount ?? this.memoryTranscriptCount,
      syntaxCacheEntries: syntaxCacheEntries ?? this.syntaxCacheEntries,
      syntaxCacheHits: syntaxCacheHits ?? this.syntaxCacheHits,
      syntaxCacheMisses: syntaxCacheMisses ?? this.syntaxCacheMisses,
      draftCount: draftCount ?? this.draftCount,
      knownSshHostCount: knownSshHostCount ?? this.knownSshHostCount,
      knownSshHosts: knownSshHosts ?? this.knownSshHosts,
      connectionLatencyMs: clearConnectionLatencyMs
          ? null
          : (connectionLatencyMs ?? this.connectionLatencyMs),
      lastActionMessage: clearLastActionMessage
          ? null
          : (lastActionMessage ?? this.lastActionMessage),
      imageCacheBytes: imageCacheBytes ?? this.imageCacheBytes,
      imageCacheCount: imageCacheCount ?? this.imageCacheCount,
      frameP95Ms: clearFrameP95Ms ? null : (frameP95Ms ?? this.frameP95Ms),
      jankFrameCount: jankFrameCount ?? this.jankFrameCount,
      crashCount: crashCount ?? this.crashCount,
      recentErrors: recentErrors ?? this.recentErrors,
    );
  }
}

/// Riverpod controller powering `DiagnosticsPage` and `/perf` maintenance actions.
class DiagnosticsController extends Notifier<FeatherDiagnosticsState> {
  int _readGen = 0;
  int _actionGen = 0;
  int _compileCacheClearedGen = 0;
  int _refreshCount = 0;
  bool _refreshing = false;
  bool _purgingCompileCache = false;

  bool get _isBusy => _refreshing || _purgingCompileCache;

  @override
  FeatherDiagnosticsState build() {
    _readGen = 0;
    _actionGen = 0;
    _compileCacheClearedGen = 0;
    _refreshCount = 0;
    _refreshing = false;
    _purgingCompileCache = false;
    final initial = _snapshotLocal(loading: false, allowInitChat: false);
    Future<void>.microtask(() {
      if (!ref.mounted || _refreshCount > 0) return;
      unawaited(refresh());
    });
    return initial;
  }

  /// Clears [FeatherDiagnosticsState.lastActionMessage].
  void clearActionMessage() {
    if (state.lastActionMessage == null) return;
    state = state.copyWith(clearLastActionMessage: true);
  }

  /// Refreshes native runtime metrics and all in-process cache / SSH stats.
  Future<void> refresh() async {
    _refreshCount++;
    final readGen = ++_readGen;
    final actionGenAtStart = _actionGen;
    _refreshing = true;
    state = _snapshotLocal(
      loading: true,
      native: state.native,
      lastActionMessage: state.lastActionMessage,
    );

    try {
      final raw = await ref.read(diagnosticsBridgeProvider).fetchDiagnostics();
      if (!ref.mounted || readGen != _readGen) return;

      var parsed = raw == null ? null : RuntimeDiagnostics.fromMap(raw);
      if (parsed != null && _compileCacheClearedGen > actionGenAtStart) {
        parsed = parsed.copyWith(compileCacheBytes: 0, compileCacheFiles: 0);
      }
      _refreshing = false;
      state = _snapshotLocal(
        loading: _isBusy,
        native: parsed,
        lastActionMessage: state.lastActionMessage,
      );
    } on Object {
      if (!ref.mounted || readGen != _readGen) return;
      _refreshing = false;
      state = _snapshotLocal(
        loading: _isBusy,
        native: state.native,
        lastActionMessage: state.lastActionMessage,
      );
    }
  }

  /// Clears in-memory LRU transcript cache, `FeatherSyntaxCache`, and decoded image cache.
  Future<void> purgeInMemoryCaches() async {
    try {
      ref.read(chatProvider.notifier).clearMemoryCache();
    } on Object {
      // Ignore if chatProvider cannot initialize in headless unit tests.
    }
    FeatherSyntaxCache.clear();
    try {
      PaintingBinding.instance.imageCache.clear();
    } on Object {
      // Ignore in headless unit tests without an initialized Flutter binding.
    }
    if (!ref.mounted) return;
    state = _snapshotLocal(
      loading: _isBusy,
      native: state.native,
      lastActionMessage: 'Cleared in-memory transcript and syntax caches.',
    );
  }

  /// Clears all entries from [FeatherCrashLog] and refreshes diagnostics state.
  void clearCrashLog() {
    FeatherCrashLog.clear();
    if (!ref.mounted) return;
    state = _snapshotLocal(
      loading: _isBusy,
      native: state.native,
      lastActionMessage: 'Cleared recent error log.',
      allowInitChat: false,
    );
  }

  /// Formats a clean, secret-free Markdown diagnostics report suitable for
  /// clipboard sharing or bug reports.
  String formatRedactedReport() {
    final snapshot = _snapshotLocal(
      loading: state.loading,
      native: state.native,
      lastActionMessage: state.lastActionMessage,
      allowInitChat: false,
    );
    final native = snapshot.native;
    final totalLookups = snapshot.syntaxCacheHits + snapshot.syntaxCacheMisses;
    final hitPct = totalLookups == 0 ? 0 : (snapshot.syntaxCacheHitRate * 100).round();

    final buf = StringBuffer()
      ..writeln('# DSH Feather Diagnostics Report')
      ..writeln('- App Version: $kFeatherAppVersion')
      ..writeln('- Platform: ${snapshot.platformName ?? 'unknown'}')
      ..writeln('- SSH Crypto: ${snapshot.cryptoAcceleration}')
      ..writeln('- Generated At: ${DateTime.now().toUtc().toIso8601String()}')
      ..writeln()
      ..writeln('## Runtime & Extraction');

    if (native != null) {
      final extractMiBs = native.lastExtractMiBPerSec;
      final throughput = extractMiBs != null
          ? '${extractMiBs.toStringAsFixed(1)} MiB/s '
              '(${native.lastExtractEntries} entries in ${native.lastExtractMs} ms)'
          : 'n/a';
      buf
        ..writeln('- Runtime Version: ${native.runtimeVersion ?? 'unknown'}')
        ..writeln(
          '- Runtime Schema: v${native.runtimeSchemaVersion} '
          '(baseLayerCached: ${native.baseLayerCached})',
        )
        ..writeln('- Launch Method: ${native.launchMethod ?? 'unknown'}');
      if (snapshot.binaryPath != null) {
        buf.writeln('- DSH Binary: ${FeatherCrashLog.redact(snapshot.binaryPath!)}');
      }
      if (snapshot.processPid != null) {
        buf.writeln('- Process PID: ${snapshot.processPid}');
      }
      buf
        ..writeln('- Native Extractor: ${native.nativeExtractorAvailable ? 'available' : 'unavailable'}')
        ..writeln('- Extractor Throughput: $throughput')
        ..writeln('- V8 Heap Cap: ${native.v8HeapCapMb != null ? '${native.v8HeapCapMb} MB' : 'default'}')
        ..writeln('- Rootfs Size: ${formatDiagnosticsBytes(native.rootfsBytes)}')
        ..writeln(
          '- Compile Cache: ${formatDiagnosticsBytes(native.compileCacheBytes)} '
          '(${native.compileCacheFiles} files)',
        );
      if (native.nativeLoadError != null && native.nativeLoadError!.trim().isNotEmpty) {
        buf.writeln('- Native Load Error: ${FeatherCrashLog.redact(native.nativeLoadError!.trim())}');
      }
    } else {
      buf.writeln('- Local Runtime: unavailable');
    }

    final thresholdLabel = FeatherFrameMetrics.activeJankThresholdMs.toStringAsFixed(2);
    buf
      ..writeln()
      ..writeln('## Connection & Caches')
      ..writeln(
        '- Connection RTT: '
        '${snapshot.connectionLatencyMs != null ? '${snapshot.connectionLatencyMs} ms' : 'n/a'}',
      )
      ..writeln('- Known SSH Hosts: ${snapshot.knownSshHostCount}')
      ..writeln('- Memory Transcript Cache: ${snapshot.memoryTranscriptCount} sessions')
      ..writeln(
        '- Syntax Cache: ${snapshot.syntaxCacheEntries} entries '
        '($hitPct% hit rate, ${snapshot.syntaxCacheHits}/$totalLookups)',
      )
      ..writeln(
        '- Image Cache: ${snapshot.imageCacheCount} images '
        '(${formatDiagnosticsBytes(snapshot.imageCacheBytes)})',
      )
      ..writeln('- Saved Drafts: ${snapshot.draftCount}')
      ..writeln()
      ..writeln('## UI Frame Timing')
      ..writeln(
        '- Frame p95: '
        '${snapshot.frameP95Ms != null ? '${snapshot.frameP95Ms!.toStringAsFixed(2)} ms' : 'n/a'}',
      )
      ..writeln(
        '- Jank Frames (>$thresholdLabel ms): '
        '${snapshot.jankFrameCount} / ${FeatherFrameMetrics.totalFrames} total',
      )
      ..writeln()
      ..writeln('## Recent Errors (${snapshot.crashCount})');

    if (snapshot.recentErrors.isEmpty) {
      buf.writeln('- None recorded.');
    } else {
      for (final entry in snapshot.recentErrors) {
        buf.writeln(
          '- [${entry.timestamp.toUtc().toIso8601String()}] (${entry.source}) ${entry.message}',
        );
        final preview = entry.stackPreview;
        if (preview != null && preview.isNotEmpty) {
          final lines = preview.split('\n').take(3);
          for (final line in lines) {
            buf.writeln('  $line');
          }
        }
      }
    }

    return FeatherCrashLog.redact(buf.toString().trimRight());
  }

  /// Deletes the on-device Node 24 compile cache via native bridge.
  Future<void> purgeCompileCache() async {
    final actionGen = ++_actionGen;
    _purgingCompileCache = true;
    state = _snapshotLocal(
      loading: true,
      native: state.native,
      lastActionMessage: state.lastActionMessage,
    );

    try {
      final freed = await ref.read(diagnosticsBridgeProvider).clearCompileCache();
      if (!ref.mounted || actionGen != _actionGen) return;

      _purgingCompileCache = false;
      if (freed == null) {
        final platform = _readPlatform();
        final unavailableMessage = platform.supportsDesktopLocalEngine
            ? 'No NODE_COMPILE_CACHE directory is configured.'
            : platform.supportsAndroidLocalRuntime
            ? 'Compile cache is currently unavailable on this runtime.'
            : 'Compile cache is not available on ${platform.platformName}.';
        state = _snapshotLocal(
          loading: _isBusy,
          native: state.native,
          lastActionMessage: unavailableMessage,
        );
        return;
      }

      _compileCacheClearedGen = actionGen;
      final updatedNative = state.native?.copyWith(
        compileCacheBytes: 0,
        compileCacheFiles: 0,
      );
      final message = freed > 0
          ? 'Cleared Node compile cache (${formatDiagnosticsBytes(freed)} freed).'
          : 'Node compile cache was already empty.';
      state = _snapshotLocal(
        loading: _isBusy,
        native: updatedNative,
        lastActionMessage: message,
      );
    } on Object {
      if (!ref.mounted || actionGen != _actionGen) return;
      _purgingCompileCache = false;
      state = _snapshotLocal(
        loading: _isBusy,
        native: state.native,
        lastActionMessage: 'Failed to clear Node compile cache.',
      );
    }
  }

  /// Removes a single TOFU-pinned SSH host key by `host:port`.
  Future<void> removeKnownHost(String hostPort) async {
    final prefs = _tryReadPrefs();
    if (prefs == null) return;
    await removeKnownSshHost(prefs, hostPort);
    if (!ref.mounted) return;
    state = _snapshotLocal(
      loading: _isBusy,
      native: state.native,
      lastActionMessage: 'Removed pinned SSH host $hostPort.',
    );
  }

  /// Clears all TOFU-pinned SSH host keys.
  Future<void> clearAllKnownHosts() async {
    final prefs = _tryReadPrefs();
    if (prefs == null) return;
    await clearKnownSshHosts(prefs);
    if (!ref.mounted) return;
    state = _snapshotLocal(
      loading: _isBusy,
      native: state.native,
      lastActionMessage: 'Cleared all pinned SSH host keys.',
    );
  }

  FeatherDiagnosticsState _snapshotLocal({
    required bool loading,
    RuntimeDiagnostics? native,
    String? lastActionMessage,
    bool allowInitChat = true,
  }) {
    final prefs = _tryReadPrefs();
    final platform = _readPlatform();
    final knownHosts = prefs == null ? const <KnownSshHost>[] : listKnownSshHosts(prefs);
    final imageCache = _readImageCacheStats();
    final recentErrors = FeatherCrashLog.entries;
    return FeatherDiagnosticsState(
      loading: loading,
      native: native,
      platformName: native?.platformName ?? platform.platformName,
      binaryPath: native?.binaryPath,
      processPid: native?.processPid,
      cryptoAcceleration: _readCryptoAcceleration(),
      memoryTranscriptCount: _readMemoryTranscriptCount(allowInitChat: allowInitChat),
      syntaxCacheEntries: FeatherSyntaxCache.length,
      syntaxCacheHits: FeatherSyntaxCache.hits,
      syntaxCacheMisses: FeatherSyntaxCache.misses,
      draftCount: _readDraftCount(),
      knownSshHostCount: knownHosts.length,
      knownSshHosts: knownHosts,
      connectionLatencyMs: _readConnectionLatencyMs(),
      lastActionMessage: lastActionMessage,
      imageCacheBytes: imageCache.bytes,
      imageCacheCount: imageCache.count,
      frameP95Ms: FeatherFrameMetrics.p95FrameMs,
      jankFrameCount: FeatherFrameMetrics.jankFrameCount,
      crashCount: recentErrors.length,
      recentErrors: recentErrors,
    );
  }

  FeatherPlatform _readPlatform() {
    try {
      return ref.read(featherPlatformProvider);
    } on Object {
      return FeatherPlatform.detect();
    }
  }

  static String _readCryptoAcceleration() {
    try {
      return NativeSshCrypto.capabilitySummary;
    } on Object {
      return 'Pure Dart AES-GCM';
    }
  }

  static ({int bytes, int count}) _readImageCacheStats() {
    try {
      final cache = PaintingBinding.instance.imageCache;
      return (bytes: cache.currentSizeBytes, count: cache.currentSize);
    } on Object {
      return (bytes: 0, count: 0);
    }
  }

  SharedPreferences? _tryReadPrefs() {
    try {
      return ref.read(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  int? _readConnectionLatencyMs() {
    try {
      if (!ref.read(connectionProvider.exists)) {
        return null;
      }
      return ref.read(connectionProvider).lastLatencyMs;
    } on Object {
      return null;
    }
  }

  int _readMemoryTranscriptCount({bool allowInitChat = true}) {
    try {
      if (!allowInitChat && !ref.read(chatProvider.exists)) {
        return 0;
      }
      return ref.read(chatProvider.notifier).memoryCacheCount;
    } on Object {
      return 0;
    }
  }

  int _readDraftCount() {
    try {
      return ref.read(draftsProvider).length;
    } on Object {
      return 0;
    }
  }
}

final diagnosticsProvider = NotifierProvider<DiagnosticsController, FeatherDiagnosticsState>(
  DiagnosticsController.new,
);
