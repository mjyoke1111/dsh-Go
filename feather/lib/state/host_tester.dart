import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hosts_state.dart';
import 'ssh_tunnel.dart';

/// Cooperative cancellation token for [testHostProfile].
///
/// Uses plain `void Function()` callbacks so this module stays independent of `dart:ui`.
class HostTestCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callbacks = _listeners.toList(growable: false);
    _listeners.clear();
    for (final cb in callbacks) {
      try {
        cb();
      } on Object {
        // Ignore cleanup errors raised by cancellation hooks.
      }
    }
  }

  /// Registers [cb] to be called immediately upon cancellation (or synchronously
  /// right now if this token is already cancelled).
  void onCancel(void Function() cb) {
    if (_cancelled) {
      try {
        cb();
      } on Object {
        // Ignore cleanup errors.
      }
      return;
    }
    _listeners.add(cb);
  }
}

/// Outcome of a one-shot connectivity and authentication probe for a [HostProfile].
class HostTestResult {
  const HostTestResult({
    required this.ok,
    required this.latency,
    required this.summary,
    this.detail,
  });

  final bool ok;
  final Duration latency;
  final String summary;
  final String? detail;

  @override
  String toString() =>
      'HostTestResult(ok: $ok, latency: ${latency.inMilliseconds}ms, summary: $summary${detail == null ? '' : ', detail: $detail'})';
}

/// Tests reachability and (when a token is configured) authentication for [host].
///
/// Shares a single [timeout] budget across SSH handshake, tunnel setup, health
/// check, and authentication so worst-case duration never exceeds 1× [timeout].
Future<HostTestResult> testHostProfile(
  HostProfile host, {
  Duration timeout = const Duration(seconds: 12),
  HostTestCancelToken? cancelToken,
  SharedPreferences? prefs,
}) async {
  if (cancelToken?.isCancelled ?? false) {
    return const HostTestResult(
      ok: false,
      latency: Duration.zero,
      summary: 'Connection test cancelled',
    );
  }

  switch (host.kind) {
    case HostKind.local:
      return const HostTestResult(
        ok: true,
        latency: Duration.zero,
        summary: 'Local on-device engine',
      );
    case HostKind.directHttp:
      return _testDirectHttp(
        host,
        timeout: timeout,
        stopwatch: Stopwatch()..start(),
        cancelToken: cancelToken,
      );
    case HostKind.sshTunnel:
      return _testSshTunnel(
        host,
        timeout: timeout,
        stopwatch: Stopwatch()..start(),
        cancelToken: cancelToken,
        prefs: prefs,
      );
  }
}

Duration _remainingBudget(Stopwatch stopwatch, Duration totalTimeout) {
  final left = totalTimeout - stopwatch.elapsed;
  if (left <= Duration.zero) {
    throw TimeoutException('Connection timed out', totalTimeout);
  }
  return left;
}

HostTestResult _cancelledResult(Stopwatch stopwatch) => HostTestResult(
  ok: false,
  latency: stopwatch.elapsed,
  summary: 'Connection test cancelled',
);

Future<HostTestResult> _testDirectHttp(
  HostProfile host, {
  required Duration timeout,
  required Stopwatch stopwatch,
  HostTestCancelToken? cancelToken,
}) async {
  final ({Uri baseUri, String? token}) resolved;
  try {
    resolved = _resolveDirectHttpTarget(host);
  } on FormatException catch (error) {
    stopwatch.stop();
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: error.message,
    );
  }

  if (cancelToken?.isCancelled ?? false) {
    stopwatch.stop();
    return _cancelledResult(stopwatch);
  }

  final baseUri = resolved.baseUri;
  final token = resolved.token;
  DshConnection? connection;

  try {
    final initialBudget = _remainingBudget(stopwatch, timeout);
    final activeConnection = DshConnection(
      baseUri,
      connectTimeout: initialBudget,
      requestTimeout: initialBudget,
    );
    connection = activeConnection;
    cancelToken?.onCancel(() => activeConnection.close(force: true));

    if (token != null && token.isNotEmpty) {
      await activeConnection.login(token).timeout(_remainingBudget(stopwatch, timeout));
      if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
      final elapsed = stopwatch.elapsed;
      return HostTestResult(
        ok: true,
        latency: elapsed,
        summary: 'Connected · ${elapsed.inMilliseconds} ms',
        detail: 'Authenticated with ${baseUri.host}:${baseUri.port}',
      );
    }

    final healthBudget = _remainingBudget(stopwatch, timeout);
    final health = await activeConnection.checkHealth(timeout: healthBudget).timeout(healthBudget);
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    final elapsed = stopwatch.elapsed;
    return switch (health) {
      DshHealth.ok => HostTestResult(
        ok: true,
        latency: elapsed,
        summary: 'Connected · ${elapsed.inMilliseconds} ms',
        detail: 'Reachable at ${baseUri.host}:${baseUri.port}',
      ),
      DshHealth.unauthorized => HostTestResult(
        ok: false,
        latency: elapsed,
        summary: 'Server reachable, but launch token is required',
        detail: 'Responded in ${elapsed.inMilliseconds} ms from ${baseUri.host}:${baseUri.port}',
      ),
      DshHealth.unreachable => HostTestResult(
        ok: false,
        latency: elapsed,
        summary: 'Could not reach ${baseUri.host}',
        detail: 'No response from ${baseUri.host}:${baseUri.port}',
      ),
    };
  } on DshException catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    return _formatDshFailure(
      error,
      latency: stopwatch.elapsed,
      timeout: timeout,
      hostLabel: baseUri.host,
    );
  } on SocketException catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    return _formatSocketFailure(
      error,
      latency: stopwatch.elapsed,
      target: baseUri.host,
    );
  } on TimeoutException catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'Connection timed out after ${_formatTimeout(timeout)}',
      detail: error.message ?? 'No response from ${baseUri.host}:${baseUri.port}',
    );
  } on Object catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: _conciseErrorSummary(error),
      detail: error.toString(),
    );
  } finally {
    stopwatch.stop();
    connection?.close(force: true);
  }
}

Future<HostTestResult> _testSshTunnel(
  HostProfile host, {
  required Duration timeout,
  required Stopwatch stopwatch,
  HostTestCancelToken? cancelToken,
  SharedPreferences? prefs,
}) async {
  final sshHost = host.sshHost?.trim() ?? '';
  final sshUsername = host.sshUsername?.trim() ?? '';
  if (sshHost.isEmpty) {
    stopwatch.stop();
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'SSH host is required.',
    );
  }
  if (sshUsername.isEmpty) {
    stopwatch.stop();
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'SSH username is required.',
    );
  }
  if (host.sshPort <= 0 || host.sshPort > 65535) {
    stopwatch.stop();
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'SSH port must be between 1 and 65535.',
    );
  }
  if (host.remotePort <= 0 || host.remotePort > 65535) {
    stopwatch.stop();
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'Remote port must be between 1 and 65535.',
    );
  }

  if (cancelToken?.isCancelled ?? false) {
    stopwatch.stop();
    return _cancelledResult(stopwatch);
  }

  FeatherSshTunnel? tunnel;
  DshConnection? connection;
  final internalCancel = HostTestCancelToken();
  cancelToken?.onCancel(internalCancel.cancel);
  var timedOut = false;
  final timeoutTimer = Timer(timeout, () {
    timedOut = true;
    internalCancel.cancel();
  });

  HostTestResult timeoutResult([String? detail]) => HostTestResult(
    ok: false,
    latency: stopwatch.elapsed,
    summary: tunnel == null
        ? 'SSH connection timed out after ${_formatTimeout(timeout)}'
        : 'SSH connected, but DSH timed out on remote port ${host.remotePort}',
    detail: detail ?? '$sshUsername@$sshHost:${host.sshPort}',
  );

  try {
    final sshBudget = _remainingBudget(stopwatch, timeout);
    final openFuture = FeatherSshTunnel.open(
      host: sshHost,
      port: host.sshPort,
      username: sshUsername,
      password: host.sshPassword,
      privateKeyPem: host.sshPrivateKey,
      remotePort: host.remotePort,
      timeout: sshBudget,
      prefs: prefs,
      onCancelHook: internalCancel.onCancel,
    );
    unawaited(
      openFuture.then(
        (opened) {
          if (internalCancel.isCancelled && !identical(tunnel, opened)) {
            unawaited(opened.close().catchError((Object _) {}));
          }
        },
        onError: (Object _) {},
      ),
    );
    tunnel = await openFuture.timeout(
      sshBudget,
      onTimeout: () {
        timedOut = true;
        internalCancel.cancel();
        throw TimeoutException('SSH connection timed out', timeout);
      },
    );

    final activeTunnel = tunnel;
    internalCancel.onCancel(() => unawaited(activeTunnel.close().catchError((Object _) {})));
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult();

    final httpBudget = _remainingBudget(stopwatch, timeout);
    connection = DshConnection(
      activeTunnel.localBaseUri,
      hostHeader: '127.0.0.1:${host.remotePort}',
      connectTimeout: httpBudget,
      requestTimeout: httpBudget,
    );
    final activeConnection = connection;
    internalCancel.onCancel(() => activeConnection.close(force: true));

    final remoteToken = _extractToken(host.remoteToken);
    if (remoteToken != null && remoteToken.isNotEmpty) {
      await activeConnection.login(remoteToken).timeout(_remainingBudget(stopwatch, timeout));
      if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
      if (timedOut) return timeoutResult();
      final elapsed = stopwatch.elapsed;
      return HostTestResult(
        ok: true,
        latency: elapsed,
        summary: 'SSH + DSH connected · ${elapsed.inMilliseconds} ms',
        detail: 'Authenticated via $sshUsername@$sshHost:${host.sshPort} → :${host.remotePort}',
      );
    }

    final healthBudget = _remainingBudget(stopwatch, timeout);
    final health = await activeConnection.checkHealth(timeout: healthBudget).timeout(healthBudget);
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult();
    final elapsed = stopwatch.elapsed;
    return switch (health) {
      DshHealth.ok => HostTestResult(
        ok: true,
        latency: elapsed,
        summary: 'SSH + DSH connected · ${elapsed.inMilliseconds} ms',
        detail: 'Tunnel $sshUsername@$sshHost:${host.sshPort} → :${host.remotePort}',
      ),
      DshHealth.unauthorized => HostTestResult(
        ok: false,
        latency: elapsed,
        summary: 'SSH connected (${elapsed.inMilliseconds} ms), but DSH requires a launch token',
        detail: 'Remote port ${host.remotePort} is reachable over $sshUsername@$sshHost:${host.sshPort}',
      ),
      DshHealth.unreachable => HostTestResult(
        ok: false,
        latency: elapsed,
        summary: 'SSH connected, but nothing is listening on remote port ${host.remotePort}',
        detail: 'SSH tunnel to $sshUsername@$sshHost:${host.sshPort} succeeded',
      ),
    };
  } on DshException catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.message);
    return _formatDshFailure(
      error,
      latency: stopwatch.elapsed,
      timeout: timeout,
      hostLabel: sshHost,
      sshRemotePort: host.remotePort,
    );
  } on SSHKeyDecryptError catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.message);
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'Could not decrypt SSH private key (check passphrase)',
      detail: error.message,
    );
  } on SSHKeyDecodeError catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.message);
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'Invalid SSH private key format',
      detail: error.message,
    );
  } on SSHAuthError catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.message);
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'SSH authentication failed for $sshUsername@$sshHost',
      detail: error.message,
    );
  } on SSHHandshakeError catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.message);
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'SSH handshake failed with $sshHost:${host.sshPort}',
      detail: error.message,
    );
  } on SSHDisconnectError catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.message);
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'SSH server closed the connection',
      detail: error.message,
    );
  } on SSHSocketError catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.error.toString());
    final inner = error.error;
    if (inner is SocketException) {
      return _formatSocketFailure(
        inner,
        latency: stopwatch.elapsed,
        target: '$sshHost:${host.sshPort}',
      );
    }
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'Could not reach SSH host $sshHost:${host.sshPort}',
      detail: inner.toString(),
    );
  } on SSHError catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.toString());
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: 'SSH connection failed',
      detail: error.toString(),
    );
  } on SocketException catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult(error.message);
    return _formatSocketFailure(
      error,
      latency: stopwatch.elapsed,
      target: '$sshHost:${host.sshPort}',
    );
  } on TimeoutException catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    return timeoutResult(error.message);
  } on Object catch (error) {
    if (cancelToken?.isCancelled ?? false) return _cancelledResult(stopwatch);
    if (timedOut) return timeoutResult();
    return HostTestResult(
      ok: false,
      latency: stopwatch.elapsed,
      summary: _conciseErrorSummary(error),
      detail: error.toString(),
    );
  } finally {
    timeoutTimer.cancel();
    internalCancel.cancel();
    stopwatch.stop();
    connection?.close(force: true);
    if (tunnel != null) {
      try {
        await tunnel.close();
      } on Object {
        // Ignore teardown errors during host test cleanup.
      }
    }
  }
}

({Uri baseUri, String? token}) _resolveDirectHttpTarget(HostProfile host) {
  final rawUrl = host.url?.trim() ?? '';
  if (rawUrl.isEmpty) {
    throw const FormatException('Server URL is required.');
  }

  final parsedLaunch = DshLaunchUrl.tryParse(rawUrl);
  if (parsedLaunch != null) {
    final explicitToken = _extractToken(host.token);
    return (
      baseUri: parsedLaunch.baseUri,
      token: explicitToken ?? parsedLaunch.token,
    );
  }

  final candidate = rawUrl.contains('://') ? rawUrl : 'http://$rawUrl';
  final uri = Uri.tryParse(candidate);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      (uri.hasPort && (uri.port <= 0 || uri.port > 65535))) {
    throw const FormatException('Enter a valid http:// or https:// URL.');
  }

  final queryToken = uri.queryParameters['token']?.trim();
  final token = _extractToken(host.token) ?? (queryToken != null && queryToken.isNotEmpty ? queryToken : null);
  final cleanUri = Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
    path: uri.path == '/' ? '' : uri.path,
  );
  return (baseUri: cleanUri, token: token);
}

String? _extractToken(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final launch = DshLaunchUrl.tryParse(trimmed);
  return launch != null ? launch.token : trimmed;
}

HostTestResult _formatDshFailure(
  DshException error, {
  required Duration latency,
  required Duration timeout,
  required String hostLabel,
  int? sshRemotePort,
}) {
  final viaSsh = sshRemotePort != null;
  if (error is DshHttpException) {
    if (error.isUnauthorized) {
      return HostTestResult(
        ok: false,
        latency: latency,
        summary: viaSsh
            ? 'SSH connected, but launch token was rejected (HTTP 401)'
            : 'Launch token rejected (HTTP 401)',
        detail: error.message,
      );
    }
    if (error.isForbidden) {
      return HostTestResult(
        ok: false,
        latency: latency,
        summary: viaSsh
            ? 'SSH connected, but host rejected request (HTTP 403)'
            : 'Host rejected request (HTTP 403)',
        detail: error.message,
      );
    }
    return HostTestResult(
      ok: false,
      latency: latency,
      summary: 'Server returned HTTP ${error.statusCode}',
      detail: error.message,
    );
  }

  if (error is DshTransportException) {
    final cause = error.cause;
    if (cause is TimeoutException) {
      return HostTestResult(
        ok: false,
        latency: latency,
        summary: viaSsh
            ? 'SSH connected, but DSH timed out on remote port $sshRemotePort'
            : 'Connection timed out after ${_formatTimeout(timeout)}',
        detail: error.message,
      );
    }
    if (cause is HandshakeException) {
      return HostTestResult(
        ok: false,
        latency: latency,
        summary: 'TLS handshake failed with $hostLabel',
        detail: cause.message.isNotEmpty ? cause.message : error.message,
      );
    }
    if (viaSsh) {
      return HostTestResult(
        ok: false,
        latency: latency,
        summary: 'SSH connected, but nothing is listening on remote port $sshRemotePort',
        detail: error.message,
      );
    }
    if (cause is SocketException) {
      return _formatSocketFailure(cause, latency: latency, target: hostLabel);
    }
    return HostTestResult(
      ok: false,
      latency: latency,
      summary: 'Could not reach $hostLabel',
      detail: error.message,
    );
  }

  return HostTestResult(
    ok: false,
    latency: latency,
    summary: error.message,
  );
}

HostTestResult _formatSocketFailure(
  SocketException error, {
  required Duration latency,
  required String target,
}) {
  final osMsg = error.osError?.message.trim();
  final detail = (osMsg != null && osMsg.isNotEmpty) ? osMsg : error.message.trim();
  return HostTestResult(
    ok: false,
    latency: latency,
    summary: 'Could not reach $target',
    detail: detail.isNotEmpty ? detail : null,
  );
}

String _formatTimeout(Duration timeout) {
  if (timeout.inMilliseconds < 1000) {
    return '${timeout.inMilliseconds} ms';
  }
  return '${timeout.inSeconds} s';
}

String _conciseErrorSummary(Object error) {
  if (error is FormatException) return error.message;
  if (error is StateError) return error.message;
  if (error is ArgumentError) {
    final msg = error.message;
    if (msg != null && '$msg'.trim().isNotEmpty) return '$msg'.trim();
  }
  if (error is HttpException) return error.message;
  final text = error.toString().trim();
  return text.isEmpty ? 'Connection failed' : text;
}
