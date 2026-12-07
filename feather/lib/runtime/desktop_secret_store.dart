import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart' show FastAesGcmCipher;

import 'runtime_bridge.dart';

/// Fail-closed desktop [FeatherSecretStore] backed by AES-256-GCM
/// ([FastAesGcmCipher]) and a user-scoped 32-byte master keyfile.
///
/// Ciphertext format: `enc:v1:<base64(iv12 || ciphertext || gcmTag16)>`.
/// Every encryption generates a fresh 12-byte IV from [Random.secure].
/// Errors during key loading, key creation, or encryption propagate rather than
/// falling back to plaintext.
class DesktopSecretStore implements FeatherSecretStore {
  DesktopSecretStore({
    String? keyFilePath,
    this._environment,
    bool? isWindowsOverride,
    bool? isMacOsOverride,
  }) : _explicitKeyFilePath = keyFilePath,
       _isWindows = isWindowsOverride ?? Platform.isWindows,
       _isMacOs = isMacOsOverride ?? Platform.isMacOS;

  static const int _keyLengthBytes = 32;
  static const int _ivLengthBytes = 12;
  static const int _tagLengthBytes = 16;

  static final Random _secureRandom = Random.secure();

  final String? _explicitKeyFilePath;
  final Map<String, String>? _environment;
  final bool _isWindows;
  final bool _isMacOs;

  FastAesGcmCipher? _cachedCipher;
  String? _cachedKeyPath;
  Future<FastAesGcmCipher>? _pendingKeyLoad;

  /// Resolves the platform-specific master keyfile path.
  String resolveKeyFilePath() {
    final explicit = _explicitKeyFilePath?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }

    final env = _environment ?? Platform.environment;
    if (_isWindows) {
      final appData = env['APPDATA']?.trim();
      if (appData != null && appData.isNotEmpty) {
        return _join(appData, const <String>['dsh-feather', 'master.key'], isWindows: true);
      }
      final userProfile = env['USERPROFILE']?.trim();
      if (userProfile != null && userProfile.isNotEmpty) {
        return _join(
          userProfile,
          const <String>['AppData', 'Roaming', 'dsh-feather', 'master.key'],
          isWindows: true,
        );
      }
      throw StateError('Unable to resolve %APPDATA% for desktop master key storage.');
    }

    if (_isMacOs) {
      final home = env['HOME']?.trim();
      if (home != null && home.isNotEmpty) {
        return _join(
          home,
          const <String>['Library', 'Application Support', 'dsh-feather', 'master.key'],
          isWindows: false,
        );
      }
      throw StateError('Unable to resolve HOME for macOS master key storage.');
    }

    final xdgConfig = env['XDG_CONFIG_HOME']?.trim();
    if (xdgConfig != null && xdgConfig.isNotEmpty) {
      return _join(xdgConfig, const <String>['dsh-feather', 'master.key'], isWindows: false);
    }
    final home = env['HOME']?.trim();
    if (home != null && home.isNotEmpty) {
      return _join(home, const <String>['.config', 'dsh-feather', 'master.key'], isWindows: false);
    }
    throw StateError('Unable to resolve XDG_CONFIG_HOME or HOME for Linux master key storage.');
  }

  @override
  Future<String> encryptSecret(String plaintext) async {
    if (plaintext.isEmpty) return plaintext;

    final cipher = await _loadOrCreateCipher();
    final iv = _randomBytes(_ivLengthBytes);
    final plainBytes = Uint8List.fromList(utf8.encode(plaintext));
    final cipherAndTag = cipher.encrypt(nonce: iv, plaintext: plainBytes);

    final payload = Uint8List(_ivLengthBytes + cipherAndTag.length);
    payload.setRange(0, _ivLengthBytes, iv);
    payload.setRange(_ivLengthBytes, payload.length, cipherAndTag);
    return '${FeatherSecretStore.encryptedPrefix}${base64.encode(payload)}';
  }

  @override
  Future<String?> decryptSecret(String stored) async {
    if (stored.isEmpty || !FeatherSecretStore.isEncrypted(stored)) {
      return stored;
    }

    final encoded = stored.substring(FeatherSecretStore.encryptedPrefix.length);
    if (encoded.isEmpty) return null;

    final Uint8List payload;
    try {
      payload = base64.decode(encoded);
    } on Object {
      return null;
    }
    if (payload.length < _ivLengthBytes + _tagLengthBytes) {
      return null;
    }

    final FastAesGcmCipher? cipher;
    try {
      cipher = await _loadExistingCipher();
    } on Object {
      return null;
    }
    if (cipher == null) return null;

    final iv = Uint8List.sublistView(payload, 0, _ivLengthBytes);
    final cipherAndTag = Uint8List.sublistView(payload, _ivLengthBytes);
    try {
      final plainBytes = cipher.decrypt(nonce: iv, ciphertextAndTag: cipherAndTag);
      return utf8.decode(plainBytes, allowMalformed: false);
    } on Object {
      return null;
    }
  }

  @override
  Future<String?> decryptNullable(String? stored) async {
    if (stored == null || stored.isEmpty) return stored;
    return decryptSecret(stored);
  }

  void _replaceCachedCipher(FastAesGcmCipher? next, String? keyPath) {
    final prev = _cachedCipher;
    _cachedCipher = next;
    _cachedKeyPath = keyPath;
    if (prev != null && !identical(prev, next)) {
      prev.dispose();
    }
  }

  /// Releases the cached AES-GCM key schedule and native slab, if any.
  void dispose() {
    _replaceCachedCipher(null, null);
  }

  Future<FastAesGcmCipher> _loadOrCreateCipher() async {
    final keyPath = resolveKeyFilePath();
    final existingCipher = _cachedCipher;
    if (existingCipher != null && _cachedKeyPath == keyPath && _isExistingRegularFile(keyPath)) {
      _assertNotSymlink(File(keyPath).parent.path);
      return existingCipher;
    }

    final inFlight = _pendingKeyLoad;
    if (inFlight != null) return inFlight;

    final future = _loadOrCreateCipherInternal(keyPath);
    _pendingKeyLoad = future;
    try {
      return await future;
    } finally {
      if (identical(_pendingKeyLoad, future)) {
        _pendingKeyLoad = null;
      }
    }
  }

  Future<FastAesGcmCipher> _loadOrCreateCipherInternal(String keyPath) async {
    final keyFile = File(keyPath);
    final parentDir = keyFile.parent;

    _assertNotSymlink(parentDir.path);
    _assertNotSymlink(keyPath);

    final existingType = FileSystemEntity.typeSync(keyPath, followLinks: false);
    if (existingType == FileSystemEntityType.file) {
      final keyBytes = await _readValidatedKeyFile(keyFile);
      final cipher = FastAesGcmCipher(keyBytes);
      _replaceCachedCipher(cipher, keyPath);
      return cipher;
    }
    if (existingType != FileSystemEntityType.notFound) {
      throw FileSystemException('Master key path is not a regular file', keyPath);
    }

    await parentDir.create(recursive: true);
    _assertNotSymlink(parentDir.path);
    if (!_isWindows) {
      await _chmod(parentDir.path, '700');
    }

    final generatedKey = _randomBytes(_keyLengthBytes);
    final tempPath = '$keyPath.tmp.$pid.${_randomHex(8)}';
    final tempFile = File(tempPath);

    try {
      await tempFile.create(exclusive: true);
      if (!_isWindows) {
        await _chmod(tempPath, '600');
      }
      await tempFile.writeAsBytes(generatedKey, flush: true);

      // Re-check before atomic rename in case another process created the key concurrently.
      _assertNotSymlink(keyPath);
      final postWriteType = FileSystemEntity.typeSync(keyPath, followLinks: false);
      if (postWriteType == FileSystemEntityType.file) {
        await _safeDelete(tempFile);
        final keyBytes = await _readValidatedKeyFile(keyFile);
        final cipher = FastAesGcmCipher(keyBytes);
        _replaceCachedCipher(cipher, keyPath);
        return cipher;
      }
      if (postWriteType != FileSystemEntityType.notFound) {
        throw FileSystemException('Master key path is not a regular file', keyPath);
      }

      await tempFile.rename(keyPath);
      if (!_isWindows) {
        await _chmod(keyPath, '600');
      }

      final cipher = FastAesGcmCipher(generatedKey);
      _replaceCachedCipher(cipher, keyPath);
      return cipher;
    } on Object {
      await _safeDelete(tempFile);
      rethrow;
    }
  }

  Future<FastAesGcmCipher?> _loadExistingCipher() async {
    final keyPath = resolveKeyFilePath();
    final keyFile = File(keyPath);

    _assertNotSymlink(keyFile.parent.path);
    _assertNotSymlink(keyPath);

    final entityType = FileSystemEntity.typeSync(keyPath, followLinks: false);
    if (entityType == FileSystemEntityType.notFound || entityType != FileSystemEntityType.file) {
      _replaceCachedCipher(null, null);
      return null;
    }

    final existingCipher = _cachedCipher;
    if (existingCipher != null && _cachedKeyPath == keyPath) {
      return existingCipher;
    }

    final keyBytes = await _readValidatedKeyFile(keyFile);
    final cipher = FastAesGcmCipher(keyBytes);
    _replaceCachedCipher(cipher, keyPath);
    return cipher;
  }

  Future<Uint8List> _readValidatedKeyFile(File keyFile) async {
    _assertNotSymlink(keyFile.path);
    if (!_isWindows) {
      final stat = FileStat.statSync(keyFile.path);
      if ((stat.mode & 0x077) != 0) {
        await _chmod(keyFile.path, '600');
        final rechecked = FileStat.statSync(keyFile.path);
        if ((rechecked.mode & 0x077) != 0) {
          throw FileSystemException('Master keyfile permissions are too permissive', keyFile.path);
        }
      }
    }
    final bytes = await keyFile.readAsBytes();
    if (bytes.length != _keyLengthBytes) {
      throw FormatException(
        'Invalid desktop master key length: expected $_keyLengthBytes bytes, got ${bytes.length}.',
      );
    }
    return bytes;
  }

  static void _assertNotSymlink(String path) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw FileSystemException('Refusing symlink in secret storage path', path);
    }
  }

  static bool _isExistingRegularFile(String path) {
    try {
      return FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file;
    } on Object {
      return false;
    }
  }

  static Future<void> _chmod(String path, String mode) async {
    final result = await Process.run('chmod', <String>[mode, path], runInShell: false);
    if (result.exitCode != 0) {
      throw FileSystemException('Failed to set mode $mode on $path: ${result.stderr}', path);
    }
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } on Object {
      // Ignore cleanup errors for temporary key files.
    }
  }

  static Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _secureRandom.nextInt(256);
    }
    return out;
  }

  static String _randomHex(int byteLength) {
    final bytes = _randomBytes(byteLength);
    final buf = StringBuffer();
    for (final b in bytes) {
      buf.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  static String _join(String root, List<String> segments, {required bool isWindows}) {
    final sep = isWindows ? r'\' : '/';
    var current = root;
    while (current.endsWith('/') || current.endsWith(r'\')) {
      current = current.substring(0, current.length - 1);
    }
    return <String>[current, ...segments].join(sep);
  }
}
