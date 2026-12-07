// Uses dart:mirrors for SSHClient transport-state tests, which is VM-only.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:dartssh2/src/ssh_keepalive.dart';
import 'package:test/test.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this._clock, this.dueMicros, this._callback);

  final _VirtualClock _clock;
  final int dueMicros;
  final void Function() _callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() {
    _active = false;
    _clock._timers.remove(this);
  }

  void fire() {
    if (!_active) return;
    _active = false;
    _callback();
  }
}

class _VirtualClock {
  int _nowMicros = 0;
  final List<_FakeTimer> _timers = <_FakeTimer>[];

  Duration get elapsed => Duration(microseconds: _nowMicros);
  int get activeTimerCount => _timers.where((t) => t.isActive).length;

  T run<T>(T Function() body) {
    return runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final clamped = duration.isNegative ? Duration.zero : duration;
          final timer = _FakeTimer(
            this,
            _nowMicros + clamped.inMicroseconds,
            zone.bindCallback(callback),
          );
          _timers.add(timer);
          return timer;
        },
      ),
    );
  }

  Future<void> elapse(Duration duration) async {
    final targetMicros = _nowMicros + duration.inMicroseconds;
    await _drainMicrotasks();
    while (true) {
      _FakeTimer? next;
      for (final timer in _timers) {
        if (!timer.isActive || timer.dueMicros > targetMicros) {
          continue;
        }
        if (next == null || timer.dueMicros < next.dueMicros) {
          next = timer;
        }
      }
      if (next == null) break;
      _timers.remove(next);
      _nowMicros = next.dueMicros;
      next.fire();
      await _drainMicrotasks();
    }
    _nowMicros = targetMicros;
    await _drainMicrotasks();
  }

  Future<void> _drainMicrotasks() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.value();
    }
  }
}

class _FakeSSHSocket implements SSHSocket {
  final _inputController = StreamController<Uint8List>();
  final _doneCompleter = Completer<void>();
  late final _sink = _RecordingSink(_recordWrite);

  var writeCount = 0;
  var destroyed = false;
  Object? writeError;

  void _recordWrite() {
    writeCount++;
    final error = writeError;
    if (error != null) throw error;
  }

  @override
  Stream<Uint8List> get stream => _inputController.stream;

  @override
  StreamSink<List<int>> get sink => _sink;

  @override
  Future<void> get done => _doneCompleter.future;

  @override
  Future<void> close() async {
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    await _inputController.close();
  }

  @override
  void destroy() {
    destroyed = true;
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    unawaited(_inputController.close());
  }

  @override
  Future<void> flush() async {}
}

class _RecordingSink implements StreamSink<List<int>> {
  _RecordingSink(this._onAdd);

  final void Function() _onAdd;

  @override
  void add(List<int> data) => _onAdd();

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final data in stream) {
      add(data);
    }
  }

  @override
  Future<void> close() async {}

  @override
  Future<void> get done async {}
}

void main() {
  final clientLibrary = reflectClass(SSHClient).owner as LibraryMirror;
  Symbol privateSymbol(String name) =>
      MirrorSystem.getSymbol(name, clientLibrary);
  final transportLibrary = reflectClass(SSHTransport).owner as LibraryMirror;
  Symbol transportPrivateSymbol(String name) =>
      MirrorSystem.getSymbol(name, transportLibrary);

  group('SSHKeepAlive', () {
    test('calls ping at specified interval', () async {
      var pingCount = 0;
      final completer = Completer<void>();

      final keepAlive = SSHKeepAlive(
        interval: const Duration(milliseconds: 10),
        ping: () async {
          pingCount++;
          if (pingCount >= 3) {
            completer.complete();
          }
        },
      );

      keepAlive.start();
      await completer.future;
      keepAlive.stop();

      expect(pingCount, greaterThanOrEqualTo(3));
    });

    test('prevents overlapping pings', () async {
      var pingCount = 0;
      var activePings = 0;
      var maxActivePings = 0;
      final completer = Completer<void>();

      final keepAlive = SSHKeepAlive(
        interval: const Duration(milliseconds: 10),
        ping: () async {
          pingCount++;
          activePings++;
          if (activePings > maxActivePings) {
            maxActivePings = activePings;
          }
          // Sleep longer than the interval to cause an overlapping tick
          await Future.delayed(const Duration(milliseconds: 50));
          activePings--;
          if (pingCount >= 2 && !completer.isCompleted) {
            completer.complete();
          }
        },
      );

      keepAlive.start();
      // Wait for a few intervals. If overlapping wasn't prevented, activePings would exceed 1.
      await Future.delayed(const Duration(milliseconds: 100));
      keepAlive.stop();

      expect(maxActivePings, equals(1));
    });

    test('handles ping errors and resets isPinging status', () async {
      var pingCount = 0;
      final completer = Completer<void>();

      final keepAlive = SSHKeepAlive(
        interval: const Duration(milliseconds: 10),
        ping: () async {
          pingCount++;
          if (pingCount == 1) {
            throw Exception('ping failed');
          }
          if (pingCount == 2) {
            completer.complete();
          }
        },
      );

      keepAlive.start();
      await completer.future;
      keepAlive.stop();

      expect(pingCount, equals(2));
    });

    test(
      'interval == timeout detects dead link in 2 * timeout from first probe (not 4 * timeout)',
      () async {
        final clock = _VirtualClock();
        final pingTimes = <Duration>[];
        final timeoutTimes = <Duration>[];
        final errors = <TimeoutException>[];

        final keepAlive = SSHKeepAlive(
          interval: const Duration(seconds: 10),
          timeout: const Duration(seconds: 10),
          maxMissed: 2,
          ping: () {
            pingTimes.add(clock.elapsed);
            return Completer<void>().future;
          },
          onTimeout: (error) {
            timeoutTimes.add(clock.elapsed);
            errors.add(error);
          },
        );

        clock.run(keepAlive.start);

        // Probe 1 starts at 10s.
        await clock.elapse(const Duration(seconds: 10));
        expect(pingTimes, equals([const Duration(seconds: 10)]));
        expect(errors, isEmpty);

        // Probe 1 times out at 20s; Probe 2 fires immediately at 20s instead
        // of skipping an entire interval to 30s.
        await clock.elapse(const Duration(seconds: 10));
        expect(
          pingTimes,
          equals([const Duration(seconds: 10), const Duration(seconds: 20)]),
        );
        expect(errors, isEmpty);

        // Probe 2 times out at 30s -> 20s (= 2 * timeout) from first probe,
        // 30s from start (vs 40s = 4 * timeout under the old Timer.periodic).
        await clock.elapse(const Duration(seconds: 10));
        expect(errors, hasLength(1));
        expect(errors.single.duration, equals(const Duration(seconds: 10)));
        expect(timeoutTimes, equals([const Duration(seconds: 30)]));
        expect(
          timeoutTimes.single - pingTimes.first,
          equals(const Duration(seconds: 20)),
        );

        // Does not re-arm or invoke onTimeout again after stopping.
        await clock.elapse(const Duration(seconds: 60));
        expect(pingTimes, hasLength(2));
        expect(errors, hasLength(1));
        expect(clock.activeTimerCount, equals(0));
      },
    );

    test(
      'real timer interval == timeout triggers in ~2 * timeout from first probe',
      () async {
        const probeWindow = Duration(milliseconds: 50);
        final stopwatch = Stopwatch()..start();
        Duration? firstPingAt;
        Duration? timedOutAt;
        final done = Completer<TimeoutException>();
        var pingCount = 0;

        final keepAlive = SSHKeepAlive(
          interval: probeWindow,
          timeout: probeWindow,
          maxMissed: 2,
          ping: () {
            pingCount++;
            firstPingAt ??= stopwatch.elapsed;
            return Completer<void>().future;
          },
          onTimeout: (error) {
            timedOutAt = stopwatch.elapsed;
            if (!done.isCompleted) done.complete(error);
          },
        );

        keepAlive.start();
        final failure = await done.future.timeout(const Duration(seconds: 2));
        expect(failure, isA<TimeoutException>());
        expect(pingCount, equals(2));
        expect(firstPingAt, isNotNull);
        expect(timedOutAt, isNotNull);
        // 2 * 50ms = 100ms from first probe (old skipped-tick code took >= 150ms
        // from first probe and >= 200ms from start).
        final sinceFirstPing = timedOutAt! - firstPingAt!;
        expect(sinceFirstPing, greaterThanOrEqualTo(const Duration(milliseconds: 85)));
        expect(sinceFirstPing, lessThan(const Duration(milliseconds: 145)));
      },
    );

    test('timeout < interval preserves exact interval cadence between probes', () async {
      final clock = _VirtualClock();
      final pingTimes = <Duration>[];
      Duration? timedOutAt;

      final keepAlive = SSHKeepAlive(
        interval: const Duration(seconds: 10),
        timeout: const Duration(seconds: 4),
        maxMissed: 2,
        ping: () {
          pingTimes.add(clock.elapsed);
          return Completer<void>().future;
        },
        onTimeout: (_) => timedOutAt = clock.elapsed,
      );

      clock.run(keepAlive.start);
      await clock.elapse(const Duration(seconds: 25));

      expect(
        pingTimes,
        equals([const Duration(seconds: 10), const Duration(seconds: 20)]),
      );
      expect(timedOutAt, equals(const Duration(seconds: 24)));
    });

    test('resets missed counter after transient failure followed by success', () async {
      final clock = _VirtualClock();
      var call = 0;
      var timeoutCount = 0;

      final keepAlive = SSHKeepAlive(
        interval: const Duration(seconds: 10),
        timeout: const Duration(seconds: 10),
        maxMissed: 2,
        ping: () async {
          call++;
          if (call == 1) {
            // Probe 1 times out -> _missed = 1
            return Completer<void>().future;
          }
          if (call == 2) {
            // Probe 2 succeeds -> _missed resets to 0
            return;
          }
          // Probes 3 and 4 time out -> _missed reaches 2 -> onTimeout
          return Completer<void>().future;
        },
        onTimeout: (_) => timeoutCount++,
      );

      clock.run(keepAlive.start);
      // t=10s: probe 1 starts -> t=20s: times out (_missed=1) -> probe 2 runs & succeeds (_missed=0)
      await clock.elapse(const Duration(seconds: 20));
      expect(call, equals(2));
      expect(timeoutCount, equals(0));

      // t=30s: probe 3 starts -> t=40s: times out (_missed=1, NOT 2!) -> probe 4 starts
      await clock.elapse(const Duration(seconds: 20));
      expect(call, equals(4));
      expect(timeoutCount, equals(0));

      // t=50s: probe 4 times out (_missed=2) -> onTimeout fires once
      await clock.elapse(const Duration(seconds: 10));
      expect(timeoutCount, equals(1));

      await clock.elapse(const Duration(seconds: 30));
      expect(call, equals(4));
      expect(timeoutCount, equals(1));
    });

    test('stop() mid-ping prevents post-stop re-arm and onTimeout on late settlement', () async {
      for (final failLate in [false, true]) {
        final clock = _VirtualClock();
        final inFlight = Completer<void>();
        var pingCount = 0;
        var timeoutCount = 0;

        final keepAlive = SSHKeepAlive(
          interval: const Duration(seconds: 10),
          timeout: const Duration(seconds: 10),
          maxMissed: 1,
          ping: () {
            pingCount++;
            return inFlight.future;
          },
          onTimeout: (_) => timeoutCount++,
        );

        clock.run(keepAlive.start);
        await clock.elapse(const Duration(seconds: 10));
        expect(pingCount, equals(1));

        // Stop mid-ping before timeout or settlement.
        await clock.elapse(const Duration(seconds: 5));
        clock.run(keepAlive.stop);

        // Settle the orphaned ping after stop().
        if (failLate) {
          inFlight.completeError(Exception('late error after stop'));
        } else {
          inFlight.complete();
        }
        await clock.elapse(const Duration(seconds: 60));

        expect(pingCount, equals(1));
        expect(timeoutCount, equals(0));
        expect(clock.activeTimerCount, equals(0));
      }
    });

    test('rapid stop() + start() ignores stale generation failure and success', () async {
      // Part 1: stale generation 1 failure cannot trigger generation 2 onTimeout.
      {
        final clock = _VirtualClock();
        final gen1Ping = Completer<void>();
        var pingCount = 0;
        var timeoutCount = 0;

        final keepAlive = SSHKeepAlive(
          interval: const Duration(seconds: 10),
          timeout: const Duration(seconds: 10),
          maxMissed: 1,
          ping: () {
            pingCount++;
            if (pingCount == 1) return gen1Ping.future;
            return Future<void>.value();
          },
          onTimeout: (_) => timeoutCount++,
        );

        clock.run(keepAlive.start);
        await clock.elapse(const Duration(seconds: 10));
        expect(pingCount, equals(1));

        // Restart while gen 1 ping is still in flight.
        await clock.elapse(const Duration(seconds: 2));
        clock.run(() {
          keepAlive.stop();
          keepAlive.start();
        });

        // Stale gen 1 ping fails at t=14s -> must be ignored.
        await clock.elapse(const Duration(seconds: 2));
        gen1Ping.completeError(Exception('stale gen 1 failure'));
        await clock.elapse(const Duration(seconds: 10));

        expect(pingCount, equals(2));
        expect(timeoutCount, equals(0));
        clock.run(keepAlive.stop);
      }

      // Part 2: stale generation 1 success while still in flight cannot reset
      // generation 2 missed count.
      {
        final clock = _VirtualClock();
        final gen1Ping = Completer<void>();
        var pingCount = 0;
        var timeoutCount = 0;

        final keepAlive = SSHKeepAlive(
          interval: const Duration(seconds: 5),
          timeout: const Duration(seconds: 15),
          maxMissed: 2,
          ping: () async {
            pingCount++;
            if (pingCount == 1) {
              // Gen 1 probe stays in flight until t=20s unless completed earlier.
              await gen1Ping.future;
              return;
            }
            throw Exception('gen 2 failure #$pingCount');
          },
          onTimeout: (_) => timeoutCount++,
        );

        clock.run(keepAlive.start);
        // t=5s: gen 1 probe starts (timeout at t=20s).
        await clock.elapse(const Duration(seconds: 5));
        expect(pingCount, equals(1));

        // t=6s: rapid stop + start begins generation 2 (first probe at t=11s).
        await clock.elapse(const Duration(seconds: 1));
        clock.run(() {
          keepAlive.stop();
          keepAlive.start();
        });

        // t=11s: gen 2 probe 1 fails -> _missed = 1 (next probe at t=16s).
        await clock.elapse(const Duration(seconds: 5));
        expect(pingCount, equals(2));
        expect(timeoutCount, equals(0));

        // t=12s: stale gen 1 probe (still in flight!) resolves cleanly; must NOT
        // reset gen 2 _missed back to 0.
        await clock.elapse(const Duration(seconds: 1));
        gen1Ping.complete();
        await clock.elapse(const Duration(seconds: 4));

        // t=16s: gen 2 probe 2 fails -> _missed reaches 2 -> onTimeout fires.
        expect(pingCount, equals(3));
        expect(timeoutCount, equals(1));
      }
    });

    test('start() is idempotent even while a ping is currently in flight', () async {
      final clock = _VirtualClock();
      final inFlight = Completer<void>();
      var pingCount = 0;

      final keepAlive = SSHKeepAlive(
        interval: const Duration(seconds: 10),
        timeout: null,
        ping: () {
          pingCount++;
          return inFlight.future;
        },
      );

      clock.run(keepAlive.start);
      await clock.elapse(const Duration(seconds: 10));
      expect(pingCount, equals(1));

      // Calling start() again while mid-ping must not schedule a duplicate chain.
      clock.run(keepAlive.start);
      await clock.elapse(const Duration(seconds: 30));
      expect(pingCount, equals(1));

      clock.run(keepAlive.stop);
      inFlight.complete();
    });
  });

  group('SSHClient global request write failure', () {
    test('closes transport and destroys open channels when _sendGlobalRequest write throws', () async {
      final socket = _FakeSSHSocket();
      final client = SSHClient(
        socket,
        username: 'demo',
        keepAliveInterval: null,
      );
      final clientMirror = reflect(client);
      final authenticated = clientMirror
          .getField(privateSymbol('_authenticated'))
          .reflectee as Completer<void>;
      authenticated.complete();
      final transport = clientMirror
          .getField(privateSymbol('_transport'))
          .reflectee as SSHTransport;
      reflect(transport).setField(
        transportPrivateSymbol('_kexInProgress'),
        false,
      );

      final channelController =
          clientMirror.invoke(privateSymbol('_acceptChannel'), const [], {
        #localChannelId: 7,
        #remoteChannelId: 8,
        #remoteInitialWindowSize: 1024,
        #remoteMaximumPacketSize: 1024,
      }).reflectee as SSHChannelController;

      final pendingShell = channelController.channel.sendShell();
      final channelDone = channelController.channel.done;
      final clientDone = expectLater(
        client.done,
        throwsA(isA<SSHSocketError>()),
      );
      final shellFailed = expectLater(
        pendingShell,
        throwsA(isA<SSHSocketError>()),
      );

      final writeError = StateError('broken pipe');
      socket.writeError = writeError;

      await expectLater(client.ping(), throwsA(same(writeError)));
      expect(client.isClosed, isTrue);
      expect(socket.destroyed, isTrue);

      await clientDone;
      await shellFailed;
      await channelDone.timeout(const Duration(seconds: 2));

      final writesBeforeRetry = socket.writeCount;
      await expectLater(
        client.forwardLocal('example.com', 22),
        throwsA(same(writeError)),
      );
      expect(socket.writeCount, equals(writesBeforeRetry));

      socket.writeError = null;
      await client.close();
    });
  });
}
