import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/runtime_contract.dart';
import 'runtime_bridge.dart';

/// Reactive controller managing the on-device local DSH runtime lifecycle.
class RuntimeController extends Notifier<RuntimeStatus> {
  int _generation = 0;

  @override
  RuntimeStatus build() {
    final bridge = ref.watch(runtimeBridgeProvider);
    final generation = ++_generation;

    final subscription = bridge.statusStream.listen(
      (status) {
        if (!ref.mounted) return;
        _generation++;
        state = status;
      },
      onError: (Object error, StackTrace _) {
        if (!ref.mounted) return;
        _generation++;
        state = state.copyWith(phase: RuntimePhase.error, errorMessage: error.toString());
      },
    );
    ref.onDispose(subscription.cancel);

    unawaited(_loadInitialStatus(bridge, generation));
    return RuntimeStatus.initial();
  }

  Future<void> _loadInitialStatus(FeatherRuntimeBridge bridge, int generation) async {
    try {
      final status = await bridge.getStatus();
      if (!ref.mounted || _generation != generation) return;
      state = status;
    } on Object catch (error) {
      if (!ref.mounted || _generation != generation) return;
      state = state.copyWith(phase: RuntimePhase.error, errorMessage: error.toString());
    }
  }

  Future<void> refresh() => _runStatusAction((bridge) => bridge.getStatus());

  Future<void> installAndStart() => _runStatusAction((bridge) => bridge.installAndStart());

  Future<void> start() => _runStatusAction((bridge) => bridge.start());

  Future<void> stop() => _runStatusAction((bridge) => bridge.stop());

  Future<void> restart() async {
    await stop();
    if (!ref.mounted) return;
    await start();
  }

  Future<void> uninstall() => _runStatusAction((bridge) => bridge.uninstall());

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

  Future<void> _runStatusAction(Future<RuntimeStatus> Function(FeatherRuntimeBridge bridge) action) async {
    final generation = ++_generation;
    try {
      final status = await action(ref.read(runtimeBridgeProvider));
      if (!ref.mounted || _generation != generation) return;
      state = status;
    } on Object catch (error) {
      if (!ref.mounted || _generation != generation) return;
      state = state.copyWith(phase: RuntimePhase.error, errorMessage: error.toString());
    }
  }
}

final runtimeStatusProvider = NotifierProvider<RuntimeController, RuntimeStatus>(RuntimeController.new);
