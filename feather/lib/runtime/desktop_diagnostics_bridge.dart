import 'dart:async';
import 'dart:io';

import '../core/feather_platform.dart';
import 'desktop_runtime_bridge.dart';
import 'runtime_bridge.dart';

/// Runs `dsh --version` for diagnostics reporting.
typedef DesktopVersionRunner = Future<String?> Function(String binaryPath);

/// Desktop [FeatherRuntimeDiagnostics] reporting local `dsh` CLI metadata,
/// active child PID, and optional `NODE_COMPILE_CACHE` statistics.
class DesktopRuntimeDiagnostics implements FeatherRuntimeDiagnostics {
  DesktopRuntimeDiagnostics({
    required this.platform,
    this.runtimeBridge,
    this._environment,
    this._binaryLocator,
    this._versionRunner,
    bool? isWindowsOverride,
  }) : _isWindows = isWindowsOverride ?? platform.os == FeatherHostOs.windows;

  static const int _maxWalkEntries = 4000;

  final FeatherPlatform platform;
  final DesktopProcessRuntimeBridge? runtimeBridge;
  final Map<String, String>? _environment;
  final DesktopBinaryLocator? _binaryLocator;
  final DesktopVersionRunner? _versionRunner;
  final bool _isWindows;

  String? _cachedVersionBinary;
  String? _cachedVersionValue;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async {
    final binaryPath = await _locateBinary();
    final version = binaryPath == null ? null : await _resolveVersion(binaryPath);
    final cacheStats = await _inspectCompileCache();
    final pid = runtimeBridge?.activePid;

    return <String, Object?>{
      'nativeExtractorAvailable': false,
      'launchMethod': DesktopProcessRuntimeBridge.launchMethodName,
      'platformName': platform.platformName,
      'binaryPath': ?binaryPath,
      'runtimeVersion': ?version,
      'processPid': ?pid,
      'compileCacheBytes': cacheStats.bytes,
      'compileCacheFiles': cacheStats.files,
    };
  }

  @override
  Future<int?> clearCompileCache() async {
    final cacheDirPath = _validatedCompileCacheDir();
    if (cacheDirPath == null) return null;

    var freedBytes = 0;
    try {
      final dir = Directory(cacheDirPath);
      await for (final entity in dir.list(recursive: false, followLinks: false)) {
        freedBytes += await _deleteEntitySafely(entity);
      }
      return freedBytes;
    } on Object {
      return null;
    }
  }

  Future<String?> _locateBinary() async {
    if (_binaryLocator != null) {
      return _binaryLocator();
    }
    if (runtimeBridge != null) {
      return runtimeBridge!.locateBinary();
    }
    return DesktopProcessRuntimeBridge.defaultLocateDshBinary(
      environment: _environment,
      isWindowsOverride: _isWindows,
    );
  }

  Future<String?> _resolveVersion(String binaryPath) async {
    if (_cachedVersionBinary == binaryPath && _cachedVersionValue != null) {
      return _cachedVersionValue;
    }

    String? version;
    try {
      if (_versionRunner != null) {
        version = await _versionRunner(binaryPath);
      } else {
        version = await _runDshVersion(binaryPath);
      }
    } on Object {
      version = null;
    }
    final cleaned = version?.trim();
    if (cleaned != null && cleaned.isNotEmpty) {
      _cachedVersionBinary = binaryPath;
      _cachedVersionValue = cleaned;
      return cleaned;
    }
    return null;
  }

  Future<String?> _runDshVersion(String binaryPath) async {
    final cmd = DesktopProcessRuntimeBridge.buildSafeDesktopCommand(
      binaryPath,
      const <String>['--version'],
      isWindows: _isWindows,
    );

    final result = await Process.run(
      cmd.executable,
      cmd.arguments,
      runInShell: false,
      environment: _environment,
    ).timeout(const Duration(seconds: 2));
    if (result.exitCode != 0) return null;
    final stdout = '${result.stdout}'.trim();
    if (stdout.isEmpty) return null;
    final firstLine = stdout.split('\n').first.trim();
    return firstLine.isEmpty ? null : firstLine;
  }

  String? _validatedCompileCacheDir() {
    final env = _environment ?? Platform.environment;
    final raw = env['NODE_COMPILE_CACHE']?.trim();
    if (raw == null || raw.isEmpty) return null;
    if (_isFilesystemRoot(raw)) return null;

    try {
      final type = FileSystemEntity.typeSync(raw, followLinks: false);
      if (type != FileSystemEntityType.directory) return null;
      return raw;
    } on Object {
      return null;
    }
  }

  Future<({int bytes, int files})> _inspectCompileCache() async {
    final cacheDirPath = _validatedCompileCacheDir();
    if (cacheDirPath == null) return (bytes: 0, files: 0);

    var bytes = 0;
    var files = 0;
    var visited = 0;
    try {
      final dir = Directory(cacheDirPath);
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (++visited > _maxWalkEntries) break;
        if (entity is File) {
          final stat = await entity.stat();
          if (stat.type == FileSystemEntityType.file) {
            files++;
            bytes += stat.size;
          }
        }
      }
    } on Object {
      // Best-effort cache measurement.
    }
    return (bytes: bytes, files: files);
  }

  Future<int> _deleteEntitySafely(FileSystemEntity entity) async {
    final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      // Never traverse or follow symlinks; remove only the link itself.
      await Link(entity.path).delete();
      return 0;
    }
    if (type == FileSystemEntityType.file) {
      final file = File(entity.path);
      final size = (await file.stat()).size;
      await file.delete();
      return size;
    }
    if (type == FileSystemEntityType.directory) {
      var freed = 0;
      final subDir = Directory(entity.path);
      await for (final child in subDir.list(recursive: false, followLinks: false)) {
        freed += await _deleteEntitySafely(child);
      }
      await subDir.delete();
      return freed;
    }
    return 0;
  }

  static final RegExp _windowsDriveRootPattern = RegExp(r'^[A-Za-z]:[/\\]?$');

  static bool _isFilesystemRoot(String path) {
    final trimmed = path.trim();
    if (trimmed == '/' || trimmed == r'\') return true;
    return _windowsDriveRootPattern.hasMatch(trimmed);
  }
}

/// No-op [FeatherRuntimeDiagnostics] used on platforms without a local engine
/// (such as iOS).
class NoopRuntimeDiagnostics implements FeatherRuntimeDiagnostics {
  const NoopRuntimeDiagnostics();

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() => Future<Map<String, Object?>?>.value(null);

  @override
  Future<int?> clearCompileCache() => Future<int?>.value(null);
}
