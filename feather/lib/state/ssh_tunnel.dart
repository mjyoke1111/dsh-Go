import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

/// Local loopback TCP port forward backed by a `dartssh2` [SSHClient].
///
/// Binds `127.0.0.1:0` and forwards each accepted local connection to
/// `127.0.0.1:<remotePort>` on the remote SSH host.
class FeatherSshTunnel {
  FeatherSshTunnel._(this._client, this._server, this._remotePort) {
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

  final SSHClient _client;
  final ServerSocket _server;
  final int _remotePort;
  final Set<void Function()> _activeClosers = {};
  StreamSubscription<Socket>? _serverSub;
  bool _closed = false;

  int get localPort => _server.port;

  Uri get localBaseUri => Uri.parse('http://127.0.0.1:$localPort');

  bool get isClosed => _closed;

  Future<void> get done => _client.done;

  /// Opens an authenticated SSH connection and starts forwarding a local
  /// ephemeral port to `127.0.0.1:[remotePort]` on [host].
  static Future<FeatherSshTunnel> open({
    required String host,
    required int port,
    required String username,
    String? password,
    String? privateKeyPem,
    required int remotePort,
    Duration timeout = const Duration(seconds: 15),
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

    List<SSHKeyPair>? identities;
    final trimmedKey = privateKeyPem?.trim();
    if (trimmedKey != null && trimmedKey.isNotEmpty) {
      final passphrase = SSHKeyPair.isEncryptedPem(trimmedKey) ? password : null;
      identities = SSHKeyPair.fromPem(trimmedKey, passphrase);
    }

    final nonEmptyPassword = password != null && password.isNotEmpty ? password : null;
    SSHSocket? sshSocket;
    SSHClient? client;
    ServerSocket? server;

    try {
      sshSocket = await SSHSocket.connect(trimmedHost, port, timeout: timeout);
      client = SSHClient(
        sshSocket,
        username: trimmedUser,
        identities: identities,
        onPasswordRequest: nonEmptyPassword != null ? () => nonEmptyPassword : null,
        onUserInfoRequest: nonEmptyPassword != null
            ? (request) => List<String>.filled(request.prompts.length, nonEmptyPassword)
            : null,
        handshakeTimeout: timeout,
        authTimeout: timeout,
        keepAliveInterval: const Duration(seconds: 15),
      );
      await client.authenticated.timeout(timeout);
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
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
      rethrow;
    }
  }

  void _handleIncomingConnection(Socket localSocket) {
    if (_closed || _client.isClosed) {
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
    var pairClosed = false;
    var localEnded = false;
    var remoteEnded = false;

    void closePair() {
      if (pairClosed) return;
      pairClosed = true;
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

    _activeClosers.add(closePair);

    try {
      channel = await _client.forwardLocal(
        '127.0.0.1',
        _remotePort,
        localHost: '127.0.0.1',
        localPort: localSocket.remotePort,
      );
      if (_closed || pairClosed) {
        closePair();
        return;
      }

      final activeChannel = channel;
      localToRemote = localSocket.listen(
        (chunk) {
          if (pairClosed) return;
          try {
            activeChannel.sink.add(chunk);
          } on Object {
            closePair();
          }
        },
        onError: (Object _) => closePair(),
        onDone: () {
          localEnded = true;
          unawaited(_ignoreError(activeChannel.sink.close()));
          if (remoteEnded) closePair();
        },
        cancelOnError: true,
      );

      remoteToLocal = activeChannel.stream.listen(
        (chunk) {
          if (pairClosed) return;
          try {
            localSocket.add(chunk);
          } on Object {
            closePair();
          }
        },
        onError: (Object _) => closePair(),
        onDone: () {
          remoteEnded = true;
          unawaited(
            _ignoreError(localSocket.close()).whenComplete(() {
              if (localEnded) closePair();
            }),
          );
        },
        cancelOnError: true,
      );

      unawaited(
        activeChannel.done.whenComplete(closePair),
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
