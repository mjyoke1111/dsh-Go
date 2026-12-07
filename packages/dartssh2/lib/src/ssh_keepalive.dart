import 'dart:async';

/// A wrapper around one-shot [Timer]s that calls [ping] on [interval] cadence
/// without overlapping probes, and can be started or stopped idempotently.
class SSHKeepAlive {
  Timer? _timer;

  final Duration interval;

  /// Maximum time to wait for a single [ping] reply before counting it as
  /// missed. Set to `null` to wait indefinitely.
  final Duration? timeout;

  /// Number of consecutive missed or failed pings before invoking [onTimeout]
  /// and stopping the keep-alive timer.
  final int maxMissed;

  final Future Function() ping;

  /// Called once [maxMissed] consecutive pings time out or fail.
  final void Function(TimeoutException error)? onTimeout;

  int _generation = 0;
  bool _running = false;
  int _missed = 0;

  SSHKeepAlive({
    required this.ping,
    this.interval = const Duration(seconds: 10),
    this.timeout = const Duration(seconds: 10),
    this.maxMissed = 2,
    this.onTimeout,
  }) : assert(maxMissed >= 1, 'maxMissed must be at least 1');

  void start() {
    if (_running) return;
    _running = true;
    _missed = 0;
    final generation = ++_generation;
    _scheduleNext(interval, generation);
  }

  void stop() {
    if (!_running && _timer == null) {
      _missed = 0;
      return;
    }
    _running = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    _missed = 0;
  }

  void _scheduleNext(Duration delay, int generation) {
    if (!_running || generation != _generation) return;
    _timer?.cancel();
    _timer = Timer(delay, () {
      unawaited(_runProbe(generation));
    });
  }

  Future<void> _runProbe(int generation) async {
    if (!_running || generation != _generation) return;
    _timer = null;
    Object? lastError;
    var probeTimedOut = false;
    final limit = timeout;
    try {
      final future = ping();
      if (limit != null) {
        await future.timeout(
          limit,
          onTimeout: () {
            probeTimedOut = true;
            throw TimeoutException(
              'SSH keep-alive probe timed out after $limit',
              limit,
            );
          },
        );
      } else {
        await future;
      }
      if (!_running || generation != _generation) return;
      _missed = 0;
    } catch (error) {
      if (!_running || generation != _generation) return;
      lastError = error;
      _missed++;
    }

    if (!_running || generation != _generation) return;
    if (lastError != null && _missed >= maxMissed) {
      final failure = lastError is TimeoutException
          ? lastError
          : TimeoutException(
              'SSH keep-alive failed after $_missed missed probes: $lastError',
              timeout,
            );
      stop();
      onTimeout?.call(failure);
      return;
    }

    final nextDelay = (probeTimedOut && limit != null)
        ? (limit >= interval ? Duration.zero : interval - limit)
        : interval;
    _scheduleNext(nextDelay, generation);
  }
}
