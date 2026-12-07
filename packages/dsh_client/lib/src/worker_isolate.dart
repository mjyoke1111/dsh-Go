/// Lazily-spawned, idle-reaped persistent worker isolate for heavy JSON and
/// base64 decoding without per-payload isolate spawn overhead.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'json.dart';

const int _opJsonBytes = 0;
const int _opJsonText = 1;
const int _opBase64 = 2;

/// Persistent background decoder isolate shared by large HTTP/WS JSON frames,
/// base64 attachments, and paged file windows.
///
/// Spawns lazily on first large payload, transfers binary buffers via
/// [TransferableTypedData], keeps the owning isolate exit-free while idle via
/// `RawReceivePort.keepIsolateAlive = false`, and shuts down automatically
/// after [idleTimeout] or immediately when the owning isolate exits.
final class DshDecoderWorker {
  DshDecoderWorker({
    this.idleTimeout = const Duration(seconds: 30),
    this.debugName = 'dsh-decoder-worker',
  });

  /// Process-isolate shared decoder worker for bulk HTTP JSON bodies and base64 blobs.
  static final DshDecoderWorker shared = DshDecoderWorker(debugName: 'dsh-decoder-worker');

  /// Dedicated low-latency decoder lane for live WebSocket mux frames so bulk
  /// HTTP or attachment base64 decodes never head-of-line block live traffic.
  static final DshDecoderWorker wsShared = DshDecoderWorker(debugName: 'dsh-ws-decoder-worker');

  /// Shuts down the shared decoder isolates if active.
  static Future<void> closeShared() async {
    await shared.close();
    await wsShared.close();
  }

  final Duration idleTimeout;
  final String debugName;

  Isolate? _isolate;
  SendPort? _sendPort;
  RawReceivePort? _receivePort;
  RawReceivePort? _exitPort;
  Completer<SendPort>? _readyCompleter;
  Future<SendPort>? _spawning;
  int _nextId = 1;
  int _generation = 0;
  final Map<int, Completer<Object?>> _pending = <int, Completer<Object?>>{};

  /// Whether a worker isolate is currently active or starting up.
  bool get isRunning => _sendPort != null || _spawning != null;

  /// Decodes UTF-8 JSON bytes on the worker isolate using zero-copy transfer.
  Future<Object?> decodeJsonBytes(Uint8List bytes) {
    final payload = TransferableTypedData.fromList(<TypedData>[bytes]);
    return _dispatch(_opJsonBytes, payload);
  }

  /// Decodes a JSON text string on the worker isolate.
  Future<Object?> decodeJsonText(String text) => _dispatch(_opJsonText, text);

  /// Decodes a base64 string on the worker isolate, transferring bytes back.
  Future<Uint8List> decodeBase64(String data) async {
    final result = await _dispatch(_opBase64, data);
    return (result! as TransferableTypedData).materialize().asUint8List();
  }

  Future<Object?> _dispatch(int op, Object? payload) {
    final existing = _sendPort;
    if (existing != null) {
      return _sendTask(existing, op, payload);
    }
    return _dispatchAsync(op, payload);
  }

  Future<Object?> _dispatchAsync(int op, Object? payload) async {
    final generation = _generation;
    final port = await _ensurePort();
    if (generation != _generation) {
      throw StateError('DshDecoderWorker was closed while starting');
    }
    return _sendTask(port, op, payload);
  }

  Future<Object?> _sendTask(SendPort port, int op, Object? payload) {
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _updateKeepAlive();
    port.send((id, op, payload));
    return completer.future;
  }

  void _updateKeepAlive() {
    final alive = _pending.isNotEmpty || _spawning != null;
    _receivePort?.keepIsolateAlive = alive;
    _exitPort?.keepIsolateAlive = alive;
  }

  Future<SendPort> _ensurePort() {
    final existing = _sendPort;
    if (existing != null) return Future<SendPort>.value(existing);
    final inflight = _spawning;
    if (inflight != null) return inflight;

    final generation = _generation;
    final future = _spawn(generation);
    _spawning = future;
    return future;
  }

  Future<SendPort> _spawn(int generation) async {
    final receivePort = RawReceivePort(null, 'dsh-decoder-reply');
    final exitPort = RawReceivePort(null, 'dsh-decoder-exit');
    final ready = Completer<SendPort>();
    // Prevent unhandled async errors if close() tears down before Isolate.spawn resolves.
    ready.future.ignore();
    _readyCompleter = ready;

    receivePort.handler = (Object? message) {
      if (generation != _generation) return;
      if (message == null) {
        // Two-way idle handshake: only tear down if no new task arrived while
        // the worker's idle notification was in flight.
        if (_pending.isEmpty && _spawning == null) {
          _teardown();
        }
        return;
      }
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is (int, bool, Object?)) {
        final (id, ok, value) = message;
        final completer = _pending.remove(id);
        if (completer != null && !completer.isCompleted) {
          if (ok) {
            completer.complete(value);
          } else if (value is String) {
            completer.completeError(FormatException(value));
          } else {
            completer.completeError(StateError('Worker decode failed: $value'));
          }
        }
        _updateKeepAlive();
      }
    };

    exitPort.handler = (Object? _) {
      if (generation != _generation) return;
      _teardown(error: StateError('DshDecoderWorker exited unexpectedly'));
    };

    final idleMs = idleTimeout.inMilliseconds > 0 ? idleTimeout.inMilliseconds : 1;
    final Isolate isolate;
    try {
      isolate = await Isolate.spawn<(SendPort, int)>(
        _workerMain,
        (receivePort.sendPort, idleMs),
        onExit: exitPort.sendPort,
        errorsAreFatal: true,
        debugName: debugName,
      );
    } catch (error, stackTrace) {
      receivePort.close();
      exitPort.close();
      if (generation == _generation) {
        _spawning = null;
        if (identical(_readyCompleter, ready)) _readyCompleter = null;
      }
      Error.throwWithStackTrace(error, stackTrace);
    }

    if (generation != _generation) {
      isolate.kill(priority: Isolate.immediate);
      receivePort.close();
      exitPort.close();
      throw StateError('DshDecoderWorker was closed while starting');
    }

    _isolate = isolate;
    _receivePort = receivePort;
    _exitPort = exitPort;

    try {
      final sendPort = await ready.future;
      if (generation != _generation) {
        sendPort.send(null);
        throw StateError('DshDecoderWorker was closed while starting');
      }
      // Guarantee immediate worker exit when the owning isolate terminates.
      Isolate.current.addOnExitListener(sendPort, response: null);
      _sendPort = sendPort;
      _spawning = null;
      if (identical(_readyCompleter, ready)) _readyCompleter = null;
      _updateKeepAlive();
      return sendPort;
    } catch (_) {
      if (generation == _generation) {
        _teardown(error: StateError('DshDecoderWorker failed to initialize'));
      }
      rethrow;
    }
  }

  /// Kills the underlying isolate immediately without calling [close] so tests
  /// can verify unexpected worker-exit handling and auto-respawn.
  void killWorkerForTest() {
    _isolate?.kill(priority: Isolate.immediate);
  }

  /// Shuts down the worker isolate immediately and releases its ports.
  Future<void> close() async {
    _teardown(error: StateError('DshDecoderWorker closed'));
  }

  void _teardown({Object? error}) {
    _generation++;

    final port = _sendPort;
    _sendPort = null;
    _spawning = null;

    final ready = _readyCompleter;
    _readyCompleter = null;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(error ?? StateError('DshDecoderWorker stopped'));
    }

    if (port != null) {
      Isolate.current.removeOnExitListener(port);
      try {
        port.send(null);
      } on Object {
        // Worker port already closed.
      }
    }

    final isolate = _isolate;
    _isolate = null;
    if (isolate != null) {
      isolate.kill(priority: Isolate.immediate);
    }

    _receivePort?.close();
    _receivePort = null;
    _exitPort?.close();
    _exitPort = null;

    if (_pending.isNotEmpty) {
      final failure = error ?? StateError('DshDecoderWorker stopped');
      final pending = _pending.values.toList(growable: false);
      _pending.clear();
      for (final completer in pending) {
        if (!completer.isCompleted) completer.completeError(failure);
      }
    }
  }
}

void _workerMain((SendPort, int) init) {
  final (reply, idleMs) = init;
  final inbox = ReceivePort();
  Timer? idleTimer;
  final idleDuration = Duration(milliseconds: idleMs);

  void armIdle() {
    idleTimer?.cancel();
    idleTimer = Timer(idleDuration, () => reply.send(null));
  }

  reply.send(inbox.sendPort);

  inbox.listen((Object? message) {
    if (message == null) {
      idleTimer?.cancel();
      inbox.close();
      return;
    }
    if (message is! (int, int, Object?)) return;
    idleTimer?.cancel();
    final (id, op, payload) = message;
    switch (op) {
      case _opJsonBytes:
        try {
          final bytes = (payload! as TransferableTypedData).materialize().asUint8List();
          reply.send((id, true, tryDecodeUtf8Json(bytes)));
        } on Object catch (error) {
          reply.send((id, false, error.toString()));
        }
      case _opJsonText:
        try {
          reply.send((id, true, tryDecodeJson(payload! as String)));
        } on Object catch (error) {
          reply.send((id, false, error.toString()));
        }
      case _opBase64:
        try {
          final bytes = base64Decode(payload! as String);
          reply.send((id, true, TransferableTypedData.fromList(<TypedData>[bytes])));
        } on FormatException catch (error) {
          reply.send((id, false, error.message));
        } on Object catch (error) {
          reply.send((id, false, error.toString()));
        }
    }
    armIdle();
  });
}
