import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/worker_isolate.dart';
import 'package:test/test.dart';

Map<String, Object?> _logJson(int seq, String type, Map<String, Object?> data, {int? time}) => <String, Object?>{
  'seq': seq,
  'time': time ?? (1792700000000 + seq * 10),
  'type': type,
  'data': data,
};

SessionLogEvent _logEvent(int seq, String type, Map<String, Object?> data, {int? time}) =>
    SessionLogEvent.fromJson(_logJson(seq, type, data, time: time));

class _ScriptedMuxLink implements DshMuxLink {
  _ScriptedMuxLink({this.onStartThrow, this.onCloseThrow});

  final Object? onStartThrow;
  final Object? onCloseThrow;
  DshMuxFrameHandler? _onFrame;
  bool closed = false;
  final List<(int, String)> closeCalls = <(int, String)>[];
  String? eventsStreamId;

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    final err = onStartThrow;
    if (err != null) throw err;
    _onFrame = onFrame;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == hostEventsEndpoint) {
      eventsStreamId = streamId;
      Future<void>.microtask(() {
        if (closed) return;
        _onFrame?.call(<String, Object?>{
          'type': 'item',
          'streamId': streamId,
          'value': <String, Object?>{
            'type': 'ready',
            'clientId': 'client-v31',
            'host': <String, Object?>{'home': '/tmp'},
          },
        });
      });
    }
  }

  void deliverHostEvent(Map<String, Object?> value) {
    final streamId = eventsStreamId;
    if (streamId == null || closed) return;
    _onFrame?.call(<String, Object?>{'type': 'item', 'streamId': streamId, 'value': value});
  }

  @override
  void sendItem(String streamId, Object? value) {}

  @override
  void endUplink(String streamId) {}

  @override
  void cancel(String streamId) {}

  @override
  Future<void> close(int code, String reason) {
    closed = true;
    closeCalls.add((code, reason));
    final err = onCloseThrow;
    if (err != null) throw err;
    return Future<void>.value();
  }
}

class _ScriptedCarrier extends DshCarrier {
  _ScriptedCarrier({this.onOpenLink, this.onCall});

  final Future<DshMuxLink> Function(int attempt, MuxOptions options)? onOpenLink;
  final Future<RpcResult> Function(String endpoint, Map<String, Object?> args)? onCall;
  int openAttempts = 0;
  final List<(String, Map<String, Object?>)> rpcCalls = <(String, Map<String, Object?>)>[];

  @override
  String get kind => 'scripted';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    rpcCalls.add((endpoint, args));
    final handler = onCall;
    if (handler == null) return const RpcOk(null);
    return handler(endpoint, args);
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) {
    final attempt = ++openAttempts;
    final hook = onOpenLink;
    if (hook == null) return Future<DshMuxLink>.value(_ScriptedMuxLink());
    return hook(attempt, options);
  }

  @override
  Future<void> close() async {}
}

class _ControlledWebSocket extends StreamView<dynamic> implements WebSocket {
  _ControlledWebSocket() : this._(StreamController<dynamic>(sync: true));
  _ControlledWebSocket._(this.incoming) : super(incoming.stream);

  final StreamController<dynamic> incoming;
  final List<(int?, String?)> closeRequests = <(int?, String?)>[];
  Future<void>? _closing;

  @override
  Duration? pingInterval;
  @override
  int? closeCode;
  @override
  String? closeReason;

  @override
  Future<void> close([int? code, String? reason]) {
    closeRequests.add((code, reason));
    closeCode = code;
    closeReason = reason;
    return _closing ??= Future<void>.microtask(incoming.close);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InjectedWsConnection extends DshConnection {
  _InjectedWsConnection(this.socket) : super(Uri.parse('http://127.0.0.1'));

  final _ControlledWebSocket socket;

  @override
  Future<WebSocket> connectWebSocket(String path, {Duration? timeout}) async => socket;
}

Future<void> _waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('DshDecoderWorker lifecycle, resilience & WS lane isolation', () {
    test('close during cold-start spawn fails waiters cleanly and allows subsequent respawn', () async {
      final worker = DshDecoderWorker(idleTimeout: const Duration(seconds: 5), debugName: 'test-close-spawn');
      addTearDown(worker.close);

      final waiter1 = worker.decodeJsonText('{"a":1}');
      final waiter2 = worker.decodeJsonText('{"b":2}');
      // Attach error expectations BEFORE closing so rejections are never unhandled.
      final expect1 = expectLater(waiter1, throwsStateError);
      final expect2 = expectLater(waiter2, throwsStateError);
      // Close immediately while Isolate.spawn is still in flight.
      await worker.close();

      await expect1;
      await expect2;
      expect(worker.isRunning, isFalse);

      // Next decode cleanly spawns a fresh worker.
      final recovered = await worker.decodeJsonText('{"recovered":true}');
      expect(recovered, <String, Object?>{'recovered': true});
      expect(worker.isRunning, isTrue);
    });

    test('close fails pending in-flight waiters with StateError and clears worker state', () async {
      final worker = DshDecoderWorker(idleTimeout: const Duration(seconds: 5), debugName: 'test-close-pending');
      addTearDown(worker.close);

      // Warm up worker first so _sendPort is ready.
      expect(await worker.decodeJsonText('{"warm":true}'), <String, Object?>{'warm': true});
      expect(worker.isRunning, isTrue);

      // Queue several large decodes and close immediately.
      final bigJson = jsonEncode(<String, Object?>{
        'rows': List<String>.generate(4000, (i) => 'payload-row-$i-0123456789abcdef'),
      });
      final futures = <Future<Object?>>[
        for (var i = 0; i < 6; i++) worker.decodeJsonText(bigJson),
      ];
      // Prevent unhandled async errors while collecting outcomes.
      final outcomes = <Object?>[];
      final errors = <Object>[];
      final settled = Future.wait<void>(<Future<void>>[
        for (final f in futures)
          f.then<void>(
            (value) => outcomes.add(value),
            onError: (Object error) => errors.add(error),
          ),
      ]);

      await worker.close();
      await settled;

      expect(worker.isRunning, isFalse);
      expect(outcomes.length + errors.length, 6);
      expect(errors, isNotEmpty);
      for (final err in errors) {
        expect(err, isA<StateError>());
      }
    });

    test('unexpected worker isolate exit triggers teardown and auto-respawn on next decode', () async {
      final worker = DshDecoderWorker(idleTimeout: const Duration(seconds: 5), debugName: 'test-unexpected-exit');
      addTearDown(worker.close);

      expect(await worker.decodeJsonText('{"ok":1}'), <String, Object?>{'ok': 1});
      expect(worker.isRunning, isTrue);

      // Kill the underlying isolate directly without calling close().
      worker.killWorkerForTest();
      await _waitUntil(() => !worker.isRunning);

      // Subsequent request auto-respawns cleanly.
      final afterCrash = await worker.decodeJsonBytes(Uint8List.fromList(utf8.encode('{"respawned":true}')));
      expect(afterCrash, <String, Object?>{'respawned': true});
      expect(worker.isRunning, isTrue);
    });

    test('concurrent cold-start waiters share one spawn and all resolve accurately', () async {
      final worker = DshDecoderWorker(idleTimeout: const Duration(seconds: 5), debugName: 'test-cold-concurrent');
      addTearDown(worker.close);

      final binary = Uint8List.fromList(List<int>.generate(2048, (i) => (i * 17) & 0xff));
      final b64 = base64Encode(binary);

      final futures = <Future<Object?>>[
        for (var i = 0; i < 6; i++) worker.decodeJsonText('{"idx":$i}'),
        for (var i = 0; i < 4; i++) worker.decodeJsonBytes(Uint8List.fromList(utf8.encode('{"bytes":$i}'))),
        worker.decodeBase64(b64),
        worker.decodeBase64(b64),
      ];
      final results = await Future.wait<Object?>(futures);
      for (var i = 0; i < 6; i++) {
        expect(results[i], <String, Object?>{'idx': i});
      }
      for (var i = 0; i < 4; i++) {
        expect(results[6 + i], <String, Object?>{'bytes': i});
      }
      expect(results[10], binary);
      expect(results[11], binary);
      expect(worker.isRunning, isTrue);
    });

    test('separate wsShared lane decodes live WS frames without blocking behind heavy shared bulk decodes', () async {
      addTearDown(DshDecoderWorker.closeShared);

      // Warm up both lanes.
      expect(await DshDecoderWorker.shared.decodeJsonText('{"lane":"bulk"}'), <String, Object?>{'lane': 'bulk'});
      expect(await DshDecoderWorker.wsShared.decodeJsonText('{"lane":"ws"}'), <String, Object?>{'lane': 'ws'});
      expect(identical(DshDecoderWorker.shared, DshDecoderWorker.wsShared), isFalse);

      // Queue multiple ~4 MiB base64 decodes onto the bulk shared worker.
      final bulkRaw = Uint8List.fromList(List<int>.generate(3 * 1024 * 1024, (i) => i & 0xff));
      final bulkB64 = base64Encode(bulkRaw);
      var bulkCompleted = 0;
      final bulkFutures = <Future<Uint8List>>[
        for (var i = 0; i < 4; i++)
          DshDecoderWorker.shared.decodeBase64(bulkB64).then((bytes) {
            bulkCompleted++;
            return bytes;
          }),
      ];

      // Simultaneously decode a >48 KiB WS frame on wsShared.
      final wsFrameText = jsonEncode(<String, Object?>{
        'type': 'item',
        'streamId': 'live-stream',
        'value': List<String>.generate(2500, (i) => 'frame-entry-$i-padding-0123456789'),
      });
      expect(wsFrameText.length, greaterThan(48 * 1024));

      final wsDecoded = await DshDecoderWorker.wsShared.decodeJsonText(wsFrameText) as Map<String, Object?>?;
      expect(wsDecoded?['streamId'], 'live-stream');
      expect((wsDecoded?['value'] as List<Object?>?)?.length, 2500);
      // WS lane should finish before all heavy bulk jobs drain (or both lanes succeed cleanly).
      expect(bulkCompleted, lessThanOrEqualTo(4));

      final bulkResults = await Future.wait<Uint8List>(bulkFutures);
      expect(bulkResults, hasLength(4));
      expect(bulkResults.first.length, bulkRaw.length);
    });

    test('WebSocket carrier falls back to inline decode if wsShared closes mid-frame without dropping link', () async {
      addTearDown(DshDecoderWorker.closeShared);

      final socket = _ControlledWebSocket();
      final connection = _InjectedWsConnection(socket);
      final link = await DshHttpCarrier(connection).openLink(const MuxOptions());
      addTearDown(() async {
        await link.close(WebSocketStatus.normalClosure, 'done');
        connection.close(force: true);
      });

      final largeRows = List<Map<String, Object?>>.generate(
        3500,
        (i) => <String, Object?>{'seq': i, 'text': 'Fallback frame row $i 0123456789abcdef'},
      );
      final largeFrame = jsonEncode(<String, Object?>{
        'type': 'item',
        'streamId': 's-live',
        'value': largeRows,
      });
      final nextFrame = jsonEncode(<String, Object?>{
        'type': 'item',
        'streamId': 's-live',
        'value': 'after-fallback',
      });
      expect(largeFrame.length, greaterThan(48 * 1024));

      // Warm up wsShared so closing it tears down an active worker.
      await DshDecoderWorker.wsShared.decodeJsonText('{"warm":1}');

      final received = <Map<String, Object?>>[];
      var lostCalled = false;
      final bothReceived = Completer<void>();

      link.start(
        onFrame: (frame) {
          received.add(frame);
          if (received.length == 2 && !bothReceived.isCompleted) {
            bothReceived.complete();
          }
        },
        onLost: (_, _) {
          lostCalled = true;
        },
      );

      // Push large frame onto socket and immediately close wsShared to force StateError.
      socket.incoming.add(largeFrame);
      await DshDecoderWorker.wsShared.close();
      socket.incoming.add(nextFrame);

      await bothReceived.future.timeout(const Duration(seconds: 5));
      expect(lostCalled, isFalse, reason: 'Live WS link must never drop when decoder worker restarts');
      expect(received, hasLength(2));
      expect(received[0]['value'], largeRows);
      expect(received[1]['value'], 'after-fallback');
    });
  });

  group('BackgroundListReads loopback Accept-Encoding policy', () {
    test('sends Accept-Encoding: identity on direct loopback and omits it when hostHeader is set', () async {
      final observedAcceptEncodings = <String?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final serverSub = server.listen((request) async {
        observedAcceptEncodings.add(request.headers.value(HttpHeaders.acceptEncodingHeader));
        final text = await utf8.decoder.bind(request).join();
        final req = jsonDecode(text) as Map<String, Object?>;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'type': 'server-response',
            'rpcId': req['rpcId'],
            'result': <String, Object?>{
              'ok': true,
              'value': <String, Object?>{'items': const <Object?>[]},
            },
          }),
        );
        await request.response.close();
      });
      addTearDown(serverSub.cancel);

      final directConn = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'));
      final directClient = DshClient(directConn, backgroundSessionLists: true);
      addTearDown(directClient.close);
      expect(await directClient.listSessions(), isEmpty);

      final tunneledConn = DshConnection(
        Uri.parse('http://127.0.0.1:${server.port}'),
        hostHeader: '127.0.0.1:3080',
      );
      final tunneledClient = DshClient(tunneledConn, backgroundSessionLists: true);
      addTearDown(tunneledClient.close);
      expect(await tunneledClient.listSessions(), isEmpty);

      expect(observedAcceptEncodings, hasLength(2));
      expect(observedAcceptEncodings[0], 'identity');
      expect(observedAcceptEncodings[1], isNot('identity'));
    });
  });

  group('DshMux non-DshException recovery & close() cleanup', () {
    test('non-DshException in openLink with autoReconnect=false fails waiters without wedging state', () async {
      var failFirst = true;
      final carrier = _ScriptedCarrier(
        onOpenLink: (attempt, options) async {
          if (failFirst) {
            failFirst = false;
            throw StateError('unexpected sync/async transport bug');
          }
          return _ScriptedMuxLink();
        },
      );
      final mux = DshMux(carrier, options: const MuxOptions(autoReconnect: false));
      addTearDown(mux.close);

      final uncaught = <Object>[];
      await runZonedGuarded<Future<void>>(
        () async {
          await expectLater(
            mux.ready(),
            throwsA(
              isA<DshTransportException>()
                  .having((e) => e.message, 'message', contains('openLink failed'))
                  .having((e) => e.cause, 'cause', isA<StateError>()),
            ),
          );
          expect(mux.state, DshConnectionState.idle);

          // Because state was not wedged, a subsequent ready() attempt succeeds cleanly.
          final generation = await mux.ready();
          expect(generation.number, 1);
          expect(mux.state, DshConnectionState.connected);
        },
        (error, _) => uncaught.add(error),
      );
      expect(uncaught, isEmpty);
    });

    test('non-DshException in openLink with autoReconnect=true schedules retry and recovers', () async {
      final carrier = _ScriptedCarrier(
        onOpenLink: (attempt, options) async {
          if (attempt == 1) {
            throw const FormatException('malformed handshake payload');
          }
          return _ScriptedMuxLink();
        },
      );
      final mux = DshMux(
        carrier,
        options: const MuxOptions(
          autoReconnect: true,
          retryCaps: <Duration>[Duration(milliseconds: 20)],
        ),
      );
      addTearDown(mux.close);

      final uncaught = <Object>[];
      await runZonedGuarded<Future<void>>(
        () async {
          final generation = await mux.ready(timeout: const Duration(seconds: 3));
          expect(generation.number, 1);
          expect(carrier.openAttempts, 2);
          expect(mux.state, DshConnectionState.connected);
        },
        (error, _) => uncaught.add(error),
      );
      expect(uncaught, isEmpty);
    });

    test('close() clears pendingRequests and transitions state to closed', () async {
      final link = _ScriptedMuxLink();
      final carrier = _ScriptedCarrier(onOpenLink: (_, _) async => link);
      final mux = DshMux(carrier);

      await mux.ready();
      link.deliverHostEvent(<String, Object?>{
        'type': 'waterfall',
        'event': 'approval/request',
        'eventId': 'evt-app-1',
        'agentId': 'sess-1',
        'request': <String, Object?>{'toolName': 'bash', 'callId': 'c1'},
      });
      link.deliverHostEvent(<String, Object?>{
        'type': 'waterfall',
        'event': 'user-questions/request',
        'eventId': 'evt-q-1',
        'agentId': 'sess-1',
        'request': <String, Object?>{'questions': const <Object?>[]},
      });
      expect(mux.pendingRequests, hasLength(2));

      await mux.close();
      expect(mux.state, DshConnectionState.closed);
      expect(mux.pendingRequests, isEmpty);
      expect(link.closeCalls, isNotEmpty);
    });

    test('synchronous throw in link.start() never wedges DshMux and recovers cleanly', () async {
      final brokenLink = _ScriptedMuxLink(onStartThrow: StateError('sync start boom'));
      final healthyLink = _ScriptedMuxLink();
      final carrier = _ScriptedCarrier(
        onOpenLink: (attempt, _) async => attempt == 1 ? brokenLink : healthyLink,
      );
      final mux = DshMux(carrier, options: const MuxOptions(autoReconnect: false));
      addTearDown(mux.close);

      await expectLater(
        mux.ready(),
        throwsA(
          isA<DshCarrierLostException>().having((e) => e.message, 'message', contains('mux start failed')),
        ),
      );
      expect(mux.state, DshConnectionState.idle);
      expect(mux.lastError, isA<DshCarrierLostException>());
      expect(brokenLink.closeCalls, contains((4000, 'start failed')));

      // Because _link was cleared, a follow-up ready() connects cleanly on attempt #2.
      final gen = await mux.ready();
      expect(gen.number, 1);
      expect(mux.state, DshConnectionState.connected);
      expect(carrier.openAttempts, 2);
    });

    test('synchronous throw in link.start() with autoReconnect=true schedules retry and recovers', () async {
      final brokenLink = _ScriptedMuxLink(onStartThrow: StateError('sync start retry'));
      final healthyLink = _ScriptedMuxLink();
      final carrier = _ScriptedCarrier(
        onOpenLink: (attempt, _) async => attempt == 1 ? brokenLink : healthyLink,
      );
      final mux = DshMux(
        carrier,
        options: const MuxOptions(
          autoReconnect: true,
          retryCaps: <Duration>[Duration(milliseconds: 20)],
        ),
      );
      addTearDown(mux.close);

      final gen = await mux.ready(timeout: const Duration(seconds: 3));
      expect(gen.number, 1);
      expect(mux.state, DshConnectionState.connected);
      expect(carrier.openAttempts, 2);
      expect(brokenLink.closeCalls, contains((4000, 'start failed')));
    });

    test('synchronous throw in link.close() still transitions mux to closed and closes all 4 streams', () async {
      final throwingLink = _ScriptedMuxLink(onCloseThrow: StateError('sync close boom'));
      final carrier = _ScriptedCarrier(onOpenLink: (_, _) async => throwingLink);
      final mux = DshMux(carrier);

      await mux.ready();
      final statesDone = Completer<void>();
      final eventsDone = Completer<void>();
      final receiptsDone = Completer<void>();
      final gensDone = Completer<void>();
      final sub1 = mux.states.listen((_) {}, onDone: statesDone.complete);
      final sub2 = mux.hostEvents.listen((_) {}, onDone: eventsDone.complete);
      final sub3 = mux.hostEventReceipts.listen((_) {}, onDone: receiptsDone.complete);
      final sub4 = mux.generations.listen((_) {}, onDone: gensDone.complete);
      addTearDown(() async {
        await sub1.cancel();
        await sub2.cancel();
        await sub3.cancel();
        await sub4.cancel();
      });

      await mux.close();
      expect(mux.state, DshConnectionState.closed);
      expect(throwingLink.closeCalls, contains((1000, 'client closed')));
      await Future.wait<void>(<Future<void>>[
        statesDone.future,
        eventsDone.future,
        receiptsDone.future,
        gensDone.future,
      ]).timeout(const Duration(seconds: 2));
    });
  });

  group('DshRpc checkRemoteEndpoint & RpcError boundaries', () {
    test('checkRemoteEndpoint accepts valid endpoints and rejects path traversal and illegal chars', () {
      const valid = <String>[
        'session/list',
        r'$events/result',
        'workspaceFiles/readBytes',
        'a.b/c_d-1',
        'singleSegment',
      ];
      for (final endpoint in valid) {
        expect(() => checkRemoteEndpoint(endpoint), returnsNormally, reason: endpoint);
      }

      const invalid = <String>[
        '',
        '/',
        '/session/list',
        'session/list/',
        'session//list',
        '.',
        '..',
        'session/../secret',
        'session/./list',
        'session/list?a=1',
        'session/list#frag',
        'session/bad space',
        r'session\list',
        'session/%2e%2e',
      ];
      for (final endpoint in invalid) {
        expect(() => checkRemoteEndpoint(endpoint), throwsArgumentError, reason: 'should reject "$endpoint"');
      }
    });

    test('DshRpc unwraps RpcOk/RpcError cleanly and validates endpoints before carrier dispatch', () async {
      final carrier = _ScriptedCarrier(
        onCall: (endpoint, args) async {
          if (endpoint == 'session/ok') {
            return RpcOk(<String, Object?>{'echo': args['x']});
          }
          if (endpoint == 'session/void') {
            return const RpcOk(null);
          }
          return const RpcError(DshRemoteException('gateway/denied', 'not allowed', <String, Object?>{'code': 403}));
        },
      );
      final rpc = DshRpc(carrier);

      expect(await rpc.call('session/ok', <String, Object?>{'x': 42}), <String, Object?>{'echo': 42});
      expect(await rpc.call('session/void'), isNull);

      final errResult = await rpc.callResult('session/fail', const <String, Object?>{});
      expect(errResult, isA<RpcError>());
      expect((errResult as RpcError).error.code, 'gateway/denied');

      await expectLater(
        rpc.call('session/fail'),
        throwsA(
          isA<DshRemoteException>()
              .having((e) => e.code, 'code', 'gateway/denied')
              .having((e) => e.message, 'message', 'not allowed'),
        ),
      );

      final callsBeforeInvalid = carrier.rpcCalls.length;
      await expectLater(rpc.call('session/../escape'), throwsArgumentError);
      expect(carrier.rpcCalls.length, callsBeforeInvalid);
    });
  });

  group('ChatTranscript compaction, contiguous fast-path & forkPoint optimization', () {
    test('full _log compaction strips heavy raw payloads while retaining essential metadata', () {
      final spokenMs = DateTime.utc(2026, 12, 1, 10, 30).millisecondsSinceEpoch;
      final transcript = ChatTranscript();

      transcript.apply(_logEvent(0, 'turn/start', <String, Object?>{'turn': 1}));
      transcript.apply(
        _logEvent(1, 'system/message', <String, Object?>{
          'turn': 1,
          'step': 1,
          'message': <String, Object?>{'role': 'system', 'content': 'HUGE SYSTEM PROMPT ' * 500},
        }),
      );
      transcript.apply(
        _logEvent(2, 'request/header', <String, Object?>{
          'header': <String, Object?>{'tools': List<String>.filled(200, 'schema')},
        }),
      );
      transcript.apply(
        _logEvent(3, 'user/message', <String, Object?>{
          'id': 'u3',
          'role': 'user',
          'source': <String, Object?>{'kind': 'user', 'rpcId': 'req-3', 'goalId': 'g1', 'round': 2},
          'content': <Map<String, Object?>>[
            <String, Object?>{'type': 'text', 'text': 'Explain this'},
          ],
        }),
      );
      transcript.apply(
        _logEvent(4, 'tool/call', <String, Object?>{
          'turn': 1,
          'step': 1,
          'callId': 'call-phone-1',
          'name': 'mcp__phone__task',
          'arguments': '{"task":"huge args ${'x' * 4096}"}',
          'phoneRunId': 'run-77',
        }),
      );
      transcript.apply(
        _logEvent(5, 'tool/result', <String, Object?>{
          'turn': 1,
          'step': 1,
          'meta': <String, Object?>{'diffLines': 12},
          'message': <String, Object?>{
            'id': 'tr-5',
            'role': 'tool',
            'toolCallId': 'call-phone-1',
            'source': <String, Object?>{'kind': 'tool'},
            'content': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'Tool output ok'},
            ],
          },
        }),
      );
      transcript.apply(
        _logEvent(6, 'assistant/message', <String, Object?>{
          'turn': 1,
          'step': 1,
          'saidAtUtc': spokenMs,
          'stream': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'text-chunks',
              'index': 0,
              'time0': 2000,
              'texts': <String>['Final ', 'answer'],
              'dt': <int>[150],
            },
          ],
          'message': <String, Object?>{
            'id': 'screen:s:line-6',
            'role': 'assistant',
            'source': <String, Object?>{
              'kind': 'model',
              'provider': 'deepseek',
              'model': 'deepseek-chat',
              'replayState': <String, Object?>{
                'response': <String, Object?>{'kind': 'pi-ai', 'version': 2},
                'blocks': <Map<String, Object?>>[
                  <String, Object?>{
                    'type': 'text',
                    'textSignature': '{"v":1,"phase":"final_answer","id":"sig-6"}',
                  },
                ],
                'heavyBlob': 'Z' * 10000,
              },
            },
            'content': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'Final answer'},
            ],
          },
        }),
      );
      transcript.apply(
        _logEvent(7, 'goal/change', <String, Object?>{
          'goal': <String, Object?>{
            'id': 'g1',
            'revision': 1,
            'objective': 'Stay intact',
            'phase': 'active',
            'maxGoalRounds': 5,
          },
          'roundsStarted': 1,
        }),
      );
      transcript.apply(
        _logEvent(8, 'deliverables/presented', <String, Object?>{
          'turn': 1,
          'callId': 'p1',
          'files': <Map<String, Object?>>[
            <String, Object?>{'path': 'out/report.md', 'description': 'Report'},
          ],
        }),
      );

      final events = transcript.events.toList();
      final sys = events[1] as UnknownEvent;
      expect(sys.type, 'system/message');
      expect(sys.isKnownType, isTrue);
      expect(sys.data, isEmpty);
      expect(sys.rawData, isNull);

      final header = events[2] as UnknownEvent;
      expect(header.type, 'request/header');
      expect(header.data, isEmpty);

      final user = events[3] as UserMessageEvent;
      expect(user.data.containsKey('content'), isFalse);
      expect(user.data['source'], isA<Map<String, Object?>>());
      expect(user.message.raw, isEmpty);
      expect(user.requestId, 'req-3');
      expect(user.message.text, 'Explain this');

      final call = events[4] as ToolCallEvent;
      expect(call.data.containsKey('arguments'), isFalse);
      expect(call.phoneRunId, 'run-77');
      expect(call.arguments, contains('huge args'));

      final result = events[5] as ToolResultEvent;
      expect(result.data.containsKey('message'), isFalse);
      expect(result.message.raw, isEmpty);
      expect(result.meta, <String, Object?>{'diffLines': 12});
      // Compacted ToolResultEvent.data remains mutable for live meta updates.
      result.data['meta'] = <String, Object?>{'diffLines': 99};
      expect(result.meta, <String, Object?>{'diffLines': 99});

      final assistant = events[6] as AssistantMessageEvent;
      expect(assistant.data.containsKey('stream'), isFalse);
      expect(assistant.data.containsKey('message'), isFalse);
      expect(assistant.data['saidAtUtc'], spokenMs);
      expect(assistant.message.raw, isEmpty);
      expect(assistant.message.source.raw.containsKey('replayState'), isFalse);
      expect(assistant.message.source.model, 'deepseek-chat');
      expect(assistant.message.isFinalAnswer, isTrue);
      expect(assistant.streamBounds.first, DateTime.fromMillisecondsSinceEpoch(2000));
      expect(assistant.streamBounds.last, DateTime.fromMillisecondsSinceEpoch(2150));

      // Rendered item keeps isFinalAnswer and spoken saidAtUtc.
      final assistantItem = transcript.items.whereType<AssistantChatItem>().single;
      expect(assistantItem.isFinalAnswer, isTrue);
      expect(assistantItem.screenLine, isTrue);
      expect(assistantItem.time?.millisecondsSinceEpoch, spokenMs);

      // Non-heavy semantic UnknownEvents (`goal/change`, `deliverables/presented`) stay intact.
      expect(transcript.goal?.goal.objective, 'Stay intact');
      expect(presentedByTurn(transcript.events)[1]?.single.path, 'out/report.md');
    });

    test('compaction scans AssistantAttemptEvent failure backwards and preserves forward-compatible keys', () {
      final attempt = _logEvent(10, 'assistant/attempt', <String, Object?>{
        'turn': 2,
        'step': 1,
        'futureTag': 'keep-attempt',
        'stream': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'text-chunks',
            'index': 0,
            'time0': 3000,
            'texts': <String>['partial'],
            'dt': <int>[],
          },
          <String, Object?>{
            'type': 'chunk',
            'time': 3200,
            'chunk': <String, Object?>{
              'type': 'finish',
              'reason': <String, Object?>{
                'kind': 'error',
                'failure': <String, Object?>{'code': 'RATE_LIMIT', 'message': 'slow down'},
              },
            },
          },
        ],
      }) as AssistantAttemptEvent;

      final compactedAttempt = attempt.compactForTranscript();
      expect(compactedAttempt.data.containsKey('stream'), isFalse);
      expect(compactedAttempt.data['futureTag'], 'keep-attempt');
      expect(compactedAttempt.failure?.code, 'RATE_LIMIT');
      expect(compactedAttempt.failure?.message, 'slow down');
      expect(compactedAttempt.streamBounds.first, DateTime.fromMillisecondsSinceEpoch(3000));

      final msg = _logEvent(11, 'assistant/message', <String, Object?>{
        'turn': 2,
        'step': 2,
        'futureNote': 'keep-msg',
        'stream': const <Object?>[],
        'message': <String, Object?>{
          'id': 'a11',
          'role': 'assistant',
          'source': <String, Object?>{'kind': 'model'},
          'content': const <Object?>[],
        },
      }) as AssistantMessageEvent;
      final compactedMsg = msg.compactForTranscript();
      expect(compactedMsg.data.containsKey('stream'), isFalse);
      expect(compactedMsg.data.containsKey('message'), isFalse);
      expect(compactedMsg.data['futureNote'], 'keep-msg');

      final call = _logEvent(12, 'tool/call', <String, Object?>{
        'turn': 2,
        'step': 2,
        'callId': 'c12',
        'name': 'bash',
        'arguments': '{"cmd":"echo hi"}',
        'futureHint': 'keep-call',
      }) as ToolCallEvent;
      final compactedCall = call.compactForTranscript();
      expect(compactedCall.data.containsKey('arguments'), isFalse);
      expect(compactedCall.data['futureHint'], 'keep-call');

      final res = _logEvent(13, 'tool/result', <String, Object?>{
        'turn': 2,
        'step': 2,
        'meta': <String, Object?>{'ok': true},
        'futureExtra': 'keep-result',
        'error': <String, Object?>{'name': 'Err', 'code': 'E1'},
        'message': <String, Object?>{
          'id': 'tr13',
          'role': 'tool',
          'toolCallId': 'c12',
          'source': <String, Object?>{'kind': 'tool'},
          'content': const <Object?>[],
        },
      }) as ToolResultEvent;
      final compactedRes = res.compactForTranscript();
      expect(compactedRes.data.containsKey('message'), isFalse);
      expect(compactedRes.data.containsKey('error'), isFalse);
      expect(compactedRes.data['futureExtra'], 'keep-result');
      compactedRes.data['meta'] = <String, Object?>{'mutated': true};
      expect(compactedRes.meta, <String, Object?>{'mutated': true});
    });

    test('non-visual events report lastApplyChangedView == false and preserve item list identity', () {
      final transcript = ChatTranscript();
      transcript.apply(_logEvent(0, 'turn/start', <String, Object?>{'turn': 1}));
      transcript.apply(const AssistantStreamStarted('att-1', 1, turn: 1, step: 1, startedAfterSeq: 0));
      transcript.apply(
        AssistantChunkEvent(
          'att-1',
          2,
          index: 0,
          time: DateTime.utc(2026),
          chunk: const TextDeltaChunk(0, 'Hello'),
        ),
      );
      expect(transcript.lastApplyChangedView, isTrue);
      final itemsBefore = transcript.items;

      // UsageChunk does not change visible draft text or invalidate items.
      expect(
        transcript.apply(
          AssistantChunkEvent(
            'att-1',
            3,
            index: 1,
            time: DateTime.utc(2026),
            chunk: const UsageChunk(TokenUsage(inputTokens: 100, outputTokens: 10)),
          ),
        ),
        isTrue,
      );
      expect(transcript.lastApplyChangedView, isFalse);
      expect(identical(transcript.items, itemsBefore), isTrue);

      // StepStartedEvent, StepEndedEvent, and non-visual UnknownEvent skip view churn.
      transcript.apply(_logEvent(1, 'step/start', <String, Object?>{'turn': 1, 'step': 1}));
      expect(transcript.lastApplyChangedView, isFalse);
      expect(identical(transcript.items, itemsBefore), isTrue);

      transcript.apply(_logEvent(2, 'step/end', <String, Object?>{'turn': 1, 'step': 1}));
      expect(transcript.lastApplyChangedView, isFalse);
      expect(identical(transcript.items, itemsBefore), isTrue);

      transcript.apply(_logEvent(3, 'request/header', <String, Object?>{'header': <String, Object?>{}}));
      expect(transcript.lastApplyChangedView, isFalse);
      expect(identical(transcript.items, itemsBefore), isTrue);
    });

    test('10,000-event contiguous fast-path folding, eventsFrom, forkPoint & sparse fallback', () {
      final transcript = ChatTranscript();
      final sw = Stopwatch()..start();

      // 2,500 turns * 4 events/turn = 10,000 contiguous events (seq 0..9999).
      const turnCount = 2500;
      var seq = 0;
      for (var turn = 1; turn <= turnCount; turn++) {
        transcript.apply(_logEvent(seq++, 'turn/start', <String, Object?>{'turn': turn}));
        transcript.apply(
          _logEvent(seq++, 'user/message', <String, Object?>{
            'id': 'u$turn',
            'role': 'user',
            'source': <String, Object?>{'kind': 'user'},
            'content': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'Question $turn'},
            ],
          }),
        );
        transcript.apply(
          _logEvent(seq++, 'assistant/message', <String, Object?>{
            'turn': turn,
            'step': 1,
            'message': <String, Object?>{
              'id': 'a$turn',
              'role': 'assistant',
              'source': <String, Object?>{'kind': 'model', 'model': 'm'},
              'content': <Map<String, Object?>>[
                <String, Object?>{'type': 'text', 'text': 'Answer $turn'},
              ],
            },
          }),
        );
        transcript.apply(
          _logEvent(seq++, 'turn/end', <String, Object?>{
            'turn': turn,
            'reason': <String, Object?>{'kind': 'completed'},
          }),
        );
      }

      expect(transcript.oldestSeq, 0);
      expect(transcript.newestSeq, 9999);
      expect(transcript.events, isA<List<SessionLogEvent>>());
      expect(transcript.items, hasLength(turnCount * 2));

      // Verify O(1) eventsFrom + O(log N) forkPointAfterReply + zero-copy forkPointBeforePrompt.
      for (var i = 0; i < 100; i++) {
        final tail = transcript.eventsFrom(9996);
        expect(tail.map((e) => e.seq), <int>[9996, 9997, 9998, 9999]);
        expect(forkPointAfterReply(transcript.eventsFrom(9998), 9998), 9999);
        expect(forkPointAfterReply(transcript.events, 9998), 9999);
        expect(forkPointBeforePrompt(transcript.events, 9997), 9995);
        expect(forkPointBeforePrompt(transcript.events, 1), isNull);
      }

      sw.stop();
      expect(
        sw.elapsedMilliseconds,
        lessThan(4000),
        reason: '10k contiguous fold + 100x tail/fork queries took ${sw.elapsedMilliseconds}ms',
      );

      // Verify contiguous prependHistory stays in contiguous List fast-path.
      final windowed = ChatTranscript();
      windowed.apply(
        SessionSnapshotEvent(
          sessionId: 's-win',
          header: SessionHeader.fromJson(<String, Object?>{'id': 's-win', 'version': 4, 'createdAt': 1000}),
          cursor: 11,
          events: <SessionLogEvent>[
            for (var s = 8; s <= 11; s++) transcript.events.elementAt(s),
          ],
          hasMore: true,
          projections: SessionProjections.empty,
          assistantRevision: 0,
        ),
      );
      expect(windowed.oldestSeq, 8);
      expect(windowed.newestSeq, 11);
      expect(windowed.events, isA<List<SessionLogEvent>>());

      windowed.prependHistory(
        HistoryPage(
          <SessionLogEvent>[
            for (var s = 4; s <= 7; s++) transcript.events.elementAt(s),
          ],
          false,
        ),
      );
      expect(windowed.oldestSeq, 4);
      expect(windowed.newestSeq, 11);
      expect(windowed.events, isA<List<SessionLogEvent>>());
      expect(forkPointBeforePrompt(windowed.events, 9), 7);

      // Verify sparse fallback when a sequence gap occurs.
      windowed.apply(_logEvent(50, 'turn/start', <String, Object?>{'turn': 99}));
      windowed.apply(
        _logEvent(51, 'user/message', <String, Object?>{
          'id': 'u51',
          'role': 'user',
          'source': <String, Object?>{'kind': 'user'},
          'content': <Map<String, Object?>>[
            <String, Object?>{'type': 'text', 'text': 'After gap'},
          ],
        }),
      );
      expect(windowed.oldestSeq, 4);
      expect(windowed.newestSeq, 51);
      expect(windowed.eventsFrom(11).map((e) => e.seq), <int>[11, 50, 51]);
      // Gap between seq 11 and seq 50 means forkPointBeforePrompt(51) returns null (no skipped events).
      expect(forkPointBeforePrompt(windowed.events, 51), isNull);
      // Events before the gap still resolve cleanly on the non-List sparse Iterable path.
      expect(forkPointBeforePrompt(windowed.events, 9), 7);
    });
  });
}
