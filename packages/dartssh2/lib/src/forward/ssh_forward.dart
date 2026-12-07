import 'dart:async';
import 'dart:typed_data';

import 'package:dartssh2/src/socket/ssh_socket.dart';
import 'package:dartssh2/src/ssh_channel.dart';

/// Filters outbound targets requested through a dynamic forward (SOCKS proxy).
///
/// Return `true` to allow connecting to `[host]:[port]`, `false` to deny.
typedef SSHDynamicConnectionFilter = bool Function(String host, int port);

/// Configuration options for dynamic SOCKS forwarding.
class SSHDynamicForwardOptions {
  /// Maximum time allowed to complete the SOCKS5 handshake and target request.
  final Duration handshakeTimeout;

  /// Maximum time allowed to establish the SSH forwarded connection to target.
  final Duration connectTimeout;

  /// Maximum number of simultaneous SOCKS client connections.
  final int maxConnections;

  /// Creates configuration options for dynamic SOCKS forwarding.
  const SSHDynamicForwardOptions({
    this.handshakeTimeout = const Duration(seconds: 10),
    this.connectTimeout = const Duration(seconds: 15),
    this.maxConnections = 128,
  }) : assert(maxConnections > 0, 'maxConnections must be greater than zero');
}

/// A local dynamic forwarding server (SOCKS5 CONNECT) managed by `SSHClient`.
abstract class SSHDynamicForward {
  /// Host/interface the local SOCKS server is bound to.
  String get host;

  /// Bound local port of the SOCKS server.
  int get port;

  /// Whether this forwarder has already been closed.
  bool get isClosed;

  /// Stops accepting new SOCKS connections and closes active ones.
  Future<void> close();
}

/// Adapts an [SSHChannel] to behave as an [SSHSocket].
class SSHForwardChannel implements SSHSocket {
  final SSHChannel _channel;

  /// Creates an [SSHForwardChannel] wrapping an underlying [_channel].
  SSHForwardChannel(this._channel) {
    _sink = _ForwardCountingSink(this, _sinkController.sink);
    _sinkSubscription = _sinkController.stream.listen(
      (data) {
        final bytes = data is Uint8List ? data : Uint8List.fromList(data);
        try {
          _channel.sink.add(SSHChannelData(bytes));
        } catch (_) {
          // Channel sink may already be closed during teardown.
        }
        _onSinkBytesDelivered(bytes.length);
      },
      onError: (Object _) {
        _pendingSinkBytes = 0;
        _sinkClosed = true;
        _channel.destroy();
      },
      onDone: () {
        _pendingSinkBytes = 0;
        _sinkClosed = true;
        unawaited(_channel.sink.close().catchError((Object _) {}));
      },
      cancelOnError: true,
    );
    unawaited(
      _channel.done
          .whenComplete(() => _closeSinkController(cancelSubscription: true))
          .catchError((Object _) {}),
    );
  }

  final _sinkController = StreamController<List<int>>();
  late final StreamSink<List<int>> _sink;
  late final StreamSubscription<List<int>> _sinkSubscription;
  var _pendingSinkBytes = 0;
  var _sinkClosed = false;

  void _onSinkBytesAdded(int length) {
    if (length <= 0 || _sinkClosed) return;
    _pendingSinkBytes += length;
  }

  void _onSinkBytesDelivered(int length) {
    if (length <= 0) return;
    _pendingSinkBytes =
        _pendingSinkBytes >= length ? _pendingSinkBytes - length : 0;
  }

  void _closeSinkController({bool cancelSubscription = false}) {
    _sinkClosed = true;
    if (cancelSubscription) {
      _pendingSinkBytes = 0;
      unawaited(_sinkSubscription.cancel().catchError((Object _) {}));
    }
    if (!_sinkController.isClosed) {
      unawaited(_sinkController.close().catchError((Object _) {}));
    }
  }

  /// Data received from the remote host.
  @override
  Stream<Uint8List> get stream => _channel.stream.map((data) => data.bytes);

  /// Write to this sink to send data to the remote host.
  @override
  StreamSink<List<int>> get sink => _sink;

  /// Waits until queued outbound bytes for this forwarded channel drop to or
  /// below [maxBufferedBytes], or returns immediately once closed.
  Future<void> waitForWritable({int maxBufferedBytes = 256 * 1024}) async {
    if (maxBufferedBytes < 0) {
      throw ArgumentError.value(
        maxBufferedBytes,
        'maxBufferedBytes',
        'must be >= 0',
      );
    }
    await Future<void>.microtask(() {});
    while (_pendingSinkBytes > 0 && !_sinkClosed) {
      await Future<void>.microtask(() {});
    }
    await _channel.waitForWritable(maxBufferedBytes: maxBufferedBytes);
  }

  /// Close our end of the channel. Returns a future that waits for the
  /// other side to close.
  @override
  Future<void> close() {
    _closeSinkController();
    return _channel.close();
  }

  /// A future that completes when both ends of the channel are closed.
  @override
  Future<void> get done => _channel.done;

  /// Destroys the socket in both directions.
  @override
  void destroy() {
    _closeSinkController(cancelSubscription: true);
    _channel.destroy();
  }

  /// Force flush any buffered outgoing data.
  @override
  Future<void> flush() async {
    await Future<void>.microtask(() {});
    while (_pendingSinkBytes > 0 && !_sinkClosed) {
      await Future<void>.microtask(() {});
    }
    await _channel.flush();
  }
}

class _ForwardCountingSink implements StreamSink<List<int>> {
  _ForwardCountingSink(this._owner, this._inner);

  final SSHForwardChannel _owner;
  final StreamSink<List<int>> _inner;

  @override
  void add(List<int> event) {
    _inner.add(event);
    _owner._onSinkBytesAdded(event.length);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _inner.addError(error, stackTrace);
  }

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) {
    return _inner.addStream(
      stream.map((event) {
        _owner._onSinkBytesAdded(event.length);
        return event;
      }),
    );
  }

  @override
  Future<dynamic> close() => _inner.close();

  @override
  Future<dynamic> get done => _inner.done;
}

/// An [SSHForwardChannel] specifically representing an incoming X11 forwarded channel.
class SSHX11Channel extends SSHForwardChannel {
  /// Originator address reported by the SSH server for this X11 channel.
  final String originatorIP;

  /// Originator port reported by the SSH server for this X11 channel.
  final int originatorPort;

  /// Creates an [SSHX11Channel] with [originatorIP] and [originatorPort].
  SSHX11Channel(
    super.channel, {
    required this.originatorIP,
    required this.originatorPort,
  });
}
