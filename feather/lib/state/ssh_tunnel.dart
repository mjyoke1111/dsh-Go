import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Local loopback TCP port forward backed by a `dartssh2` [SSHClient].
///
/// Binds `127.0.0.1:0` and forwards each accepted local connection to
/// `127.0.0.1:<remotePort>` on the remote SSH host.
class FeatherSshTunnel {
  FeatherSshTunnel._(
    this._client,
    this._server,
    this._remotePort, [
    this._remoteEofGraceTimeout = _defaultRemoteEofGraceTimeout,
  ]) {
    _serverSub = _server.listen(
      _handleIncomingConnection,
      onError: (Object _) {},
    );
    unawaited(
      _client.done.then(
        (_) => close(),
        onError: (Object _) => close(),
      ),
    );
  }

  /// Wraps an already-authenticated [SSHClient] and bound [ServerSocket] for
  /// deterministic bridge, backpressure, and half-close unit tests.
  factory FeatherSshTunnel.fromClientForTest({
    required SSHClient client,
    required ServerSocket server,
    required int remotePort,
    Duration remoteEofGraceTimeout = _defaultRemoteEofGraceTimeout,
  }) => FeatherSshTunnel._(
    client,
    server,
    remotePort,
    remoteEofGraceTimeout,
  );

  /// [SharedPreferences] key storing TOFU-pinned SSH host-key fingerprints.
  static const String knownHostsPrefsKey = 'feather.ssh_known_hosts.v1';

  static const Duration _forwardOpenTimeout = Duration(seconds: 8);
  static const int backpressureHighWaterBytes = 512 * 1024;
  static const int maxConcurrentBridges = 64;
  static const Duration _defaultRemoteEofGraceTimeout = Duration(seconds: 5);

  final SSHClient _client;
  final ServerSocket _server;
  final int _remotePort;
  final Duration _remoteEofGraceTimeout;
  final Set<void Function()> _activeClosers = {};
  StreamSubscription<Socket>? _serverSub;
  bool _closed = false;

  /// Count of currently active forwarded socket bridges (used by tests).
  int get activeBridgeCountForTest => _activeClosers.length;

  int get localPort => _server.port;

  Uri get localBaseUri => Uri.parse('http://127.0.0.1:$localPort');

  bool get isClosed => _closed;

  Future<void> get done => _client.done;

  /// Probes whether the underlying SSH transport is still alive using an SSH
  /// keepalive ping bounded by [timeout].
  Future<bool> probeAlive({Duration timeout = const Duration(seconds: 3)}) async {
    if (_closed || _client.isClosed) return false;
    try {
      await _client.ping().timeout(timeout);
      return !_closed && !_client.isClosed;
    } on Object {
      return false;
    }
  }

  /// Formats a `dartssh2` host-key verification callback payload into a stable
  /// `<type> SHA256:<base64>` fingerprint string.
  static String formatHostKeyFingerprint(String keyType, Uint8List fingerprint) {
    final decoded = utf8.decode(fingerprint, allowMalformed: true);
    final fp = decoded.startsWith('SHA256:')
        ? decoded
        : 'SHA256:${base64.encode(fingerprint).replaceAll('=', '')}';
    return '$keyType $fp';
  }

  /// Trust-On-First-Use (TOFU) host-key verification stored in [prefs] under
  /// [knownHostsPrefsKey].
  ///
  /// Accepts and pins the key on first connection to `host:port`. Rejects any
  /// subsequent mismatch with a descriptive [StateError].
  static Future<bool> verifySshHostKey(
    SharedPreferences prefs, {
    required String host,
    required int port,
    required String keyType,
    required Uint8List fingerprint,
  }) async {
    final trimmedHost = host.trim();
    final hostKeyId = '${trimmedHost.toLowerCase()}:$port';
    final formatted = formatHostKeyFingerprint(keyType, fingerprint);
    final known = _readKnownHosts(prefs);
    final pinned = known[hostKeyId];

    if (pinned == null) {
      known[hostKeyId] = formatted;
      await prefs.setString(knownHostsPrefsKey, jsonEncode(known));
      return true;
    }

    if (pinned == formatted) {
      return true;
    }

    throw StateError(
      'SSH host key changed for $trimmedHost:$port '
      '(expected $pinned, received $formatted). '
      'Clear the pinned host key only if this server was legitimately reinstalled.',
    );
  }

  /// Removes a previously pinned TOFU host key for `host:port`.
  static Future<void> clearKnownHost(
    SharedPreferences prefs, {
    required String host,
    required int port,
  }) async {
    final hostKeyId = '${host.trim().toLowerCase()}:$port';
    final known = _readKnownHosts(prefs);
    if (known.remove(hostKeyId) != null) {
      if (known.isEmpty) {
        await prefs.remove(knownHostsPrefsKey);
      } else {
        await prefs.setString(knownHostsPrefsKey, jsonEncode(known));
      }
    }
  }

  static Map<String, String> _readKnownHosts(SharedPreferences prefs) {
    final raw = prefs.getString(knownHostsPrefsKey);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return <String, String>{};
      return <String, String>{
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } on Object {
      return <String, String>{};
    }
  }

  /// Opens an authenticated SSH connection and starts forwarding a local
  /// ephemeral port to `127.0.0.1:[remotePort]` on [host].
  ///
  /// When [prefs] is provided, server host keys are verified and pinned via
  /// Trust-On-First-Use (TOFU) in [knownHostsPrefsKey].
  static Future<FeatherSshTunnel> open({
    required String host,
    required int port,
    required String username,
    String? password,
    String? privateKeyPem,
    required int remotePort,
    Duration timeout = const Duration(seconds: 15),
    SharedPreferences? prefs,
    void Function(void Function() cancel)? onCancelHook,
  }) async {
    final trimmedHost = host.trim();
    final trimmedUser = username.trim();
    if (trimmedHost.isEmpty) {
      throw ArgumentError.value(host, 'host', 'SSH host is required');
    }
    if (trimmedUser.isEmpty) {
      throw ArgumentError.value(username, 'username', 'SSH username is required');
    }
    if (port <= 0 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'SSH port must be between 1 and 65535');
    }
    if (remotePort <= 0 || remotePort > 65535) {
      throw ArgumentError.value(remotePort, 'remotePort', 'Remote port must be between 1 and 65535');
    }

    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final left = timeout - stopwatch.elapsed;
      if (left <= Duration.zero) {
        throw TimeoutException('SSH connection timed out', timeout);
      }
      return left;
    }

    var cancelled = false;
    SSHSocket? sshSocket;
    SSHClient? client;
    ServerSocket? server;

    void abortInFlight() {
      cancelled = true;
      final activeServer = server;
      final activeClient = client;
      final activeSocket = sshSocket;
      if (activeServer != null) {
        unawaited(_ignoreError(activeServer.close()));
      }
      if (activeClient != null) {
        unawaited(_ignoreError(activeClient.close()));
      } else if (activeSocket != null) {
        try {
          activeSocket.destroy();
        } on Object {
          // Socket already closed.
        }
      }
    }

    onCancelHook?.call(abortInFlight);

    List<SSHKeyPair>? identities;
    final trimmedKey = privateKeyPem?.trim();
    if (trimmedKey != null && trimmedKey.isNotEmpty) {
      final passphrase = SSHKeyPair.isEncryptedPem(trimmedKey) ? password : null;
      final hasPassphrase = passphrase != null && passphrase.isNotEmpty;
      // Offload PEM decoding/bcrypt KDF to a worker isolate so UI frames stay smooth.
      if (hasPassphrase || trimmedKey.length > 512) {
        identities = await Isolate.run(() => SSHKeyPair.fromPem(trimmedKey, passphrase)).timeout(remaining());
      } else {
        identities = SSHKeyPair.fromPem(trimmedKey, passphrase);
      }
      if (cancelled) {
        throw StateError('SSH connection cancelled');
      }
    }

    final hasPrivateKey = trimmedKey != null && trimmedKey.isNotEmpty;
    // When authenticating with a private key, `password` is strictly the local
    // PEM passphrase and must NEVER be sent to the remote server as a login
    // password or keyboard-interactive response.
    final loginPassword = !hasPrivateKey && password != null && password.isNotEmpty ? password : null;
    StateError? hostKeyMismatchError;

    try {
      final connectBudget = remaining();
      sshSocket = await SSHSocket.connect(trimmedHost, port, timeout: connectBudget);
      if (cancelled) {
        sshSocket.destroy();
        throw StateError('SSH connection cancelled');
      }

      final handshakeBudget = remaining();
      client = SSHClient(
        sshSocket,
        username: trimmedUser,
        identities: identities,
        onPasswordRequest: loginPassword != null ? () => loginPassword : null,
        onUserInfoRequest: loginPassword != null
            ? (request) => List<String>.filled(request.prompts.length, loginPassword)
            : null,
        onVerifyHostKey: prefs == null
            ? null
            : (String keyType, Uint8List fingerprint) async {
                try {
                  return await verifySshHostKey(
                    prefs,
                    host: trimmedHost,
                    port: port,
                    keyType: keyType,
                    fingerprint: fingerprint,
                  );
                } on StateError catch (error) {
                  hostKeyMismatchError = error;
                  return false;
                }
              },
        handshakeTimeout: handshakeBudget,
        authTimeout: handshakeBudget,
        keepAliveInterval: const Duration(seconds: 15),
      );

      await client.authenticated.timeout(remaining());
      if (cancelled) {
        throw StateError('SSH connection cancelled');
      }

      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      if (cancelled) {
        throw StateError('SSH connection cancelled');
      }
      return FeatherSshTunnel._(client, server, remotePort);
    } on Object {
      if (server != null) {
        await _ignoreError(server.close());
      }
      if (client != null) {
        await _ignoreError(client.close());
      } else if (sshSocket != null) {
        await _ignoreError(sshSocket.close());
      }
      if (hostKeyMismatchError != null) {
        throw hostKeyMismatchError!;
      }
      rethrow;
    } finally {
      stopwatch.stop();
    }
  }

  void _handleIncomingConnection(Socket localSocket) {
    if (_closed || _client.isClosed || _activeClosers.length >= maxConcurrentBridges) {
      localSocket.destroy();
      return;
    }
    try {
      localSocket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort TCP_NODELAY on loopback forwarding socket.
    }
    unawaited(_bridgeConnection(localSocket));
  }

  Future<void> _bridgeConnection(Socket localSocket) async {
    SSHForwardChannel? channel;
    StreamSubscription<Uint8List>? localToRemote;
    StreamSubscription<Uint8List>? remoteToLocal;
    Timer? remoteEofTimer;
    var pairClosed = false;
    var localEnded = false;
    var remoteEnded = false;
    var localWriteClosed = false;
    var remoteWriteClosed = false;

    void closePair() {
      if (pairClosed) return;
      pairClosed = true;
      remoteEofTimer?.cancel();
      remoteEofTimer = null;
      _activeClosers.remove(closePair);
      unawaited(_ignoreError(localToRemote?.cancel()));
      unawaited(_ignoreError(remoteToLocal?.cancel()));
      try {
        localSocket.destroy();
      } on Object {
        // Socket already closed.
      }
      try {
        channel?.destroy();
      } on Object {
        // Channel already closed.
      }
    }

    void finishGracefullyIfDone() {
      if (pairClosed || !localEnded || !remoteEnded || !localWriteClosed || !remoteWriteClosed) return;
      pairClosed = true;
      remoteEofTimer?.cancel();
      remoteEofTimer = null;
      _activeClosers.remove(closePair);
      unawaited(_ignoreError(localToRemote?.cancel()));
      unawaited(_ignoreError(remoteToLocal?.cancel()));
    }

    _activeClosers.add(closePair);

    try {
      final forwardFuture = _client.forwardLocal(
        '127.0.0.1',
        _remotePort,
        localHost: '127.0.0.1',
        localPort: localSocket.remotePort,
      );

      // Guard against channel leak if close() or the 8s timeout fires before
      // forwardLocal() resolves.
      unawaited(
        forwardFuture.then(
          (opened) {
            if (_closed || pairClosed) {
              try {
                opened.destroy();
              } on Object {
                // Channel already closed.
              }
            }
          },
          onError: (Object _) {},
        ),
      );

      final activeChannel = await forwardFuture.timeout(_forwardOpenTimeout);
      channel = activeChannel;
      if (_closed || pairClosed) {
        try {
          activeChannel.destroy();
        } on Object {
          // Channel already closed.
        }
        closePair();
        return;
      }

      // Bounded uplink backpressure: avoid calling `activeChannel.flush()` on
      // small requests (so multiplexed channels stay un-stalled), but pause
      // `localSocket` whenever buffered uplink bytes reach the high-water mark
      // so large uploads over slow SSH links cannot grow `_sinkController` unboundedly.
      var remoteWriteClosing = false;
      Future<void> closeRemote({required bool flushFirst}) async {
        if (pairClosed || remoteWriteClosed || remoteWriteClosing) return;
        remoteWriteClosing = true;
        try {
          if (flushFirst) {
            await activeChannel.flush();
            if (pairClosed) return;
          }
          await activeChannel.sink.close();
          if (pairClosed) return;
          remoteWriteClosed = true;
          if (localEnded) {
            remoteEofTimer?.cancel();
            remoteEofTimer = null;
          }
          finishGracefullyIfDone();
        } on Object {
          closePair();
        }
      }

      Future<void> waitForUplinkDrain() async {
        await activeChannel.waitForWritable(maxBufferedBytes: backpressureHighWaterBytes);
        if (pairClosed || localEnded) return;
        await activeChannel.flush();
      }

      var pendingToRemote = 0;
      var localPaused = false;
      localToRemote = localSocket.listen(
        (Uint8List chunk) {
          if (pairClosed || remoteWriteClosed || remoteWriteClosing) return;
          try {
            // Pass Uint8List directly without copying via Uint8List.fromList.
            activeChannel.sink.add(chunk);
          } on Object {
            closePair();
            return;
          }
          pendingToRemote += chunk.length;
          if (!localPaused && pendingToRemote >= backpressureHighWaterBytes) {
            localPaused = true;
            localToRemote?.pause();
            unawaited(
              waitForUplinkDrain().then(
                (_) {
                  pendingToRemote = 0;
                  localPaused = false;
                  if (!pairClosed && !localEnded) {
                    localToRemote?.resume();
                  }
                },
                onError: (Object _) => closePair(),
              ),
            );
          }
        },
        onError: (Object _) => closePair(),
        onDone: () {
          localEnded = true;
          remoteEofTimer?.cancel();
          remoteEofTimer = null;
          unawaited(closeRemote(flushFirst: true));
        },
        cancelOnError: true,
      );

      var pendingToLocal = 0;
      var remotePaused = false;
      remoteToLocal = activeChannel.stream.listen(
        (Uint8List chunk) {
          if (pairClosed) return;
          try {
            localSocket.add(chunk);
          } on Object {
            closePair();
            return;
          }
          pendingToLocal += chunk.length;
          if (!remotePaused && pendingToLocal >= backpressureHighWaterBytes) {
            remotePaused = true;
            remoteToLocal?.pause();
            unawaited(
              localSocket.flush().then(
                (_) {
                  pendingToLocal = 0;
                  remotePaused = false;
                  if (!pairClosed) {
                    remoteToLocal?.resume();
                  }
                },
                onError: (Object _) => closePair(),
              ),
            );
          }
        },
        onError: (Object _) => closePair(),
        onDone: () {
          remoteEnded = true;
          Future<void> closeLocal() async {
            try {
              await localSocket.flush();
              if (pairClosed) return;
              await localSocket.close();
              if (pairClosed) return;
              localWriteClosed = true;
              finishGracefullyIfDone();
              // Reclaim half-open loopback sockets if local never sends FIN
              // after remote closed cleanly.
              if (!pairClosed && !localEnded) {
                remoteEofTimer ??= Timer(_remoteEofGraceTimeout, () {
                  remoteEofTimer = null;
                  if (!pairClosed) {
                    closePair();
                  }
                });
              }
            } on Object {
              closePair();
            }
          }

          unawaited(closeLocal());
        },
        cancelOnError: true,
      );

      // Avoid immediate TCP RST (`localSocket.destroy()`) on normal SSH channel
      // EOF while `remoteToLocal` is still draining/flushing buffered bytes.
      unawaited(
        activeChannel.done.then(
          (_) {
            if (pairClosed) return;
            if (remoteEnded && localEnded && localWriteClosed && remoteWriteClosed) {
              finishGracefullyIfDone();
            } else if (remoteEnded && localWriteClosed) {
              if (!remoteWriteClosed && !remoteWriteClosing) {
                unawaited(closeRemote(flushFirst: false));
              }
              if (localEnded) {
                remoteEofTimer?.cancel();
                remoteEofTimer = null;
              }
            }
          },
          onError: (Object _) => closePair(),
        ),
      );
      unawaited(
        localSocket.done.then(
          (_) => finishGracefullyIfDone(),
          onError: (Object _) => closePair(),
        ),
      );
    } on Object {
      closePair();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;

    final closers = _activeClosers.toList(growable: false);
    _activeClosers.clear();
    for (final closePair in closers) {
      closePair();
    }

    final serverSub = _serverSub;
    _serverSub = null;
    if (serverSub != null) {
      await _ignoreError(serverSub.cancel());
    }
    await _ignoreError(_server.close());
    if (!_client.isClosed) {
      await _ignoreError(_client.close());
    }
  }

  static Future<void> _ignoreError(Future<Object?>? future) async {
    if (future == null) return;
    try {
      await future;
    } on Object {
      // Ignore cleanup errors during teardown.
    }
  }
}

/// A Trust-On-First-Use (TOFU) pinned SSH server host key entry.
class KnownSshHost {
  const KnownSshHost({
    required this.hostPort,
    required this.fingerprint,
  });

  /// Canonical `host:port` identifier.
  final String hostPort;

  /// Pinned fingerprint string (`<keyType> SHA256:<base64>`).
  final String fingerprint;

  @override
  bool operator ==(Object other) =>
      other is KnownSshHost &&
      other.hostPort == hostPort &&
      other.fingerprint == fingerprint;

  @override
  int get hashCode => Object.hash(hostPort, fingerprint);

  @override
  String toString() => 'KnownSshHost($hostPort, $fingerprint)';
}

/// Lists all TOFU-pinned SSH known hosts sorted deterministically by [KnownSshHost.hostPort].
List<KnownSshHost> listKnownSshHosts(SharedPreferences prefs) {
  final known = FeatherSshTunnel._readKnownHosts(prefs);
  final entries = [
    for (final entry in known.entries)
      KnownSshHost(hostPort: entry.key, fingerprint: entry.value),
  ]..sort((a, b) => a.hostPort.compareTo(b.hostPort));
  return List<KnownSshHost>.unmodifiable(entries);
}

/// Removes a single TOFU-pinned SSH host key by its `host:port` identifier.
Future<void> removeKnownSshHost(SharedPreferences prefs, String hostPort) async {
  final trimmed = hostPort.trim();
  if (trimmed.isEmpty) return;
  final normalized = trimmed.toLowerCase();
  final known = FeatherSshTunnel._readKnownHosts(prefs);
  final removed = known.remove(normalized) ?? known.remove(trimmed);
  if (removed != null) {
    if (known.isEmpty) {
      await prefs.remove(FeatherSshTunnel.knownHostsPrefsKey);
    } else {
      await prefs.setString(FeatherSshTunnel.knownHostsPrefsKey, jsonEncode(known));
    }
  }
}

/// Clears all TOFU-pinned SSH host keys stored under [FeatherSshTunnel.knownHostsPrefsKey].
Future<void> clearKnownSshHosts(SharedPreferences prefs) async {
  await prefs.remove(FeatherSshTunnel.knownHostsPrefsKey);
}

/// Namespace holding the [SharedPreferences] key for SSH known hosts.
abstract final class FeatherSshKnownHosts {
  static const String prefsKey = FeatherSshTunnel.knownHostsPrefsKey;
}
