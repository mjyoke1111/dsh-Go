import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/feather_platform.dart';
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
  }) : _doStop = stopEngine,
       _doStart = startEngine,
       _checkRunning = isEngineRunning,
       _isEnabled = enabled,
       _hibernatedCallback = onHibernatedChanged;

  final Future<void> Function() _doStop;
  final Future<void> Function() _doStart;
  final bool Function() _checkRunning;
  final Duration backgroundTimeout;
  final Duration remoteTimeout;
  final void Function(bool hibernated)? _hibernatedCallback;

  bool _isEnabled;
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
  bool get enabled => _isEnabled;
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
        // Returning from background passes through `inactive` ~100-200ms before
        // `resumed`: pre-warm a hibernated local engine immediately so wake feels instant.
        if (!_isForeground && _hibernated && _isLocalHost) {
          _triggerWake();
        }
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
    if (running && _hibernated && !_stopping) {
      _setHibernated(false);
    }
    _evaluate();
  }

  void setEnabled(bool enabled) {
    if (_disposed || _isEnabled == enabled) return;
    _isEnabled = enabled;
    _evaluate();
  }

  Future<void> wakeIfHibernated() async {
    if (_disposed || !_hibernated || _waking) return;
    _cancelTimer();
    _waking = true;
    try {
      await _doStart();
      if (!_disposed) {
        _setHibernated(false);
      }
    } on Object {
      // If the engine actually started (e.g. statusStream emitted running while
      // _doStart() was in flight or raced), clear _hibernated so state never
      // gets stuck hibernated while running.
      if (!_disposed && _checkRunning()) {
        _setHibernated(false);
      }
    } finally {
      _waking = false;
      if (!_disposed) {
        if (_hibernated && _checkRunning() && !_stopping) {
          _setHibernated(false);
        }
        if (!_hibernated) {
          _evaluate();
        }
      }
    }
  }

  void dispose() {
    _disposed = true;
    _cancelTimer();
  }

  void _triggerWake() {
    unawaited(wakeIfHibernated().catchError((Object _) {}));
  }

  void _evaluate() {
    if (_disposed) return;

    // Returning to the local host in the foreground wakes a hibernated engine.
    if (_isForeground && _isLocalHost) {
      _cancelTimer();
      if (_hibernated) {
        _triggerWake();
      }
      return;
    }

    if (!_isEnabled || _turnActive || !_checkRunning()) {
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
    if (_disposed || _stopping || !_isEnabled || _turnActive || !_checkRunning()) {
      return;
    }
    if (_isForeground && _isLocalHost) return;

    _stopping = true;
    var stopFailed = false;
    try {
      await _doStop();
      if (_disposed) return;
      _setHibernated(true);
    } on Object {
      stopFailed = true;
    } finally {
      _stopping = false;
    }

    if (_disposed) return;
    if (stopFailed) {
      // Re-arm the idle timer if stopping the engine failed transiently.
      _evaluate();
      return;
    }

    if (_hibernated && _isForeground && _isLocalHost) {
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
    _hibernatedCallback?.call(value);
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
    final platform = ref.watch(featherPlatformProvider);
    final supportsAutoHibernate = platform.supportsAndroidLocalRuntime;
    var initialEnabled = supportsAutoHibernate;
    var initialIsLocal = true;

    if (supportsAutoHibernate) {
      try {
        initialEnabled = ref.read(autoHibernatePreferenceProvider);
        ref.listen<bool>(
          autoHibernatePreferenceProvider,
          (_, next) => _scheduler.setEnabled(next),
        );
      } on Object {
        // Allows isolated tests without overriding SharedPreferences.
      }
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
      stopEngine: () async {
        final ok = await ref.read(runtimeStatusProvider.notifier).stop();
        if (!ok) {
          throw StateError('Failed to stop local engine for hibernation.');
        }
      },
      startEngine: () async {
        final ok = await ref.read(runtimeStatusProvider.notifier).start();
        if (!ok) {
          throw StateError('Failed to wake hibernated local engine.');
        }
      },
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

  void setEnabled(bool enabled) {
    if (!ref.read(featherPlatformProvider).supportsAndroidLocalRuntime) return;
    _scheduler.setEnabled(enabled);
  }
}

final engineHibernatedProvider = NotifierProvider<EngineHibernateController, bool>(
  EngineHibernateController.new,
);
