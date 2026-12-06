import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/hosts_state.dart';
import '../state/settings_state.dart';
import 'runtime_controller.dart';

/// Default timing thresholds for on-device engine auto-hibernation.
class EngineHibernatePolicy {
  const EngineHibernatePolicy._();

  static const Duration backgroundIdleTimeout = Duration(minutes: 3);
  static const Duration remoteSwitchTimeout = Duration(seconds: 15);
}

/// Pure, timer-driven auto-hibernate state machine that can be unit-tested
/// directly with `fakeAsync` or `testWidgets` without platform channels.
class EngineHibernateScheduler {
  EngineHibernateScheduler({
    required Future<void> Function() stopEngine,
    required Future<void> Function() startEngine,
    required bool Function() isEngineRunning,
    this.backgroundTimeout = EngineHibernatePolicy.backgroundIdleTimeout,
    this.remoteTimeout = EngineHibernatePolicy.remoteSwitchTimeout,
    bool enabled = true,
    void Function(bool hibernated)? onHibernatedChanged,
  }) : _stopEngine = stopEngine,
       _startEngine = startEngine,
       _isEngineRunning = isEngineRunning,
       _enabled = enabled,
       _onHibernatedChanged = onHibernatedChanged;

  final Future<void> Function() _stopEngine;
  final Future<void> Function() _startEngine;
  final bool Function() _isEngineRunning;
  final Duration backgroundTimeout;
  final Duration remoteTimeout;
  final void Function(bool hibernated)? _onHibernatedChanged;

  bool _enabled;
  bool _isForeground = true;
  bool _isLocalHost = true;
  bool _turnActive = false;
  bool _hibernated = false;
  bool _stopping = false;
  bool _waking = false;
  bool _disposed = false;

  Timer? _timer;
  Duration? _armedTimeout;

  bool get isHibernated => _hibernated;
  bool get enabled => _enabled;
  bool get hasPendingTimer => _timer?.isActive ?? false;
  Duration? get pendingTimeout => _armedTimeout;

  void onAppLifecycleChanged(AppLifecycleState state) {
    if (_disposed) return;
    switch (state) {
      case AppLifecycleState.resumed:
        _isForeground = true;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _isForeground = false;
      case AppLifecycleState.inactive:
        return;
    }
    _evaluate();
  }

  void onActiveHostChanged(bool isLocal) {
    if (_disposed || _isLocalHost == isLocal) return;
    _isLocalHost = isLocal;
    _evaluate();
  }

  void onTurnActivityChanged(bool active) {
    if (_disposed || _turnActive == active) return;
    _turnActive = active;
    _evaluate();
  }

  void onEngineRunningChanged(bool running) {
    if (_disposed) return;
    if (running && _hibernated && !_stopping && !_waking) {
      _setHibernated(false);
    }
    _evaluate();
  }

  void setEnabled(bool enabled) {
    if (_disposed || _enabled == enabled) return;
    _enabled = enabled;
    _evaluate();
  }

  Future<void> wakeIfHibernated() async {
    if (_disposed || !_hibernated || _waking) return;
    _cancelTimer();
    _waking = true;
    try {
      await _startEngine();
      if (!_disposed) {
        _setHibernated(false);
      }
    } finally {
      _waking = false;
    }
  }

  void dispose() {
    _disposed = true;
    _cancelTimer();
  }

  void _evaluate() {
    if (_disposed) return;

    // Returning to the local host in the foreground wakes a hibernated engine.
    if (_isForeground && _isLocalHost) {
      _cancelTimer();
      if (_hibernated) {
        unawaited(wakeIfHibernated());
      }
      return;
    }

    if (!_enabled || _turnActive || !_isEngineRunning()) {
      _cancelTimer();
      return;
    }

    final desiredTimeout = !_isLocalHost ? remoteTimeout : backgroundTimeout;
    if (_timer != null && _timer!.isActive && _armedTimeout == desiredTimeout) {
      return;
    }

    _cancelTimer();
    _armedTimeout = desiredTimeout;
    _timer = Timer(desiredTimeout, () {
      _timer = null;
      _armedTimeout = null;
      unawaited(_hibernateNow());
    });
  }

  Future<void> _hibernateNow() async {
    if (_disposed || _stopping || !_enabled || _turnActive || !_isEngineRunning()) {
      return;
    }
    if (_isForeground && _isLocalHost) return;

    _stopping = true;
    try {
      await _stopEngine();
      if (_disposed) return;
      _setHibernated(true);
    } finally {
      _stopping = false;
    }

    if (!_disposed && _hibernated && _isForeground && _isLocalHost) {
      await wakeIfHibernated();
    }
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
    _armedTimeout = null;
  }

  void _setHibernated(bool value) {
    if (_hibernated == value) return;
    _hibernated = value;
    _onHibernatedChanged?.call(value);
  }
}

/// Riverpod controller tracking whether the on-device local engine is currently
/// auto-hibernated (`true`) or not (`false`).
class EngineHibernateController extends Notifier<bool> {
  EngineHibernateController({
    this.backgroundTimeout = EngineHibernatePolicy.backgroundIdleTimeout,
    this.remoteTimeout = EngineHibernatePolicy.remoteSwitchTimeout,
  });

  final Duration backgroundTimeout;
  final Duration remoteTimeout;
  late EngineHibernateScheduler _scheduler;

  @override
  bool build() {
    var initialEnabled = true;
    var initialIsLocal = true;

    try {
      initialEnabled = ref.read(settingsProvider).autoHibernate;
      ref.listen<bool>(
        settingsProvider.select((s) => s.autoHibernate),
        (_, next) => _scheduler.setEnabled(next),
      );
    } on Object {
      // Allows isolated tests without overriding SharedPreferences.
    }

    try {
      initialIsLocal = ref.read(hostsProvider).activeHost.isLocal;
      ref.listen<bool>(
        hostsProvider.select((h) => h.activeHost.isLocal),
        (_, next) => _scheduler.onActiveHostChanged(next),
      );
    } on Object {
      // Allows isolated tests without overriding SharedPreferences.
    }

    _scheduler = EngineHibernateScheduler(
      stopEngine: () => ref.read(runtimeStatusProvider.notifier).stop(),
      startEngine: () => ref.read(runtimeStatusProvider.notifier).start(),
      isEngineRunning: () => ref.mounted && ref.read(runtimeStatusProvider).isRunning,
      backgroundTimeout: backgroundTimeout,
      remoteTimeout: remoteTimeout,
      enabled: initialEnabled,
      onHibernatedChanged: (hibernated) {
        if (ref.mounted && state != hibernated) {
          state = hibernated;
        }
      },
    );

    if (!initialIsLocal) {
      _scheduler.onActiveHostChanged(false);
    }

    ref.listen<bool>(
      runtimeStatusProvider.select((status) => status.isRunning),
      (_, isRunning) => _scheduler.onEngineRunningChanged(isRunning),
    );

    ref.onDispose(_scheduler.dispose);
    return false;
  }

  void onAppLifecycleChanged(AppLifecycleState state) => _scheduler.onAppLifecycleChanged(state);

  void onActiveHostChanged(bool isLocal) => _scheduler.onActiveHostChanged(isLocal);

  void onTurnActivityChanged(bool active) => _scheduler.onTurnActivityChanged(active);

  Future<void> wakeIfHibernated() => _scheduler.wakeIfHibernated();

  void setEnabled(bool enabled) => _scheduler.setEnabled(enabled);
}

final engineHibernatedProvider = NotifierProvider<EngineHibernateController, bool>(
  EngineHibernateController.new,
);
