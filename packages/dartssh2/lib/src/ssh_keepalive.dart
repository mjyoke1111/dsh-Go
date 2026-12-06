import 'dart:async';

/// A wrapper around [Timer] that calls [ping] every [interval], and can be
/// started or stopped idempotently.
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

  bool _isPinging = false;
  int _missed = 0;

  SSHKeepAlive({
    required this.ping,
    this.interval = const Duration(seconds: 10),
    this.timeout = const Duration(seconds: 10),
    this.maxMissed = 2,
    this.onTimeout,
  }) : assert(maxMissed >= 1, 'maxMissed must be at least 1');

  void start() {
    if (_timer != null) return;
    _missed = 0;
    _isPinging = false;
    _timer = Timer.periodic(interval, (timer) async {
      if (_isPinging) return;
      _isPinging = true;
      Object? lastError;
      try {
        final future = ping();
        final limit = timeout;
        if (limit != null) {
          await future.timeout(limit);
        } else {
          await future;
        }
        if (identical(_timer, timer)) {
          _missed = 0;
        }
      } catch (error) {
        lastError = error;
        if (identical(_timer, timer)) {
          _missed++;
        }
      } finally {
        if (identical(_timer, timer)) {
          _isPinging = false;
        }
      }
      if (!identical(_timer, timer)) return;
      if (lastError != null && _missed >= maxMissed) {
        final failure = lastError is TimeoutException
            ? lastError
            : TimeoutException(
                'SSH keep-alive failed after $_missed missed probes: $lastError',
                timeout,
              );
        stop();
        onTimeout?.call(failure);
      }
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _isPinging = false;
    _missed = 0;
  }
}
