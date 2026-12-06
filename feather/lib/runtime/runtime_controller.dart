import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/runtime_contract.dart';
import 'runtime_bridge.dart';

/// Optional pre-fetched initial [RuntimeStatus] overridden in `main()`'s
/// [ProviderScope] so frame 1 renders without waiting for a post-mount IPC call.
final initialRuntimeStatusProvider = Provider<RuntimeStatus?>((ref) => null);

/// Reactive controller managing the on-device local DSH runtime lifecycle.
class RuntimeController extends Notifier<RuntimeStatus> {
  int _buildGen = 0;
  int _actionGen = 0;
  int _streamEventCount = 0;

  @override
  RuntimeStatus build() {
    final bridge = ref.watch(runtimeBridgeProvider);
    final prefetched = ref.watch(initialRuntimeStatusProvider);
    final buildGen = ++_buildGen;
    _actionGen++;
    final eventsAtBuild = _streamEventCount;

    final subscription = bridge.statusStream.listen(
      (status) {
        if (!ref.mounted || _buildGen != buildGen) return;
        _streamEventCount++;
        state = status;
      },
      onError: (Object error, StackTrace _) {
        if (!ref.mounted || _buildGen != buildGen) return;
        _streamEventCount++;
        state = state.copyWith(phase: RuntimePhase.error, errorMessage: error.toString());
      },
    );
    ref.onDispose(() {
      _buildGen++;
      _actionGen++;
      unawaited(subscription.cancel());
    });

    if (prefetched == null) {
      unawaited(_loadInitialStatus(bridge, buildGen, eventsAtBuild));
    }
    return prefetched ?? RuntimeStatus.initial();
  }

  Future<void> _loadInitialStatus(
    FeatherRuntimeBridge bridge,
    int buildGen,
    int eventsAtBuild,
  ) async {
    try {
      final status = await bridge.getStatus();
      if (!ref.mounted || _buildGen != buildGen || _streamEventCount != eventsAtBuild) {
        return;
      }
      state = status;
    } on Object catch (error) {
      if (!ref.mounted || _buildGen != buildGen || _streamEventCount != eventsAtBuild) {
        return;
      }
      state = state.copyWith(phase: RuntimePhase.error, errorMessage: error.toString());
    }
  }

  Future<void> refresh() async {
    await _runStatusAction((bridge) => bridge.getStatus());
  }

  Future<bool> installAndStart() async {
    final status = await _runStatusAction((bridge) => bridge.installAndStart());
    return status != null && status.phase != RuntimePhase.error;
  }

  Future<bool> start() async {
    final status = await _runStatusAction((bridge) => bridge.start());
    return status != null &&
        status.phase != RuntimePhase.error &&
        status.phase != RuntimePhase.notInstalled;
  }

  Future<bool> stop() async {
    final status = await _runStatusAction((bridge) => bridge.stop());
    return status != null && status.phase != RuntimePhase.error && !status.isRunning;
  }

  Future<bool> restart() async {
    await stop();
    if (!ref.mounted) return false;
    return start();
  }

  Future<bool> uninstall() async {
    final status = await _runStatusAction((bridge) => bridge.uninstall());
    return status != null && status.phase != RuntimePhase.error;
  }

  Future<void> setTurnRunning(bool running) async {
    try {
      await ref.read(runtimeBridgeProvider).setTurnRunning(running);
    } on Object {
      // Best-effort foreground-service hint; ignore failures.
    }
  }

  Future<List<String>> fetchLogs() async {
    try {
      return await ref.read(runtimeBridgeProvider).getLogs();
    } on Object {
      return const [];
    }
  }

  /// Runs a bridge lifecycle command isolated from live `statusStream` events.
  ///
  /// Uses [_actionGen] (never bumped by `statusStream`) so intermediate progress
  /// events cannot swallow the command's final status or error.
  Future<RuntimeStatus?> _runStatusAction(
    Future<RuntimeStatus> Function(FeatherRuntimeBridge bridge) action,
  ) async {
    final buildGen = _buildGen;
    final actionGen = ++_actionGen;
    final eventsBefore = _streamEventCount;
    try {
      final status = await action(ref.read(runtimeBridgeProvider));
      if (!ref.mounted || _buildGen != buildGen || _actionGen != actionGen) {
        return null;
      }
      if (!_isStaleIntermediate(state, status, eventsBefore)) {
        state = status;
      }
      return state;
    } on Object catch (error) {
      if (!ref.mounted || _buildGen != buildGen || _actionGen != actionGen) {
        return null;
      }
      final failed = state.copyWith(phase: RuntimePhase.error, errorMessage: error.toString());
      state = failed;
      return failed;
    }
  }

  bool _isStaleIntermediate(RuntimeStatus current, RuntimeStatus incoming, int eventsBefore) {
    if (_streamEventCount == eventsBefore) return false;
    if (incoming.phase == RuntimePhase.error ||
        incoming.phase == RuntimePhase.running ||
        incoming.phase == RuntimePhase.notInstalled) {
      return false;
    }
    if (current.phase == RuntimePhase.running &&
        (incoming.phase == RuntimePhase.starting ||
            incoming.phase == RuntimePhase.downloading ||
            incoming.phase == RuntimePhase.extracting)) {
      return true;
    }
    if (current.phase == RuntimePhase.installed && incoming.phase == RuntimePhase.stopping) {
      return true;
    }
    return false;
  }
}

final runtimeStatusProvider = NotifierProvider<RuntimeController, RuntimeStatus>(RuntimeController.new);
