import 'package:dsh_feather/runtime/engine_hibernate.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _HibernateHarness {
  _HibernateHarness({
    bool initiallyRunning = true,
    bool enabled = true,
    Duration backgroundTimeout = EngineHibernatePolicy.backgroundIdleTimeout,
    Duration remoteTimeout = EngineHibernatePolicy.remoteSwitchTimeout,
  }) : running = initiallyRunning {
    scheduler = EngineHibernateScheduler(
      stopEngine: () async {
        stopCalls++;
        running = false;
      },
      startEngine: () async {
        startCalls++;
        running = true;
      },
      isEngineRunning: () => running,
      backgroundTimeout: backgroundTimeout,
      remoteTimeout: remoteTimeout,
      enabled: enabled,
      onHibernatedChanged: hibernatedEvents.add,
    );
  }

  late final EngineHibernateScheduler scheduler;
  bool running;
  int stopCalls = 0;
  int startCalls = 0;
  final List<bool> hibernatedEvents = <bool>[];

  void dispose() => scheduler.dispose();
}

void main() {
  group('EngineHibernateScheduler', () {
    testWidgets('stops running local engine after 3m background timeout when idle', (tester) async {
      final harness = _HibernateHarness();
      try {
        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
        expect(harness.scheduler.hasPendingTimer, isTrue);
        expect(harness.scheduler.pendingTimeout, const Duration(minutes: 3));

        await tester.pump(const Duration(minutes: 2, seconds: 59));
        expect(harness.stopCalls, 0);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);

        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(harness.stopCalls, 1);
        expect(harness.running, isFalse);
        expect(harness.scheduler.isHibernated, isTrue);
        expect(harness.scheduler.hasPendingTimer, isFalse);
        expect(harness.hibernatedEvents, [true]);
      } finally {
        harness.dispose();
      }
    });

    testWidgets('never stops while a turn is running and schedules stop once turn completes', (tester) async {
      final harness = _HibernateHarness();
      try {
        // Turn already running before going to background.
        harness.scheduler.onTurnActivityChanged(true);
        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
        expect(harness.scheduler.hasPendingTimer, isFalse);

        await tester.pump(const Duration(minutes: 10));
        expect(harness.stopCalls, 0);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);

        // Turn completes while still backgrounded -> arms full 3m idle timer.
        harness.scheduler.onTurnActivityChanged(false);
        expect(harness.scheduler.hasPendingTimer, isTrue);
        expect(harness.scheduler.pendingTimeout, const Duration(minutes: 3));

        // Starting another turn before timeout cancels the armed timer.
        await tester.pump(const Duration(minutes: 2));
        harness.scheduler.onTurnActivityChanged(true);
        expect(harness.scheduler.hasPendingTimer, isFalse);

        await tester.pump(const Duration(minutes: 10));
        expect(harness.stopCalls, 0);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);

        // Turn finishes again -> stops after 3m.
        harness.scheduler.onTurnActivityChanged(false);
        expect(harness.scheduler.hasPendingTimer, isTrue);

        await tester.pump(const Duration(minutes: 2, seconds: 59));
        expect(harness.stopCalls, 0);

        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(harness.stopCalls, 1);
        expect(harness.running, isFalse);
        expect(harness.scheduler.isHibernated, isTrue);
      } finally {
        harness.dispose();
      }
    });

    testWidgets('cancels pending timer if app returns to foreground', (tester) async {
      final harness = _HibernateHarness();
      try {
        // Transient inactive state should not arm a timer.
        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.inactive);
        expect(harness.scheduler.hasPendingTimer, isFalse);

        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
        expect(harness.scheduler.hasPendingTimer, isTrue);

        await tester.pump(const Duration(minutes: 2));
        expect(harness.stopCalls, 0);

        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(harness.scheduler.hasPendingTimer, isFalse);
        expect(harness.scheduler.pendingTimeout, isNull);

        await tester.pump(const Duration(minutes: 5));
        expect(harness.stopCalls, 0);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);
      } finally {
        harness.dispose();
      }
    });

    testWidgets('stops running local engine after 15s remote switch timeout', (tester) async {
      final harness = _HibernateHarness();
      try {
        harness.scheduler.onActiveHostChanged(false);
        expect(harness.scheduler.hasPendingTimer, isTrue);
        expect(harness.scheduler.pendingTimeout, const Duration(seconds: 15));

        await tester.pump(const Duration(seconds: 14));
        expect(harness.stopCalls, 0);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);

        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(harness.stopCalls, 1);
        expect(harness.running, isFalse);
        expect(harness.scheduler.isHibernated, isTrue);
        expect(harness.hibernatedEvents, [true]);
      } finally {
        harness.dispose();
      }
    });

    testWidgets('wakes hibernated engine on returning to foreground when local host is active', (tester) async {
      final harness = _HibernateHarness();
      try {
        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(minutes: 3));
        await tester.pump();
        expect(harness.stopCalls, 1);
        expect(harness.running, isFalse);
        expect(harness.scheduler.isHibernated, isTrue);

        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(harness.startCalls, 1);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);
        expect(harness.hibernatedEvents, [true, false]);

        // Hibernated on a remote host stays hibernated when foregrounded until local host is selected.
        harness.scheduler.onActiveHostChanged(false);
        await tester.pump(const Duration(seconds: 15));
        await tester.pump();
        expect(harness.stopCalls, 2);
        expect(harness.scheduler.isHibernated, isTrue);

        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(harness.startCalls, 1);
        expect(harness.scheduler.isHibernated, isTrue);

        harness.scheduler.onActiveHostChanged(true);
        await tester.pump();
        expect(harness.startCalls, 2);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);
      } finally {
        harness.dispose();
      }
    });

    testWidgets('does nothing when disabled via setEnabled(false)', (tester) async {
      final harness = _HibernateHarness();
      try {
        harness.scheduler.setEnabled(false);
        expect(harness.scheduler.enabled, isFalse);

        harness.scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
        expect(harness.scheduler.hasPendingTimer, isFalse);
        await tester.pump(const Duration(minutes: 10));
        expect(harness.stopCalls, 0);
        expect(harness.scheduler.isHibernated, isFalse);

        harness.scheduler.onActiveHostChanged(false);
        expect(harness.scheduler.hasPendingTimer, isFalse);
        await tester.pump(const Duration(minutes: 1));
        expect(harness.stopCalls, 0);
        expect(harness.scheduler.isHibernated, isFalse);

        // Re-enabling arms the timer, and disabling cancels the pending timer immediately.
        harness.scheduler.setEnabled(true);
        expect(harness.scheduler.hasPendingTimer, isTrue);
        expect(harness.scheduler.pendingTimeout, const Duration(seconds: 15));

        harness.scheduler.setEnabled(false);
        expect(harness.scheduler.hasPendingTimer, isFalse);

        await tester.pump(const Duration(minutes: 1));
        expect(harness.stopCalls, 0);
        expect(harness.running, isTrue);
        expect(harness.scheduler.isHibernated, isFalse);
      } finally {
        harness.dispose();
      }
    });
  });
}
