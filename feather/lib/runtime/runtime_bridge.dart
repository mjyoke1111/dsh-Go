import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/feather_platform.dart';
import '../core/runtime_contract.dart';
import 'desktop_diagnostics_bridge.dart';
import 'desktop_runtime_bridge.dart';
import 'desktop_secret_store.dart';

/// Platform abstraction for controlling the local DSH runtime.
abstract interface class FeatherRuntimeBridge {
  Stream<RuntimeStatus> get statusStream;
  Future<RuntimeStatus> getStatus();
  Future<RuntimeStatus> installAndStart();
  Future<RuntimeStatus> start();
  Future<RuntimeStatus> stop();
  Future<void> setTurnRunning(bool running);
  Future<List<String>> getLogs();
  Future<RuntimeStatus> uninstall();
}

const EventChannel _kDefaultRuntimeEventChannel = EventChannel(kFeatherRuntimeEventChannel);
Stream<Object?>? _sharedDefaultRuntimeEvents;

/// Shared raw broadcast stream for [kFeatherRuntimeEventChannel] so both
/// [MethodChannelRuntimeBridge] and [FeatherNetworkMonitor] multiplex over a
/// single native `EventChannel` handler without overwriting each other's
/// `BinaryMessenger` listener or triggering `FlutterError` on missing plugins.
Stream<Object?> _sharedDefaultRuntimeEventStream() {
  final existing = _sharedDefaultRuntimeEvents;
  if (existing != null) return existing;
  late final Stream<Object?> stream;
  stream = _openSafeEventStream(
    _kDefaultRuntimeEventChannel,
    onClosed: () {
      if (identical(_sharedDefaultRuntimeEvents, stream)) {
        _sharedDefaultRuntimeEvents = null;
      }
    },
  );
  _sharedDefaultRuntimeEvents = stream;
  return stream;
}

Stream<Object?> _openSafeEventStream(
  EventChannel channel, {
  void Function()? onClosed,
}) {
  // Custom fake EventChannel subclasses in tests override receiveBroadcastStream().
  if (channel.runtimeType != EventChannel) {
    return channel.receiveBroadcastStream().handleError(
      (Object _, StackTrace _) {},
      test: (error) => error is MissingPluginException || error is PlatformException,
    );
  }

  var listenerGen = 0;
  Future<void> pendingOp = Future<void>.value();

  late final StreamController<Object?> controller;
  controller = StreamController<Object?>.broadcast(
    onListen: () {
      final gen = ++listenerGen;
      try {
        final messenger = channel.binaryMessenger;
        final methodChannel = MethodChannel(channel.name, channel.codec, messenger);
        messenger.setMessageHandler(channel.name, (reply) async {
          if (gen != listenerGen) return null;
          if (reply == null) {
            listenerGen++;
            messenger.setMessageHandler(channel.name, null);
            onClosed?.call();
            if (!controller.isClosed) {
              await controller.close();
            }
          } else {
            try {
              if (!controller.isClosed) {
                controller.add(channel.codec.decodeEnvelope(reply));
              }
            } on PlatformException catch (error) {
              if (!controller.isClosed) {
                controller.addError(error);
              }
            }
          }
          return null;
        });
        pendingOp = pendingOp.then((_) async {
          if (gen != listenerGen || controller.isClosed) return;
          try {
            await methodChannel.invokeMethod<void>('listen');
          } on Object {
            if (gen == listenerGen) {
              messenger.setMessageHandler(channel.name, null);
            }
          }
        });
      } on Object {
        // Ignore non-Android / uninitialized binding environments.
      }
    },
    onCancel: () {
      final gen = ++listenerGen;
      if (controller.isClosed) return;
      try {
        final messenger = channel.binaryMessenger;
        final methodChannel = MethodChannel(channel.name, channel.codec, messenger);
        messenger.setMessageHandler(channel.name, null);
        pendingOp = pendingOp.then((_) async {
          // Never let a delayed cancel tear down a newly attached native sink.
          if (gen != listenerGen || controller.hasListener || controller.isClosed) return;
          try {
            await methodChannel.invokeMethod<void>('cancel');
          } on Object {
            // Ignore cleanup errors when no native plugin is attached.
          }
        });
      } on Object {
        // Ignore cleanup errors.
      }
    },
  );
  return controller.stream;
}

/// MethodChannel / EventChannel implementation backed by `FeatherRuntimePlugin.kt`.
class MethodChannelRuntimeBridge implements FeatherRuntimeBridge {
  MethodChannelRuntimeBridge({
    MethodChannel? methodChannel,
    this._eventChannel,
  }) : _methodChannel = methodChannel ?? const MethodChannel(kFeatherRuntimeMethodChannel);

  final MethodChannel _methodChannel;
  final EventChannel? _eventChannel;
  Stream<Object?>? _statusRawSource;
  Stream<RuntimeStatus>? _statusStream;

  @override
  Stream<RuntimeStatus> get statusStream {
    if (_eventChannel == null) {
      final shared = _sharedDefaultRuntimeEventStream();
      if (!identical(_statusRawSource, shared) || _statusStream == null) {
        _statusRawSource = shared;
        _statusStream = _wrapStatusStream(shared);
      }
      return _statusStream!;
    }
    return _statusStream ??= _wrapStatusStream(_openSafeEventStream(_eventChannel));
  }

  Stream<RuntimeStatus> _wrapStatusStream(Stream<Object?> rawStream) {
    return rawStream
        .map(_tryParseStatusEvent)
        .where((status) => status != null)
        .cast<RuntimeStatus>()
        .handleError(
          (Object _, StackTrace _) {},
          test: (error) => error is MissingPluginException || error is PlatformException,
        );
  }

  static RuntimeStatus? _tryParseStatusEvent(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    if (raw['type'] == kFeatherEventTypeNetworkChanged) return null;
    if (raw.containsKey('phase')) {
      return RuntimeStatus.fromMap(raw);
    }
    if (raw case {'type': 'status', 'status': final Map<Object?, Object?> nested}) {
      return RuntimeStatus.fromMap(nested);
    }
    return null;
  }

  @override
  Future<RuntimeStatus> getStatus() async {
    try {
      final raw = await _methodChannel.invokeMapMethod<Object?, Object?>('status');
      return raw == null ? RuntimeStatus.initial() : RuntimeStatus.fromMap(raw);
    } on MissingPluginException {
      return RuntimeStatus.initial();
    } on PlatformException catch (error) {
      return RuntimeStatus(
        phase: RuntimePhase.error,
        errorMessage: error.message ?? 'Failed to query runtime status (${error.code}).',
      );
    }
  }

  @override
  Future<RuntimeStatus> installAndStart() => _invokeStatusCommand(
    'installAndStart',
    missingFallback: const RuntimeStatus(
      phase: RuntimePhase.error,
      errorMessage: 'On-device runtime is only available on Android.',
    ),
  );

  @override
  Future<RuntimeStatus> start() => _invokeStatusCommand(
    'start',
    missingFallback: const RuntimeStatus(
      phase: RuntimePhase.error,
      errorMessage: 'On-device runtime is only available on Android.',
    ),
  );

  @override
  Future<RuntimeStatus> stop() => _invokeStatusCommand(
    'stop',
    missingFallback: RuntimeStatus.initial(),
  );

  @override
  Future<void> setTurnRunning(bool running) async {
    try {
      await _methodChannel.invokeMethod<void>('setTurnRunning', {'running': running});
    } on MissingPluginException {
      // Non-Android host or test environment without native plugin.
    } on PlatformException {
      // Best-effort foreground-service hint.
    }
  }

  @override
  Future<List<String>> getLogs() async {
    try {
      final raw = await _methodChannel.invokeListMethod<Object?>('logs');
      if (raw == null) return const [];
      return [
        for (final entry in raw)
          if (entry != null) entry.toString(),
      ];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<RuntimeStatus> uninstall() => _invokeStatusCommand(
    'uninstall',
    missingFallback: RuntimeStatus.initial(),
  );

  Future<RuntimeStatus> _invokeStatusCommand(
    String method, {
    required RuntimeStatus missingFallback,
  }) async {
    try {
      final raw = await _methodChannel.invokeMapMethod<Object?, Object?>(method);
      if (raw == null) return await getStatus();
      return RuntimeStatus.fromMap(raw);
    } on MissingPluginException {
      return missingFallback;
    } on PlatformException catch (error) {
      return RuntimeStatus(
        phase: RuntimePhase.error,
        errorMessage: error.message ?? 'Runtime command "$method" failed (${error.code}).',
      );
    }
  }
}

/// Platform abstraction for encrypting and decrypting persisted host credentials.
abstract interface class FeatherSecretStore {
  /// Prefix marking persisted values encrypted by [encryptSecret].
  static const String encryptedPrefix = 'enc:v1:';

  static bool isEncrypted(String? value) => value != null && value.startsWith(encryptedPrefix);

  Future<String> encryptSecret(String plaintext);
  Future<String?> decryptSecret(String stored);
  Future<String?> decryptNullable(String? stored);
}

/// Hardware-backed secret encryption helper backed by Android Keystore via
/// `MethodChannel(kFeatherRuntimeMethodChannel)` (`encryptSecret` / `decryptSecret`).
///
/// Fails closed in production when the native Keystore plugin is unavailable;
/// falls back to plaintext only under `FLUTTER_TEST` unit test bindings.
class FeatherSecureStorage implements FeatherSecretStore {
  const FeatherSecureStorage({
    MethodChannel? methodChannel,
  }) : _methodChannel = methodChannel ?? const MethodChannel(kFeatherRuntimeMethodChannel);

  /// Prefix marking persisted values encrypted by [encryptSecret].
  static const String encryptedPrefix = FeatherSecretStore.encryptedPrefix;

  final MethodChannel _methodChannel;

  static bool isEncrypted(String? value) => FeatherSecretStore.isEncrypted(value);

  /// Encrypts [plaintext] using the native Keystore channel.
  ///
  /// Fails closed by propagating [PlatformException] if Android Keystore fails
  /// or if the native plugin is unavailable outside `FLUTTER_TEST`.
  @override
  Future<String> encryptSecret(String plaintext) async {
    if (plaintext.isEmpty) return plaintext;
    try {
      final encrypted = await _methodChannel.invokeMethod<String>(
        kFeatherMethodEncryptSecret,
        <String, Object?>{
          'plaintext': plaintext,
          'value': plaintext,
          'text': plaintext,
        },
      );
      if (encrypted == null || encrypted.isEmpty || encrypted == plaintext) {
        throw PlatformException(
          code: 'keystore_encrypt_failed',
          message: 'Native Keystore returned an empty or unencrypted value.',
        );
      }
      return isEncrypted(encrypted) ? encrypted : '$encryptedPrefix$encrypted';
    } on MissingPluginException {
      if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
        return plaintext;
      }
      throw PlatformException(
        code: 'keystore_unavailable',
        message: 'Native Keystore plugin is unavailable.',
      );
    }
  }

  /// Decrypts [stored] if it carries [encryptedPrefix].
  ///
  /// Returns [stored] unchanged for legacy unencrypted entries. Returns `null`
  /// when native decryption fails, throws [PlatformException], or the native
  /// Keystore plugin is unavailable ([MissingPluginException]) for an
  /// `enc:v1:...` blob so callers never mistake ciphertext for plaintext.
  @override
  Future<String?> decryptSecret(String stored) async {
    if (stored.isEmpty || !isEncrypted(stored)) return stored;
    try {
      return await _methodChannel.invokeMethod<String>(
        kFeatherMethodDecryptSecret,
        <String, Object?>{
          'ciphertext': stored,
          'value': stored,
          'text': stored,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> decryptNullable(String? stored) async {
    if (stored == null || stored.isEmpty) return stored;
    return decryptSecret(stored);
  }
}

/// Streams Android network availability transitions (`{'type': 'networkChanged', 'available': bool}`)
/// from [kFeatherRuntimeEventChannel], gracefully returning an empty stream when
/// no native plugin is attached.
class FeatherNetworkMonitor {
  FeatherNetworkMonitor({this._eventChannel});

  final EventChannel? _eventChannel;
  Stream<Object?>? _networkRawSource;
  Stream<bool>? _networkChanges;

  Stream<bool> get networkChanges {
    if (_eventChannel == null) {
      final shared = _sharedDefaultRuntimeEventStream();
      if (!identical(_networkRawSource, shared) || _networkChanges == null) {
        _networkRawSource = shared;
        _networkChanges = _wrapNetworkChangesStream(shared);
      }
      return _networkChanges!;
    }
    return _networkChanges ??= _wrapNetworkChangesStream(_openSafeEventStream(_eventChannel));
  }

  Stream<bool> _wrapNetworkChangesStream(Stream<Object?> rawStream) {
    try {
      return rawStream
          .map(_tryParseNetworkChanged)
          .where((available) => available != null)
          .cast<bool>()
          .handleError(
            (Object _, StackTrace _) {},
            test: (error) => error is MissingPluginException || error is PlatformException,
          );
    } on Object {
      return const Stream<bool>.empty();
    }
  }

  static bool? _tryParseNetworkChanged(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    if (raw['type'] == kFeatherEventTypeNetworkChanged && raw['available'] is bool) {
      return raw['available'] as bool;
    }
    return null;
  }
}

/// Platform abstraction for querying local runtime diagnostics and clearing
/// Node compile caches.
abstract interface class FeatherRuntimeDiagnostics {
  Future<Map<String, Object?>?> fetchDiagnostics();
  Future<int?> clearCompileCache();
}

/// Platform bridge for native Android runtime diagnostics and Node 24
/// compile-cache maintenance via [kFeatherRuntimeMethodChannel].
class FeatherDiagnosticsBridge implements FeatherRuntimeDiagnostics {
  const FeatherDiagnosticsBridge({
    MethodChannel? methodChannel,
  }) : _methodChannel = methodChannel ?? const MethodChannel(kFeatherRuntimeMethodChannel);

  final MethodChannel _methodChannel;

  /// Queries native runtime diagnostics (`diagnostics` method).
  ///
  /// Returns `null` when the native plugin is unavailable or fails.
  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async {
    try {
      final raw = await _methodChannel.invokeMapMethod<Object?, Object?>(
        kFeatherMethodDiagnostics,
      );
      if (raw == null) return null;
      return <String, Object?>{
        for (final entry in raw.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
    } on Object {
      return null;
    }
  }

  /// Clears the on-device Node compile cache (`clearCompileCache` method)
  /// and returns the number of bytes freed, or `null` when unavailable.
  @override
  Future<int?> clearCompileCache() async {
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        kFeatherMethodClearCompileCache,
      );
      if (raw is num) return raw.toInt();
      if (raw is Map<Object?, Object?>) {
        final freed = raw['freedBytes'] ?? raw['bytesFreed'] ?? raw['bytes'];
        if (freed is num) return freed.toInt();
      }
      return null;
    } on Object {
      return null;
    }
  }
}

final runtimeBridgeProvider = Provider<FeatherRuntimeBridge>((ref) {
  final platform = ref.watch(featherPlatformProvider);
  if (platform.supportsAndroidLocalRuntime) {
    return MethodChannelRuntimeBridge();
  }
  if (platform.supportsDesktopLocalEngine) {
    final bridge = DesktopProcessRuntimeBridge();
    ref.onDispose(() => unawaited(bridge.dispose()));
    return bridge;
  }
  return const UnsupportedLocalRuntimeBridge();
});

final secureStorageProvider = Provider<FeatherSecretStore>((ref) {
  final platform = ref.watch(featherPlatformProvider);
  if (platform.isDesktop) {
    final store = DesktopSecretStore();
    ref.onDispose(store.dispose);
    return store;
  }
  return const FeatherSecureStorage();
});

final networkMonitorProvider = Provider<FeatherNetworkMonitor>((ref) => FeatherNetworkMonitor());

final diagnosticsBridgeProvider = Provider<FeatherRuntimeDiagnostics>((ref) {
  final platform = ref.watch(featherPlatformProvider);
  if (platform.supportsAndroidLocalRuntime) {
    return const FeatherDiagnosticsBridge();
  }
  if (platform.supportsDesktopLocalEngine) {
    final bridge = ref.watch(runtimeBridgeProvider);
    return DesktopRuntimeDiagnostics(
      platform: platform,
      runtimeBridge: bridge is DesktopProcessRuntimeBridge ? bridge : null,
    );
  }
  return const NoopRuntimeDiagnostics();
});
