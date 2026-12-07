import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../runtime/runtime_bridge.dart';
import '../ui/chat/markdown_view.dart' show FeatherSyntaxCache;
import 'chat_state.dart';
import 'connection_state.dart';
import 'drafts_state.dart';
import 'shared_prefs_provider.dart';
import 'ssh_tunnel.dart';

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

/// Native Android runtime & storage metrics returned by `FeatherDiagnosticsBridge`.
class RuntimeDiagnostics {
  const RuntimeDiagnostics({
    required this.nativeExtractorAvailable,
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

/// Combined native runtime metrics, in-memory cache telemetry, and SSH TOFU
/// known-hosts inventory exposed by [diagnosticsProvider].
class FeatherDiagnosticsState {
  const FeatherDiagnosticsState({
    this.loading = false,
    this.native,
    this.memoryTranscriptCount = 0,
    this.syntaxCacheEntries = 0,
    this.syntaxCacheHits = 0,
    this.syntaxCacheMisses = 0,
    this.draftCount = 0,
    this.knownSshHostCount = 0,
    this.knownSshHosts = const [],
    this.connectionLatencyMs,
    this.lastActionMessage,
  });

  final bool loading;
  final RuntimeDiagnostics? native;
  final int memoryTranscriptCount;
  final int syntaxCacheEntries;
  final int syntaxCacheHits;
  final int syntaxCacheMisses;
  final int draftCount;
  final int knownSshHostCount;
  final List<KnownSshHost> knownSshHosts;
  final int? connectionLatencyMs;
  final String? lastActionMessage;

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
  }) {
    return FeatherDiagnosticsState(
      loading: loading ?? this.loading,
      native: clearNative ? null : (native ?? this.native),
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

  /// Clears in-memory LRU transcript cache and `FeatherSyntaxCache`.
  Future<void> purgeInMemoryCaches() async {
    try {
      ref.read(chatProvider.notifier).clearMemoryCache();
    } on Object {
      // Ignore if chatProvider cannot initialize in headless unit tests.
    }
    FeatherSyntaxCache.clear();
    if (!ref.mounted) return;
    state = _snapshotLocal(
      loading: _isBusy,
      native: state.native,
      lastActionMessage: 'Cleared in-memory transcript and syntax caches.',
    );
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
        state = _snapshotLocal(
          loading: _isBusy,
          native: state.native,
          lastActionMessage: 'Compile cache is only available on the Android runtime.',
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
    final knownHosts = prefs == null ? const <KnownSshHost>[] : listKnownSshHosts(prefs);
    return FeatherDiagnosticsState(
      loading: loading,
      native: native,
      memoryTranscriptCount: _readMemoryTranscriptCount(allowInitChat: allowInitChat),
      syntaxCacheEntries: FeatherSyntaxCache.length,
      syntaxCacheHits: FeatherSyntaxCache.hits,
      syntaxCacheMisses: FeatherSyntaxCache.misses,
      draftCount: _readDraftCount(),
      knownSshHostCount: knownHosts.length,
      knownSshHosts: knownHosts,
      connectionLatencyMs: _readConnectionLatencyMs(),
      lastActionMessage: lastActionMessage,
    );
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
