import 'dart:async';

import 'package:dsh_app/runtime/engine_hibernate.dart';
import 'package:dsh_app/runtime/runtime_bridge.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/notify_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this._fireAt, this._callback);

  final Duration _fireAt;
  final void Function() _callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => _active ? 0 : 1;

  @override
  void cancel() {
    _active = false;
  }

  void _fire() {
    if (!_active) return;
    _active = false;
    _callback();
  }
}

/// Deterministic virtual clock for [HibernateTimerFactory] tests.
class _FakeScheduler {
  Duration _now = Duration.zero;
  final List<_FakeTimer> _timers = [];

  int get activeCount => _timers.where((t) => t.isActive).length;

  Timer createTimer(Duration delay, void Function() callback) {
    final timer = _FakeTimer(_now + delay, callback);
    _timers.add(timer);
    return timer;
  }

  void advance(Duration delta) {
    final target = _now + delta;
    while (true) {
      _FakeTimer? next;
      for (final timer in _timers) {
        if (!timer.isActive || timer._fireAt > target) continue;
        if (next == null || timer._fireAt < next._fireAt) {
          next = timer;
        }
      }
      if (next == null) break;
      _now = next._fireAt;
      next._fire();
    }
    _now = target;
    _timers.removeWhere((t) => !t.isActive);
  }
}

class _TestBridge extends RuntimeBridge {
  final stream = StreamController<RuntimeEvent>.broadcast(sync: true);
  RuntimeStatus currentStatus = const RuntimeStatus(phase: RuntimePhase.running);
  int stopCalls = 0;
  int startCalls = 0;

  @override
  Stream<RuntimeEvent> get events => stream.stream;

  @override
  Future<RuntimeStatus> status() async => currentStatus;

  @override
  Future<RuntimeLogSnapshot> logSnapshot({int lines = 300}) async => const RuntimeLogSnapshot([], 0);

  @override
  Future<void> stop() async {
    stopCalls++;
    emitPhase(RuntimePhase.stopping);
    emitPhase(RuntimePhase.installed);
  }

  @override
  Future<void> start({
    Map<String, String> env = const {},
    bool phoneStorage = false,
    EngineMode? mode,
    bool visualReplies = true,
  }) async {
    startCalls++;
    emitPhase(RuntimePhase.starting);
    emitPhase(RuntimePhase.running);
  }

  void emitPhase(RuntimePhase phase) {
    currentStatus = RuntimeStatus(phase: phase);
    stream.add(RuntimeStatusEvent(currentStatus));
  }
}

class _TestActiveHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;

  @override
  void select(HostRef host) => state = host;
}

class _ActiveWorkFlag extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

final _testActiveWorkProvider = NotifierProvider<_ActiveWorkFlag, bool>(_ActiveWorkFlag.new);

Future<void> _flush(ProviderContainer container) async {
  await container.pump();
  await Future<void>.delayed(Duration.zero);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('evaluateHibernate truth table', () {
    test('disabled always cancels regardless of host, foreground, or engine state', () {
      for (final engineRunning in [false, true]) {
        for (final hostIsLocal in [false, true]) {
          for (final appForeground in [false, true]) {
            for (final hasActiveWork in [false, true]) {
              expect(
                evaluateHibernate(
                  enabled: false,
                  engineRunning: engineRunning,
                  hostIsLocal: hostIsLocal,
                  appForeground: appForeground,
                  hasActiveWork: hasActiveWork,
                ),
                HibernateDecision.cancel,
              );
            }
          }
        }
      }
    });

    test('stopped engine always cancels', () {
      for (final hostIsLocal in [false, true]) {
        for (final appForeground in [false, true]) {
          for (final hasActiveWork in [false, true]) {
            expect(
              evaluateHibernate(
                enabled: true,
                engineRunning: false,
                hostIsLocal: hostIsLocal,
                appForeground: appForeground,
                hasActiveWork: hasActiveWork,
              ),
              HibernateDecision.cancel,
            );
          }
        }
      }
    });

    test('active work blocks both idle background and remote switch', () {
      expect(
        evaluateHibernate(
          enabled: true,
          engineRunning: true,
          hostIsLocal: true,
          appForeground: false,
          hasActiveWork: true,
        ),
        HibernateDecision.cancel,
      );
      expect(
        evaluateHibernate(
          enabled: true,
          engineRunning: true,
          hostIsLocal: false,
          appForeground: true,
          hasActiveWork: true,
        ),
        HibernateDecision.cancel,
      );
      expect(
        evaluateHibernate(
          enabled: true,
          engineRunning: true,
          hostIsLocal: false,
          appForeground: false,
          hasActiveWork: true,
        ),
        HibernateDecision.cancel,
      );
    });

    test('remote host schedules remote switch regardless of foreground when idle', () {
      expect(
        evaluateHibernate(
          enabled: true,
          engineRunning: true,
          hostIsLocal: false,
          appForeground: true,
          hasActiveWork: false,
        ),
        HibernateDecision.scheduleRemoteSwitch,
      );
      expect(
        evaluateHibernate(
          enabled: true,
          engineRunning: true,
          hostIsLocal: false,
          appForeground: false,
          hasActiveWork: false,
        ),
        HibernateDecision.scheduleRemoteSwitch,
      );
    });

    test('local host in background when idle schedules idle background', () {
      expect(
        evaluateHibernate(
          enabled: true,
          engineRunning: true,
          hostIsLocal: true,
          appForeground: false,
          hasActiveWork: false,
        ),
        HibernateDecision.scheduleIdleBackground,
      );
    });

    test('local host in foreground cancels', () {
      expect(
        evaluateHibernate(
          enabled: true,
          engineRunning: true,
          hostIsLocal: true,
          appForeground: true,
          hasActiveWork: false,
        ),
        HibernateDecision.cancel,
      );
    });
  });

  group('EngineHibernateController lifecycle', () {
    late _FakeScheduler scheduler;
    late int stopCalls;
    late int startCalls;

    setUp(() {
      scheduler = _FakeScheduler();
      stopCalls = 0;
      startCalls = 0;
    });

    test('background idle stops engine after idleBackgroundDelay and marks hibernated', () {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      final decision = controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      expect(decision, HibernateDecision.scheduleIdleBackground);
      expect(controller.hasPendingTimer, isTrue);
      expect(controller.pendingReason, HibernateReason.idleBackground);

      scheduler.advance(const Duration(minutes: 2, seconds: 59));
      expect(stopCalls, 0);
      expect(controller.hibernated, isFalse);

      scheduler.advance(const Duration(seconds: 1));
      expect(stopCalls, 1);
      expect(controller.hibernated, isTrue);
      expect(controller.lastHibernateReason, HibernateReason.idleBackground);
      expect(controller.hasPendingTimer, isFalse);
      expect(scheduler.activeCount, 0);
    });

    test('returning to foreground before timeout cancels timer without stopping engine', () {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 2));
      expect(stopCalls, 0);

      final decision = controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: true,
        hasActiveWork: false,
      );
      expect(decision, HibernateDecision.cancel);
      expect(controller.hasPendingTimer, isFalse);
      expect(scheduler.activeCount, 0);

      scheduler.advance(const Duration(minutes: 5));
      expect(stopCalls, 0);
      expect(controller.hibernated, isFalse);
    });

    test('switching to remote host stops local engine after remoteSwitchDelay', () {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      final decision = controller.update(
        engineRunning: true,
        hostIsLocal: false,
        appForeground: true,
        hasActiveWork: false,
      );
      expect(decision, HibernateDecision.scheduleRemoteSwitch);
      expect(controller.pendingReason, HibernateReason.switchedToRemote);

      scheduler.advance(const Duration(seconds: 14));
      expect(stopCalls, 0);
      expect(controller.hibernated, isFalse);

      scheduler.advance(const Duration(seconds: 1));
      expect(stopCalls, 1);
      expect(controller.hibernated, isTrue);
      expect(controller.lastHibernateReason, HibernateReason.switchedToRemote);
    });

    test('active work appearing before timeout cancels hibernate', () {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 2));

      final decision = controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: true,
      );
      expect(decision, HibernateDecision.cancel);
      expect(controller.hasPendingTimer, isFalse);

      scheduler.advance(const Duration(minutes: 5));
      expect(stopCalls, 0);
      expect(controller.hibernated, isFalse);
    });

    test('timer fire re-checks live hasActiveWork and engineRunning before stopping', () {
      var liveWork = false;
      var liveRunning = true;
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
        hasActiveWork: () => liveWork,
        isEngineRunning: () => liveRunning,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: false,
        appForeground: true,
        hasActiveWork: false,
      );
      // Active work starts right before the timer fires without a prior update().
      liveWork = true;
      scheduler.advance(const Duration(seconds: 15));
      expect(stopCalls, 0);
      expect(controller.hibernated, isFalse);

      // Re-arm and flip engineRunning to false right before fire.
      liveWork = false;
      controller.update(
        engineRunning: true,
        hostIsLocal: false,
        appForeground: true,
        hasActiveWork: false,
      );
      liveRunning = false;
      scheduler.advance(const Duration(seconds: 15));
      expect(stopCalls, 0);
      expect(controller.hibernated, isFalse);
    });

    test('repeated identical idle updates do not reset countdown timer', () {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 2));
      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 1));
      expect(stopCalls, 1);
      expect(controller.hibernated, isTrue);
    });

    test('returning to foreground + local host after hibernation auto-starts engine and clears hibernated', () async {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 3));
      expect(stopCalls, 1);
      expect(controller.hibernated, isTrue);

      // Engine finishes stopping while app is still backgrounded: no start yet.
      controller.update(
        engineRunning: false,
        engineStopped: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      expect(startCalls, 0);
      expect(controller.hibernated, isTrue);

      // Returning to foreground + local host transparently wakes engine.
      controller.update(
        engineRunning: false,
        engineStopped: true,
        hostIsLocal: true,
        appForeground: true,
        hasActiveWork: false,
      );
      await Future<void>.delayed(Duration.zero);
      expect(startCalls, 1);
      expect(controller.hibernated, isFalse);
      expect(controller.lastHibernateReason, isNull);
    });

    test('onReturnToLocalForeground wakes only when hibernated and engineStopped', () async {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      // Not hibernated (e.g. user explicitly stopped engine): no auto-start.
      controller.update(
        engineRunning: false,
        engineStopped: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      expect(await controller.onReturnToLocalForeground(), isFalse);
      expect(startCalls, 0);

      // Hibernate, then check transitional stopping phase does not start prematurely.
      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 3));
      expect(controller.hibernated, isTrue);

      controller.update(
        engineRunning: false,
        engineStopped: false,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      expect(await controller.onReturnToLocalForeground(), isFalse);
      expect(startCalls, 0);
      expect(controller.hibernated, isTrue);

      // Once cleanly stopped, explicit onReturnToLocalForeground restarts and clears hibernated.
      controller.update(
        engineRunning: false,
        engineStopped: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      expect(await controller.onReturnToLocalForeground(), isTrue);
      expect(startCalls, 1);
      expect(controller.hibernated, isFalse);
    });

    test('clearHibernated prevents automatic wake after explicit user stop/reset', () async {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 3));
      expect(controller.hibernated, isTrue);

      controller.clearHibernated();
      expect(controller.hibernated, isFalse);

      controller.update(
        engineRunning: false,
        engineStopped: true,
        hostIsLocal: true,
        appForeground: true,
        hasActiveWork: false,
      );
      await Future<void>.delayed(Duration.zero);
      expect(startCalls, 0);
    });

    test('stopEngine failure rolls back hibernated state cleanly', () async {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async {
          stopCalls++;
          throw StateError('stop failed');
        },
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 3));
      await Future<void>.delayed(Duration.zero);
      expect(stopCalls, 1);
      expect(controller.hibernated, isFalse);
      expect(controller.lastHibernateReason, isNull);
    });

    test('dispose cancels pending timer cleanly', () {
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      expect(controller.hasPendingTimer, isTrue);
      expect(scheduler.activeCount, 1);

      controller.dispose();
      expect(controller.hasPendingTimer, isFalse);
      expect(scheduler.activeCount, 0);

      scheduler.advance(const Duration(minutes: 10));
      expect(stopCalls, 0);
      expect(controller.hibernated, isFalse);
    });

    test('onHibernatedChanged reports hibernate, rollback, wake, external restart, and clear', () async {
      final changes = <bool>[];
      var shouldFailStop = false;
      final controller = EngineHibernateController(
        createTimer: scheduler.createTimer,
        stopEngine: () async {
          stopCalls++;
          if (shouldFailStop) throw StateError('stop failed');
        },
        startEngine: () async => startCalls++,
        onHibernatedChanged: changes.add,
      );
      addTearDown(controller.dispose);

      // Hibernate -> true, wake -> false.
      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(minutes: 3));
      await Future<void>.delayed(Duration.zero);
      expect(changes, [true]);

      controller.update(
        engineRunning: false,
        engineStopped: true,
        hostIsLocal: true,
        appForeground: true,
        hasActiveWork: false,
      );
      await Future<void>.delayed(Duration.zero);
      expect(changes, [true, false]);

      // Stop failure rolls back: true -> false.
      shouldFailStop = true;
      controller.update(
        engineRunning: true,
        hostIsLocal: false,
        appForeground: true,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(seconds: 15));
      await Future<void>.delayed(Duration.zero);
      expect(changes, [true, false, true, false]);

      // External restart clears hibernated -> false.
      shouldFailStop = false;
      controller.update(
        engineRunning: true,
        hostIsLocal: false,
        appForeground: true,
        hasActiveWork: false,
      );
      scheduler.advance(const Duration(seconds: 15));
      await Future<void>.delayed(Duration.zero);
      controller.update(
        engineRunning: false,
        engineStopped: true,
        hostIsLocal: false,
        appForeground: true,
        hasActiveWork: false,
      );
      controller.update(
        engineRunning: true,
        hostIsLocal: false,
        appForeground: true,
        hasActiveWork: false,
      );
      expect(changes, [true, false, true, false, true, false]);

      // clearHibernated() clears hibernated -> false (and is idempotent).
      scheduler.advance(const Duration(seconds: 15));
      await Future<void>.delayed(Duration.zero);
      controller.clearHibernated();
      controller.clearHibernated();
      expect(changes, [true, false, true, false, true, false, true, false]);
    });

    testWidgets('default Timer integrates cleanly with FakeAsync widget clock', (tester) async {
      final controller = EngineHibernateController(
        stopEngine: () async => stopCalls++,
        startEngine: () async => startCalls++,
      );
      addTearDown(controller.dispose);

      controller.update(
        engineRunning: true,
        hostIsLocal: true,
        appForeground: false,
        hasActiveWork: false,
      );
      await tester.pump(const Duration(minutes: 2, seconds: 59));
      expect(stopCalls, 0);

      await tester.pump(const Duration(seconds: 1));
      expect(stopCalls, 1);
      expect(controller.hibernated, isTrue);
    });
  });

  group('engineHibernateProvider Riverpod integration', () {
    late _FakeScheduler scheduler;
    late _TestBridge bridge;
    late ProviderContainer container;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      scheduler = _FakeScheduler();
      bridge = _TestBridge();
      container = ProviderContainer(
        overrides: [
          operatingSystemProvider.overrideWithValue('android'),
          runtimeBridgeProvider.overrideWithValue(bridge),
          activeHostProvider.overrideWith(_TestActiveHost.new),
          engineHibernateTimerFactoryProvider.overrideWithValue(scheduler.createTimer),
          localEngineHasActiveWorkProvider.overrideWith((ref) => ref.watch(_testActiveWorkProvider)),
        ],
      );
    });

    tearDown(() async {
      container.dispose();
      await bridge.stream.close();
    });

    test('background idle stops local runtime and returning to foreground wakes it', () async {
      container.listen(engineHibernateProvider, (_, _) {});
      await _flush(container);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.running);

      container.read(appForegroundProvider.notifier).set(false);
      await _flush(container);
      expect(scheduler.activeCount, 1);

      scheduler.advance(const Duration(minutes: 3));
      await _flush(container);
      expect(bridge.stopCalls, 1);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.installed);

      container.read(appForegroundProvider.notifier).set(true);
      await _flush(container);
      expect(bridge.startCalls, 1);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.running);
    });

    test('switching to remote host hibernates after 15s and returning to local wakes engine', () async {
      container.listen(engineHibernateProvider, (_, _) {});
      await _flush(container);

      container.read(activeHostProvider.notifier).select(const HostRef.ssh('mac-studio'));
      await _flush(container);

      scheduler.advance(const Duration(seconds: 14));
      await _flush(container);
      expect(bridge.stopCalls, 0);

      scheduler.advance(const Duration(seconds: 1));
      await _flush(container);
      expect(bridge.stopCalls, 1);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.installed);

      container.read(activeHostProvider.notifier).select(HostRef.local);
      await _flush(container);
      expect(bridge.startCalls, 1);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.running);
    });

    test('active local work blocks hibernation even when switched to remote host', () async {
      container.listen(engineHibernateProvider, (_, _) {});
      await _flush(container);

      container.read(_testActiveWorkProvider.notifier).set(true);
      container.read(activeHostProvider.notifier).select(const HostRef.ssh('mac-studio'));
      await _flush(container);

      scheduler.advance(const Duration(minutes: 5));
      await _flush(container);
      expect(bridge.stopCalls, 0);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.running);
    });

    test('localEngineHibernatedProvider tracks false -> true -> false across hibernate and wake', () async {
      container.listen(engineHibernateProvider, (_, _) {});
      await _flush(container);
      expect(container.read(localEngineHibernatedProvider), isFalse);

      // Background idle hibernate -> true.
      container.read(appForegroundProvider.notifier).set(false);
      await _flush(container);
      scheduler.advance(const Duration(minutes: 3));
      await _flush(container);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.installed);
      expect(container.read(localEngineHibernatedProvider), isTrue);

      // Foreground return wakes engine -> false.
      container.read(appForegroundProvider.notifier).set(true);
      await _flush(container);
      expect(container.read(localRuntimeProvider).status.phase, RuntimePhase.running);
      expect(container.read(localEngineHibernatedProvider), isFalse);

      // Remote host switch hibernate -> true, then error/uninstall clears -> false.
      container.read(activeHostProvider.notifier).select(const HostRef.ssh('mac-studio'));
      await _flush(container);
      scheduler.advance(const Duration(seconds: 15));
      await _flush(container);
      expect(container.read(localEngineHibernatedProvider), isTrue);

      bridge.emitPhase(RuntimePhase.error);
      await _flush(container);
      expect(container.read(localEngineHibernatedProvider), isFalse);
    });

    test('HarmonyOS skips auto-hibernation so the in-process engine does not trigger app reopen', () async {
      final ohosBridge = _TestBridge();
      final ohosContainer = ProviderContainer(
        overrides: [
          operatingSystemProvider.overrideWithValue('ohos'),
          runtimeBridgeProvider.overrideWithValue(ohosBridge),
          activeHostProvider.overrideWith(_TestActiveHost.new),
          engineHibernateTimerFactoryProvider.overrideWithValue(scheduler.createTimer),
          localEngineHasActiveWorkProvider.overrideWith((ref) => ref.watch(_testActiveWorkProvider)),
        ],
      );
      addTearDown(() async {
        ohosContainer.dispose();
        await ohosBridge.stream.close();
      });

      ohosContainer.listen(engineHibernateProvider, (_, _) {});
      await _flush(ohosContainer);

      ohosContainer.read(appForegroundProvider.notifier).set(false);
      await _flush(ohosContainer);
      scheduler.advance(const Duration(minutes: 10));
      await _flush(ohosContainer);
      expect(ohosBridge.stopCalls, 0);
    });
  });
}
