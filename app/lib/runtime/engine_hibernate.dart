// Auto-hibernation for the on-device local DSH engine.
//
// Stops an idle local Node/DSH process after the app is backgrounded or after
// the user switches to a remote host, freeing device RAM while never
// interrupting an active turn, subagent, or background task. Returning to the
// local host in the foreground transparently wakes the hibernated engine.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/android_features.dart' show operatingSystemProvider;
import '../state/connection_state.dart' show localConnectionProvider;
import '../state/hosts_state.dart' show activeHostProvider;
import '../state/notify_state.dart' show appForegroundProvider;
import 'continued_run.dart' show localTurnRunningProvider;
import 'runtime_bridge.dart' show RuntimePhase;
import 'runtime_state.dart' show localRuntimeProvider;

/// Timing and enablement configuration for local engine auto-hibernation.
class EngineHibernateConfig {
  const EngineHibernateConfig({
    this.enabled = true,
    this.idleBackgroundDelay = const Duration(minutes: 3),
    this.remoteSwitchDelay = const Duration(seconds: 15),
  });

  /// Master switch. When false, any pending timer is cancelled and the local
  /// engine is never stopped automatically.
  final bool enabled;

  /// Delay before stopping an idle local engine while the app is backgrounded.
  final Duration idleBackgroundDelay;

  /// Delay before stopping an idle local engine after switching to a remote host.
  final Duration remoteSwitchDelay;

  EngineHibernateConfig copyWith({
    bool? enabled,
    Duration? idleBackgroundDelay,
    Duration? remoteSwitchDelay,
  }) => EngineHibernateConfig(
    enabled: enabled ?? this.enabled,
    idleBackgroundDelay: idleBackgroundDelay ?? this.idleBackgroundDelay,
    remoteSwitchDelay: remoteSwitchDelay ?? this.remoteSwitchDelay,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EngineHibernateConfig &&
          other.enabled == enabled &&
          other.idleBackgroundDelay == idleBackgroundDelay &&
          other.remoteSwitchDelay == remoteSwitchDelay;

  @override
  int get hashCode => Object.hash(enabled, idleBackgroundDelay, remoteSwitchDelay);
}

/// Why the local engine was scheduled for (or stopped by) auto-hibernation.
enum HibernateReason { idleBackground, switchedToRemote }

/// Decision computed by [evaluateHibernate] for the current lifecycle state.
enum HibernateDecision { none, scheduleIdleBackground, scheduleRemoteSwitch, cancel }

/// Pure, deterministic policy deciding whether to schedule or cancel local
/// engine auto-hibernation.
///
/// Active local work (`hasActiveWork`) always cancels hibernation so running
/// turns, subagents, and background tasks are never interrupted.
HibernateDecision evaluateHibernate({
  required bool enabled,
  required bool engineRunning,
  required bool hostIsLocal,
  required bool appForeground,
  required bool hasActiveWork,
}) {
  if (!enabled || !engineRunning) return HibernateDecision.cancel;
  if (hasActiveWork) return HibernateDecision.cancel;
  if (!hostIsLocal) return HibernateDecision.scheduleRemoteSwitch;
  if (!appForeground) return HibernateDecision.scheduleIdleBackground;
  return HibernateDecision.cancel;
}

/// Factory signature for scheduling one-shot hibernation timers.
typedef HibernateTimerFactory = Timer Function(Duration duration, void Function() callback);

Timer _defaultTimerFactory(Duration duration, void Function() callback) => Timer(duration, callback);

/// Coordinates the single hibernation countdown timer, tracks whether the local
/// engine was stopped by auto-hibernation, and transparently wakes it when
/// returning to the local host in the foreground.
class EngineHibernateController {
  EngineHibernateController({
    required Future<void> Function() stopEngine,
    required Future<void> Function() startEngine,
    this.config = const EngineHibernateConfig(),
    HibernateTimerFactory createTimer = _defaultTimerFactory,
    bool Function()? isEngineRunning,
    bool Function()? isEngineStopped,
    bool Function()? isHostLocal,
    bool Function()? isAppForeground,
    bool Function()? hasActiveWork,
    void Function(bool hibernated)? onHibernatedChanged,
  }) : _stop = stopEngine,
       _start = startEngine,
       _timerFactory = createTimer,
       _readEngineRunning = isEngineRunning,
       _readEngineStopped = isEngineStopped,
       _readHostIsLocal = isHostLocal,
       _readAppForeground = isAppForeground,
       _readHasActiveWork = hasActiveWork,
       _notifyHibernated = onHibernatedChanged;

  final EngineHibernateConfig config;
  final Future<void> Function() _stop;
  final Future<void> Function() _start;
  final HibernateTimerFactory _timerFactory;
  final bool Function()? _readEngineRunning;
  final bool Function()? _readEngineStopped;
  final bool Function()? _readHostIsLocal;
  final bool Function()? _readAppForeground;
  final bool Function()? _readHasActiveWork;
  final void Function(bool hibernated)? _notifyHibernated;

  bool _hibernated = false;
  bool _sawStopAfterHibernate = false;
  bool _stopping = false;
  bool _starting = false;
  bool _disposed = false;

  bool _engineRunning = false;
  bool _engineStopped = false;
  bool _hostIsLocal = true;
  bool _appForeground = true;
  bool _hasActiveWork = false;

  Timer? _timer;
  HibernateReason? _pendingReason;
  HibernateReason? _lastHibernateReason;

  /// True when auto-hibernation stopped the local engine and it has not yet
  /// been restarted or cleared by an explicit stop/reset.
  bool get hibernated => _hibernated;

  /// Reason for the active countdown timer, or null if no timer is armed.
  HibernateReason? get pendingReason => _pendingReason;

  /// Reason for the current hibernation, or null when [hibernated] is false.
  HibernateReason? get lastHibernateReason => _lastHibernateReason;

  /// Whether a hibernation countdown timer is currently active.
  bool get hasPendingTimer => _timer?.isActive ?? false;

  bool _currentEngineRunning() {
    final read = _readEngineRunning;
    return read != null ? read() : _engineRunning;
  }

  bool _currentEngineStopped() {
    final readStopped = _readEngineStopped;
    if (readStopped != null) return readStopped();
    final readRunning = _readEngineRunning;
    if (readRunning != null) return !readRunning();
    return _engineStopped;
  }

  /// Applies the latest lifecycle snapshot, arming or cancelling the single
  /// countdown timer and transparently waking the engine on return to the
  /// local host in the foreground.
  ///
  /// Pass [engineStopped] explicitly to distinguish a cleanly stopped,
  /// restartable engine (`RuntimePhase.installed`) from transitional or
  /// unusable phases (`starting`, `stopping`, `notInstalled`, `error`). When
  /// omitted, defaults to `!engineRunning`.
  HibernateDecision update({
    required bool engineRunning,
    bool? engineStopped,
    required bool hostIsLocal,
    required bool appForeground,
    required bool hasActiveWork,
  }) {
    if (_disposed) return HibernateDecision.none;

    final stopped = engineStopped ?? !engineRunning;
    _engineRunning = engineRunning;
    _engineStopped = stopped;
    _hostIsLocal = hostIsLocal;
    _appForeground = appForeground;
    _hasActiveWork = hasActiveWork;

    if (!engineRunning) {
      _sawStopAfterHibernate = true;
    } else if (_hibernated && !_stopping && (_sawStopAfterHibernate || (hostIsLocal && appForeground))) {
      // Engine started again on its own (or stop did not take effect before return).
      _setHibernated(false);
    }

    final decision = evaluateHibernate(
      enabled: config.enabled,
      engineRunning: engineRunning,
      hostIsLocal: hostIsLocal,
      appForeground: appForeground,
      hasActiveWork: hasActiveWork,
    );

    switch (decision) {
      case HibernateDecision.scheduleIdleBackground:
        _schedule(HibernateReason.idleBackground, config.idleBackgroundDelay);
      case HibernateDecision.scheduleRemoteSwitch:
        _schedule(HibernateReason.switchedToRemote, config.remoteSwitchDelay);
      case HibernateDecision.cancel:
        _cancelTimer();
      case HibernateDecision.none:
        break;
    }

    if (_hibernated && stopped && hostIsLocal && appForeground) {
      unawaited(onReturnToLocalForeground(engineStopped: stopped));
    }

    return decision;
  }

  /// If [hibernated] is true and the local engine is stopped, transparently
  /// restarts it via `startEngine` and clears [hibernated].
  ///
  /// Returns true when `startEngine` was triggered and completed cleanly.
  Future<bool> onReturnToLocalForeground({bool? engineStopped}) async {
    if (_disposed || !_hibernated || _starting) return false;
    final stopped = engineStopped ?? _currentEngineStopped();
    if (!stopped) return false;

    _sawStopAfterHibernate = false;
    _setHibernated(false);
    _starting = true;
    try {
      await _start();
      return true;
    } catch (_) {
      // Native start refused or unavailable; keep hibernated cleared so we do
      // not spin in a restart loop.
      return false;
    } finally {
      _starting = false;
    }
  }

  /// Clears [hibernated] (for example after an explicit user stop or runtime
  /// reset/uninstall) so returning to foreground does not restart the engine.
  void clearHibernated() {
    _sawStopAfterHibernate = false;
    _setHibernated(false);
  }

  void _setHibernated(bool value, {HibernateReason? reason}) {
    final changed = _hibernated != value;
    _hibernated = value;
    _lastHibernateReason = value ? reason : null;
    if (changed) {
      _notifyHibernated?.call(value);
    }
  }

  /// Cancels any pending countdown timer and ignores future updates/callbacks.
  void dispose() {
    _disposed = true;
    _cancelTimer();
  }

  void _schedule(HibernateReason reason, Duration delay) {
    if ((_timer?.isActive ?? false) && _pendingReason == reason) return;
    _cancelTimer();
    _pendingReason = reason;
    _timer = _timerFactory(delay, () => _onTimerFired(reason));
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
    _pendingReason = null;
  }

  void _onTimerFired(HibernateReason reason) {
    _timer = null;
    _pendingReason = null;
    if (_disposed || _stopping) return;

    final engineRunning = _currentEngineRunning();
    final hasActiveWork = _readHasActiveWork?.call() ?? _hasActiveWork;
    final hostIsLocal = _readHostIsLocal?.call() ?? _hostIsLocal;
    final appForeground = _readAppForeground?.call() ?? _appForeground;

    final decision = evaluateHibernate(
      enabled: config.enabled,
      engineRunning: engineRunning,
      hostIsLocal: hostIsLocal,
      appForeground: appForeground,
      hasActiveWork: hasActiveWork,
    );
    if (decision != HibernateDecision.scheduleIdleBackground &&
        decision != HibernateDecision.scheduleRemoteSwitch) {
      return;
    }

    unawaited(_performHibernate(reason));
  }

  Future<void> _performHibernate(HibernateReason reason) async {
    _stopping = true;
    _sawStopAfterHibernate = false;
    _setHibernated(true, reason: reason);
    try {
      await _stop();
      if (!_disposed && !_currentEngineRunning()) {
        _sawStopAfterHibernate = true;
      }
    } catch (_) {
      // Stop failed or native runtime unavailable: roll back hibernated state.
      if (!_disposed) {
        _setHibernated(false);
      }
    } finally {
      _stopping = false;
    }
  }
}

/// Tracks active sessions/subagents on the local DSH mux independently of
/// [activeHostProvider], so switching to a remote host never masks an active
/// local turn.
class _LocalMuxActiveWorkNotifier extends Notifier<bool> {
  @override
  bool build() {
    final client = ref.watch(localConnectionProvider.select((value) => value.value?.client));
    if (client == null) return false;

    final mux = client.mux;
    MuxGeneration? generation;
    final running = <String>{};
    Set<String>? touched;
    var initialized = false;
    var disposed = false;

    void publish() {
      if (disposed || !ref.mounted || !initialized) return;
      final next = running.isNotEmpty;
      if (state != next) state = next;
    }

    Future<void> snapshot(MuxGeneration expected, Set<String> changes) async {
      try {
        final sessions = await client.listSessions();
        if (disposed || !ref.mounted || !identical(mux.generation, expected)) return;
        for (final session in sessions) {
          if (session.running && !changes.contains(session.sessionId)) {
            running.add(session.sessionId);
          }
        }
        publish();
      } on DshException {
        // Keep live event edges if the initial snapshot could not be read.
      } catch (_) {
        // Ignore transient client errors while observing local work.
      } finally {
        if (identical(touched, changes)) touched = null;
      }
    }

    void syncGeneration() {
      final current = mux.generation;
      if (identical(current, generation)) return;
      generation = current;
      running.clear();
      touched = null;
      publish();
      if (current != null) {
        final changes = <String>{};
        touched = changes;
        unawaited(snapshot(current, changes));
      }
    }

    final states = mux.states.listen((_) => syncGeneration());
    final events = mux.hostEventReceipts.listen((receipt) {
      if (!receipt.provenance.current) return;
      syncGeneration();
      final (id, active) = switch (receipt.event) {
        SessionStatusEvent(:final sessionId, running: final isRunning) => (sessionId, isRunning),
        SessionRemovedEvent(:final sessionId) => (sessionId, false),
        _ => (null, false),
      };
      if (id == null) return;
      touched?.add(id);
      if (active) {
        running.add(id);
      } else {
        running.remove(id);
      }
      publish();
    });

    ref.onDispose(() {
      disposed = true;
      unawaited(events.cancel());
      unawaited(states.cancel());
    });

    syncGeneration();
    initialized = true;
    return running.isNotEmpty;
  }
}

final _localMuxActiveWorkProvider = NotifierProvider.autoDispose<_LocalMuxActiveWorkNotifier, bool>(
  _LocalMuxActiveWorkNotifier.new,
);

/// Publishes whether the on-device local engine is currently stopped due to
/// auto-hibernation (as opposed to an explicit user stop or failure).
class LocalEngineHibernatedNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) {
    if (state != value) state = value;
  }
}

/// Whether the on-device local engine is currently hibernated.
final localEngineHibernatedProvider = NotifierProvider<LocalEngineHibernatedNotifier, bool>(
  LocalEngineHibernatedNotifier.new,
);

/// Configuration for local engine auto-hibernation.
final engineHibernateConfigProvider = Provider<EngineHibernateConfig>(
  (ref) => const EngineHibernateConfig(),
);

/// Timer factory used by [engineHibernateProvider]; tests may override it for
/// deterministic clock advancement.
final engineHibernateTimerFactoryProvider = Provider<HibernateTimerFactory>(
  (ref) => _defaultTimerFactory,
);

/// Whether the on-device local engine currently has any active work (running
/// turn, subagent, or active session) that must block auto-hibernation.
///
/// Short-circuits to `false` when the local runtime is not running so watching
/// [engineHibernateProvider] before startup or in headless tests does not
/// initialize connection or session providers unnecessarily.
final localEngineHasActiveWorkProvider = Provider<bool>((ref) {
  final phase = ref.watch(localRuntimeProvider.select((s) => s.status.phase));
  if (phase != RuntimePhase.running) return false;

  if (ref.watch(_localMuxActiveWorkProvider)) return true;

  if (ref.watch(activeHostProvider.select((host) => host.isLocal)) && ref.watch(localTurnRunningProvider)) {
    return true;
  }

  return false;
});

/// Watches local runtime phase, active host selection, app foreground state,
/// and active local work to auto-hibernate an idle local engine and wake it
/// transparently on return to the local host in the foreground.
///
/// Keep this provider watched from `app/lib/app.dart`. It draws nothing and
/// holds no UI state.
final engineHibernateProvider = Provider<void>((ref) {
  // HarmonyOS runs the local engine inside the app's own process and requires
  // relaunching the app to start it a second time, so skip auto-hibernate.
  if (ref.watch(operatingSystemProvider) == 'ohos') return;

  final config = ref.watch(engineHibernateConfigProvider);
  final createTimer = ref.watch(engineHibernateTimerFactoryProvider);

  final controller = EngineHibernateController(
    config: config,
    createTimer: createTimer,
    stopEngine: () async {
      if (!ref.mounted) return;
      await ref.read(localRuntimeProvider.notifier).stop();
    },
    startEngine: () async {
      if (!ref.mounted) return;
      await ref.read(localRuntimeProvider.notifier).start();
    },
    isEngineRunning: () => ref.mounted && ref.read(localRuntimeProvider).status.phase == RuntimePhase.running,
    isEngineStopped: () => ref.mounted && ref.read(localRuntimeProvider).status.phase == RuntimePhase.installed,
    isHostLocal: () => ref.mounted && ref.read(activeHostProvider).isLocal,
    isAppForeground: () => ref.mounted && ref.read(appForegroundProvider),
    hasActiveWork: () => ref.mounted && ref.read(localEngineHasActiveWorkProvider),
    onHibernatedChanged: (hibernated) {
      if (!ref.mounted) return;
      ref.read(localEngineHibernatedProvider.notifier).set(hibernated);
    },
  );

  void sync() {
    if (!ref.mounted) return;
    final phase = ref.read(localRuntimeProvider).status.phase;
    if (phase == RuntimePhase.notInstalled || phase == RuntimePhase.error) {
      controller.clearHibernated();
    }
    controller.update(
      engineRunning: phase == RuntimePhase.running,
      engineStopped: phase == RuntimePhase.installed,
      hostIsLocal: ref.read(activeHostProvider).isLocal,
      appForeground: ref.read(appForegroundProvider),
      hasActiveWork: ref.read(localEngineHasActiveWorkProvider),
    );
  }

  ref.listen<RuntimePhase>(
    localRuntimeProvider.select((s) => s.status.phase),
    (_, _) => sync(),
  );
  ref.listen<bool>(
    activeHostProvider.select((host) => host.isLocal),
    (_, _) => sync(),
  );
  ref.listen<bool>(
    appForegroundProvider,
    (_, _) => sync(),
  );
  ref.listen<bool>(
    localEngineHasActiveWorkProvider,
    (_, _) => sync(),
  );

  ref.onDispose(controller.dispose);
  sync();
});
