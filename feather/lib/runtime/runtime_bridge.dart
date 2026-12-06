import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/runtime_contract.dart';

/// Platform abstraction for controlling the on-device Android DSH runtime.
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

/// MethodChannel / EventChannel implementation backed by `FeatherRuntimePlugin.kt`.
class MethodChannelRuntimeBridge implements FeatherRuntimeBridge {
  MethodChannelRuntimeBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _methodChannel = methodChannel ?? const MethodChannel(kFeatherRuntimeMethodChannel),
       _eventChannel = eventChannel ?? const EventChannel(kFeatherRuntimeEventChannel);

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  Stream<RuntimeStatus>? _statusStream;

  @override
  Stream<RuntimeStatus> get statusStream => _statusStream ??= _createStatusStream();

  Stream<RuntimeStatus> _createStatusStream() {
    return _eventChannel
        .receiveBroadcastStream()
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
    } on PlatformException {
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

final runtimeBridgeProvider = Provider<FeatherRuntimeBridge>((ref) => MethodChannelRuntimeBridge());
