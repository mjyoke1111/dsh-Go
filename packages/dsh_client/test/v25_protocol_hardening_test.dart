import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/background_session_read.dart';
import 'package:dsh_client/src/binary_response.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

class _RecordingHeaders implements HttpHeaders {
  @override
  String? host;

  @override
  int? port;

  @override
  ContentType? contentType;

  final Map<String, Object> values = <String, Object>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = value;
  }

  @override
  List<String>? operator [](String name) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResponse extends StreamView<List<int>> implements HttpClientResponse {
  _FakeResponse() : super(Stream<List<int>>.fromIterable(const <List<int>>[<int>[]]));

  @override
  final int statusCode = 200;

  @override
  final HttpHeaders headers = _RecordingHeaders();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingRequest implements HttpClientRequest {
  _RecordingRequest({this.hangClose = false});

  final bool hangClose;
  final Completer<HttpClientResponse> closeCompleter = Completer<HttpClientResponse>();
  final Completer<HttpClientResponse> doneCompleter = Completer<HttpClientResponse>();
  bool aborted = false;
  Object? abortReason;

  @override
  final _RecordingHeaders headers = _RecordingHeaders();

  @override
  bool followRedirects = true;

  @override
  int contentLength = 0;

  @override
  void add(List<int> data) {}

  @override
  Future<HttpClientResponse> get done => doneCompleter.future;

  @override
  Future<HttpClientResponse> close() {
    if (hangClose) return closeCompleter.future;
    final response = _FakeResponse();
    if (!doneCompleter.isCompleted) doneCompleter.complete(response);
    return Future<HttpClientResponse>.value(response);
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    aborted = true;
    abortReason = exception;
    final failure = exception ?? const HttpException('request aborted');
    if (!doneCompleter.isCompleted) doneCompleter.completeError(failure, stackTrace);
    if (!closeCompleter.isCompleted) closeCompleter.completeError(failure, stackTrace);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingHttpClient implements HttpClient {
  _RecordingHttpClient({this.hangClose = false});

  final bool hangClose;
  final List<_RecordingRequest> requests = <_RecordingRequest>[];
  final Completer<void> closeEntered = Completer<void>();

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = _RecordingRequest(hangClose: hangClose);
    requests.add(request);
    if (hangClose && !closeEntered.isCompleted) {
      scheduleMicrotask(() {
        if (!closeEntered.isCompleted) closeEntered.complete();
      });
    }
    return request;
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ThrowingWebSocket extends StreamView<dynamic> implements WebSocket {
  _ThrowingWebSocket() : this._(StreamController<dynamic>(sync: true));
  _ThrowingWebSocket._(this.incoming) : super(incoming.stream);

  final StreamController<dynamic> incoming;
  final List<String> sent = <String>[];
  Object? throwOnAdd;
  bool Function(Map<String, Object?> frame)? shouldThrowOnFrame;
  bool closeCalled = false;

  @override
  Duration? pingInterval;

  @override
  int? closeCode;

  @override
  String? closeReason;

  @override
  void add(Object? data) {
    final text = data! as String;
    final decoded = jsonDecode(text) as Map<String, Object?>;
    final predicate = shouldThrowOnFrame;
    if (throwOnAdd != null && (predicate == null || predicate(decoded))) {
      throw throwOnAdd!;
    }
    sent.add(text);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closeCalled = true;
    closeCode = code;
    closeReason = reason;
    if (!incoming.isClosed) await incoming.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InjectedWsConnection extends DshConnection {
  _InjectedWsConnection(this.sockets) : super(Uri.parse('http://127.0.0.1:3080'));

  final List<_ThrowingWebSocket> sockets;
  int _index = 0;

  @override
  Future<WebSocket> connectWebSocket(String path, {Duration? timeout}) async {
    expect(path, remoteMuxPath);
    return sockets[_index++];
  }
}

class _ScriptedCarrier extends DshCarrier {
  _ScriptedCarrier({this.version});

  String? version;
  final List<_ScriptedLink> links = <_ScriptedLink>[];
  final List<(String, String, Map<String, Object?>)> opened = <(String, String, Map<String, Object?>)>[];
  bool autoReady = true;
  void Function(_ScriptedLink link, String streamId, String endpoint, Map<String, Object?> payload)? onOpen;

  @override
  String get kind => 'scripted';

  @override
  String? get hostVersion => version;

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async => const RpcOk(null);

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    final link = _ScriptedLink(this);
    links.add(link);
    return link;
  }

  @override
  Future<void> close() async {}
}

class _ScriptedLink implements DshMuxLink {
  _ScriptedLink(this.carrier);

  final _ScriptedCarrier carrier;
  late DshMuxFrameHandler onFrame;
  late DshMuxLossHandler onLost;
  String? eventsStreamId;
  bool closed = false;
  int? closeCode;
  final List<String> cancelled = <String>[];

  void sendReady({String clientId = 'c-1'}) {
    onFrame(<String, Object?>{
      'type': 'item',
      'streamId': eventsStreamId!,
      'value': <String, Object?>{
        'type': 'ready',
        'clientId': clientId,
        'host': <String, Object?>{'home': '/h'},
      },
    });
  }

  void sendItemFrame(String streamId, Object? value) {
    onFrame(<String, Object?>{'type': 'item', 'streamId': streamId, 'value': value});
  }

  void lose([String message = 'link lost']) {
    onLost(DshCarrierLostException(message), null);
  }

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    this.onFrame = onFrame;
    this.onLost = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == hostEventsEndpoint) {
      eventsStreamId = streamId;
      if (carrier.autoReady) {
        scheduleMicrotask(() => sendReady(clientId: 'c-${carrier.links.length}'));
      }
      return;
    }
    carrier.opened.add((streamId, endpoint, payload));
    carrier.onOpen?.call(this, streamId, endpoint, payload);
  }

  @override
  void sendItem(String streamId, Object? value) {}

  @override
  void endUplink(String streamId) {}

  @override
  void cancel(String streamId) => cancelled.add(streamId);

  @override
  Future<void> close(int code, String reason) async {
    closed = true;
    closeCode = code;
  }
}

class _HeldHistoryClient extends DshClient {
  _HeldHistoryClient(super.carrier) : super.withCarrier(muxOptions: const MuxOptions(autoReconnect: false));

  final List<Completer<HistoryPage>> historyReplies = <Completer<HistoryPage>>[];

  @override
  Future<HistoryPage> history(
    String sessionId, {
    required int throughSeq,
    int? beforeSeq,
    int? maxMessages,
    TurnWindow? turnWindow,
  }) {
    final completer = Completer<HistoryPage>();
    historyReplies.add(completer);
    return completer.future;
  }
}

Future<List<Object>> _captureUnhandled(Future<void> Function() body) async {
  final unhandled = <Object>[];
  final done = Completer<void>();
  (Object, StackTrace)? bodyError;
  unawaited(
    runZonedGuarded(
      () async {
        try {
          await body();
        } catch (error, stack) {
          bodyError = (error, stack);
        } finally {
          done.complete();
        }
      },
      (error, _) => unhandled.add(error),
    ),
  );
  await done.future;
  if (bodyError case final failure?) Error.throwWithStackTrace(failure.$1, failure.$2);
  return unhandled;
}

Future<void> _eventually(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition timed out');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> _pumpFakeAsync(FakeAsync clock) async {
  for (var i = 0; i < 16; i++) {
    clock.flushMicrotasks();
    clock.elapse(Duration.zero);
    await Future<void>.value();
  }
  clock.flushMicrotasks();
}

void main() {
  group('P0 Host header port defaults (connection & background_session_read)', () {
    test('loopback HTTP sends bare Host without :80 and preserves explicit ports', () async {
      final observedHosts = <String?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        observedHosts.add(request.headers.value(HttpHeaders.hostHeader));
        if (request.uri.path == '/api/session/list') {
          final raw = await utf8.decoder.bind(request).join();
          final body = jsonDecode(raw) as Map<String, Object?>;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode(<String, Object?>{
              'type': 'server-response',
              'rpcId': body['rpcId'],
              'result': <String, Object?>{
                'ok': true,
                'value': <String, Object?>{'items': <Object?>[]},
              },
            }),
          );
          await request.response.close();
          return;
        }
        request.response.statusCode = 200;
        request.response.write('ok');
        await request.response.close();
      });

      final bareHttp = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'), hostHeader: 'example.com');
      addTearDown(() => bareHttp.close(force: true));
      expect((await bareHttp.get('/ping')).statusCode, 200);
      expect((await bareHttp.getBounded('/bounded', maxBytes: 1024)).statusCode, 200);

      final explicitPort = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'), hostHeader: 'example.com:8443');
      addTearDown(() => explicitPort.close(force: true));
      expect((await explicitPort.get('/explicit')).statusCode, 200);

      final bgClient = DshClient(
        DshConnection(Uri.parse('http://127.0.0.1:${server.port}'), hostHeader: 'bg.example.com'),
        backgroundSessionLists: true,
      );
      addTearDown(bgClient.close);
      expect(await bgClient.listSessions(), isEmpty);

      expect(observedHosts, <String?>['example.com', 'example.com', 'example.com:8443', 'bg.example.com']);
    });

    test('https baseUri defaults Host port to 443 (never 80) and preserves explicit ports', () async {
      final httpClient = _RecordingHttpClient();
      final httpsDefault = DshConnection(
        Uri.parse('https://127.0.0.1:8443'),
        hostHeader: 'example.com',
        httpClient: httpClient,
      );
      addTearDown(httpsDefault.close);
      await httpsDefault.get('/check');

      final httpsExplicit = DshConnection(
        Uri.parse('https://127.0.0.1:8443'),
        hostHeader: 'example.com:9443',
        httpClient: httpClient,
      );
      addTearDown(httpsExplicit.close);
      await httpsExplicit.get('/explicit');

      final httpsPort80 = DshConnection(
        Uri.parse('https://127.0.0.1:8443'),
        hostHeader: 'example.com:80',
        httpClient: httpClient,
      );
      addTearDown(httpsPort80.close);
      await httpsPort80.get('/explicit80');

      expect(httpClient.requests, hasLength(3));
      expect(httpClient.requests[0].headers.host, 'example.com');
      expect(httpClient.requests[0].headers.port, 443);
      expect(httpClient.requests[1].headers.host, 'example.com');
      expect(httpClient.requests[1].headers.port, 9443);
      expect(httpClient.requests[2].headers.host, 'example.com');
      expect(httpClient.requests[2].headers.port, 80);
    });

    test('applyHostHeader handles https, http, case-insensitive scheme, explicit ports, and invalid input', () {
      final h1 = _RecordingHeaders();
      applyHostHeader(h1, 'example.com', scheme: 'https');
      expect(h1.host, 'example.com');
      expect(h1.port, 443);

      final h2 = _RecordingHeaders();
      applyHostHeader(h2, 'example.com', scheme: 'HTTPS');
      expect(h2.host, 'example.com');
      expect(h2.port, 443);

      final h3 = _RecordingHeaders();
      applyHostHeader(h3, 'example.com:8443', scheme: 'https');
      expect(h3.host, 'example.com');
      expect(h3.port, 8443);

      final h4 = _RecordingHeaders();
      applyHostHeader(h4, 'example.com', scheme: 'http');
      expect(h4.host, 'example.com');
      expect(h4.port, 80);

      final h5 = _RecordingHeaders();
      applyHostHeader(h5, 'example.com:3080', scheme: 'http');
      expect(h5.host, 'example.com');
      expect(h5.port, 3080);

      final h6 = _RecordingHeaders();
      expect(() => applyHostHeader(h6, '', scheme: 'https'), throwsArgumentError);
    });
  });

  group('P1 binary_response multipart name anchoring', () {
    test('extracts name when filename precedes name and preserves normal parameter order', () {
      const boundary = 'v25-boundary';
      final raw = Uint8List.fromList(<int>[
        ...utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; filename="wrong.bin"; name="meta"\r\n\r\n'
          'meta-body\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="part1"; filename="ok.bin"\r\n\r\n'
          'part1-body\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; x-name="ignored"; NAME="part2"\r\n\r\n'
          'part2-body\r\n'
          '--$boundary--\r\n',
        ),
      ]);
      final fields = parseFormData(raw, boundary);
      expect(fields.keys, unorderedEquals(<String>['meta', 'part1', 'part2']));
      expect(utf8.decode(fields['meta']!), 'meta-body');
      expect(utf8.decode(fields['part1']!), 'part1-body');
      expect(utf8.decode(fields['part2']!), 'part2-body');
    });

    test('decodeBinaryResponse handles filename before name on both metadata and attachment parts', () {
      const boundary = 'v25-bin';
      final envelope = jsonEncode(<String, Object?>{
        'type': 'server-response',
        'rpcId': 'rpc-1',
        'result': <String, Object?>{
          'ok': true,
          'value': <String, Object?>{'bytes': null},
        },
        'attachments': <Object?>[
          <String, Object?>{
            'path': <Object?>['bytes'],
            'codec': 'bytes',
            'part': 'p0',
          },
        ],
      });
      final payload = Uint8List.fromList(<int>[
        ...utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; filename="wrong.json"; name="metadata"\r\n\r\n'
          '$envelope\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; filename="wrong.bin"; name="p0"\r\n\r\n',
        ),
        1,
        2,
        3,
        4,
        ...utf8.encode('\r\n--$boundary--\r\n'),
      ]);
      final decoded = decodeBinaryResponse(payload, boundary);
      final result = decoded['result']! as Map<String, Object?>;
      final value = result['value']! as Map<String, Object?>;
      expect(value['bytes'], <int>[1, 2, 3, 4]);
    });

    test('part carrying only filename without name throws DshProtocolException', () {
      const boundary = 'v25-missing-name';
      final payload = Uint8List.fromList(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; filename="only-filename.bin"\r\n\r\n'
          'abc\r\n'
          '--$boundary--\r\n',
        ),
      );
      expect(() => parseFormData(payload, boundary), throwsA(isA<DshProtocolException>()));
    });
  });

  group('P1 WebSocket mux send/cancel error resilience', () {
    test('real loopback WebSocket close mid-cancel produces zero unhandled errors and closes stream', () async {
      final host = await FakeDsh.start();
      addTearDown(host.close);
      final unhandled = await _captureUnhandled(() async {
        final client = await DshClient.connect(
          baseUri: host.baseUri,
          token: FakeDsh.token,
          muxOptions: const MuxOptions(autoReconnect: false),
        );
        try {
          final stream = client.mux.open('session/follow', <String, Object?>{
            'request': <String, Object?>{'address': client.sessionAddressOf('s1')},
          });
          final drain = stream.items.drain<void>().catchError((Object _) {});
          await _eventually(
            () => host.sockets.isNotEmpty && host.sockets.single.received.any((f) => f['endpoint'] == 'session/follow'),
          );
          await host.sockets.single.ws.close(WebSocketStatus.goingAway, 'server restart');
          await stream.cancel();
          await drain;
          expect(stream.isClosed, isTrue);
        } finally {
          await client.close();
        }
      });
      expect(unhandled, isEmpty);
    });

    test('synchronous WebSocket.add throw on cancel closes MuxStream._controller without unhandled errors', () async {
      final unhandled = await _captureUnhandled(() async {
        final ws = _ThrowingWebSocket();
        final connection = _InjectedWsConnection(<_ThrowingWebSocket>[ws]);
        final mux = DshMux(DshHttpCarrier(connection), options: const MuxOptions(autoReconnect: false));
        StreamSubscription<Object?>? sub;
        try {
          final readyFuture = mux.ready();
          await _eventually(() => ws.sent.length == 1);
          final eventsOpen = jsonDecode(ws.sent.single) as Map<String, Object?>;
          ws.incoming.add(
            jsonEncode(<String, Object?>{
              'type': 'item',
              'streamId': eventsOpen['streamId'],
              'value': <String, Object?>{
                'type': 'ready',
                'clientId': 'c-1',
                'host': <String, Object?>{'home': '/h'},
              },
            }),
          );
          await readyFuture;

          final stream = mux.open('session/follow', const <String, Object?>{});
          var done = false;
          sub = stream.items.listen((_) {}, onDone: () => done = true);

          ws.throwOnAdd = StateError('StreamSink is closed');
          await stream.cancel();
          await Future<void>.delayed(Duration.zero);

          expect(stream.isClosed, isTrue);
          expect(done, isTrue);
          expect(ws.closeCalled, isTrue);
          expect(mux.state, DshConnectionState.idle);
        } finally {
          await sub?.cancel();
          await mux.close();
        }
      });
      expect(unhandled, isEmpty);
    });

    test('synchronous WebSocket.add throw while flushing pending opens in _onEventsFrame fails cleanly', () async {
      final unhandled = await _captureUnhandled(() async {
        final ws = _ThrowingWebSocket();
        final connection = _InjectedWsConnection(<_ThrowingWebSocket>[ws]);
        final mux = DshMux(DshHttpCarrier(connection), options: const MuxOptions(autoReconnect: false));
        try {
          final s1 = mux.open('session/follow', const <String, Object?>{'n': 1});
          final s2 = mux.open('session/follow', const <String, Object?>{'n': 2});
          final e1 = expectLater(s1.items.toList(), throwsA(isA<DshCarrierLostException>()));
          final e2 = expectLater(s2.items.toList(), throwsA(isA<DshCarrierLostException>()));

          await _eventually(() => ws.sent.length == 1);
          final eventsOpen = jsonDecode(ws.sent.single) as Map<String, Object?>;

          // Fail the very first logical open sent during ready handling.
          ws.throwOnAdd = StateError('StreamSink is closed');
          ws.shouldThrowOnFrame = (frame) => frame['type'] == 'open';

          ws.incoming.add(
            jsonEncode(<String, Object?>{
              'type': 'item',
              'streamId': eventsOpen['streamId'],
              'value': <String, Object?>{
                'type': 'ready',
                'clientId': 'c-1',
                'host': <String, Object?>{'home': '/h'},
              },
            }),
          );

          await Future.wait(<Future<void>>[e1, e2]);
          expect(s1.isClosed, isTrue);
          expect(s2.isClosed, isTrue);
          expect(mux.state, DshConnectionState.idle);
        } finally {
          await mux.close();
        }
      });
      expect(unhandled, isEmpty);
    });
  });

  group('P1 connection.dart request abort error hygiene', () {
    test('explicit abort during in-flight req.close() leaks zero unhandled async errors', () async {
      final unhandled = await _captureUnhandled(() async {
        final httpClient = _RecordingHttpClient(hangClose: true);
        final connection = DshConnection(Uri.parse('http://127.0.0.1:3080'), httpClient: httpClient);
        try {
          final abort = DshHttpAbort();
          final pending = connection.postBytes('/api/test', <int>[1, 2, 3], abort: abort);
          final expected = expectLater(pending, throwsA(isA<DshClosedException>()));
          await httpClient.closeEntered.future;
          abort.abort();
          await expected;
          await Future<void>.delayed(Duration.zero);
          expect(httpClient.requests.single.aborted, isTrue);
        } finally {
          connection.close();
        }
      });
      expect(unhandled, isEmpty);
    });

    test('timeout during in-flight req.close() leaks zero unhandled async errors', () async {
      final unhandled = await _captureUnhandled(() async {
        final httpClient = _RecordingHttpClient(hangClose: true);
        final connection = DshConnection(Uri.parse('http://127.0.0.1:3080'), httpClient: httpClient);
        try {
          final pending = connection.get('/api/slow', timeout: const Duration(milliseconds: 25));
          await expectLater(pending, throwsA(isA<DshTransportException>()));
          await Future<void>.delayed(Duration.zero);
          expect(httpClient.requests.single.aborted, isTrue);
        } finally {
          connection.close();
        }
      });
      expect(unhandled, isEmpty);
    });

    test('postJsonStream abort during in-flight req.close() leaks zero unhandled async errors', () async {
      final unhandled = await _captureUnhandled(() async {
        final httpClient = _RecordingHttpClient(hangClose: true);
        final connection = DshConnection(Uri.parse('http://127.0.0.1:3080'), httpClient: httpClient);
        try {
          final abort = DshHttpAbort();
          final pending = connection.postJsonStream('/api/stream', const <String, Object?>{'x': 1}, abort: abort);
          final expected = expectLater(pending, throwsA(isA<DshClosedException>()));
          await httpClient.closeEntered.future;
          abort.abort();
          await expected;
          await Future<void>.delayed(Duration.zero);
          expect(httpClient.requests.single.aborted, isTrue);
        } finally {
          connection.close();
        }
      });
      expect(unhandled, isEmpty);
    });

    test('DsBotHttpTransport uses scheme default Host port 443 and leaks zero errors on cancel abort', () async {
      final unhandled = await _captureUnhandled(() async {
        final httpClient = _RecordingHttpClient(hangClose: true);
        final connection = DshConnection(
          Uri.parse('https://127.0.0.1:8443'),
          hostHeader: 'example.com',
          httpClient: httpClient,
        );
        final transport = DsBotHttpTransport(connection, httpClient: httpClient);
        try {
          final sub = transport.openFeed().listen((_) {}, onError: (Object _) {});
          await httpClient.closeEntered.future;
          expect(httpClient.requests.single.headers.host, 'example.com');
          expect(httpClient.requests.single.headers.port, 443);
          await sub.cancel();
          await Future<void>.delayed(Duration.zero);
          expect(httpClient.requests.single.aborted, isTrue);
        } finally {
          await transport.close();
          connection.close();
        }
      });
      expect(unhandled, isEmpty);
    });
  });

  group('P2 session_activation SemVer release comparison', () {
    const cases = <(String?, bool)>[
      ('0.2.1', false),
      ('0.2.1-rc.4', false),
      ('0.2.2-alpha', false),
      ('0.2.2-alpha.1', false),
      ('0.2.2-0', false),
      ('0.2.2-alpha.2', true),
      ('0.2.2-alpha.3', true),
      ('0.2.2-alpha.10', true),
      ('0.2.2-beta.1', true),
      ('0.2.2-rc.1', true),
      ('0.2.2-rc.2', true),
      ('0.2.2', true),
      ('0.2.2+build.9', true),
      ('0.2.3-alpha.1', true),
      ('0.2.3', true),
      ('0.3.0', true),
      ('1.0.0', true),
      (null, false),
      ('', false),
      ('bogus', false),
      ('0.2', false),
      ('0.2.2-', false),
      ('0.2.2+', false),
      ('01.0.0', false),
      ('v0.2.2', false),
    ];

    test('supportsSessionActivationRelease matches full SemVer >= 0.2.2-alpha.2 matrix', () {
      for (final (version, expected) in cases) {
        expect(supportsSessionActivationRelease(version), expected, reason: 'version=$version');
      }
    });

    for (final (version, expected) in <(String?, bool)>[
      ('0.2.1', false),
      ('0.2.2-alpha.1', false),
      ('0.2.2-alpha.2', true),
      ('0.2.2-rc.1', true),
      ('0.2.2-rc.2', true),
      ('0.2.2', true),
      ('0.2.3', true),
      ('1.0.0', true),
      ('not-a-semver', false),
    ]) {
      test('activateSessionForInteraction uses SemVer for hostVersion=$version ($expected)', () async {
        final carrier = _ScriptedCarrier(version: version);
        carrier.onOpen = (link, streamId, endpoint, payload) {
          if (endpoint != 'session/follow') return;
          link.sendItemFrame(streamId, <String, Object?>{
            'type': 'snapshot',
            'header': <String, Object?>{'version': 4, 'id': 's', 'createdAt': 0, 'isSeeded': false},
            'cursor': 0,
            'records': <Object?>[],
            'hasMore': false,
            'projections': <String, Object?>{'asOfSeq': 0, 'values': <String, Object?>{}},
          });
        };
        final client = await DshClient.connectCarrier(carrier);
        addTearDown(client.close);
        final epoch = SessionFollowEpoch(generation: client.mux.generation);
        final checks = <bool>[];
        final accepted = await client.activateSessionForInteraction(
          's',
          epoch: epoch,
          allowed: () => true,
          onActivationChecked: checks.add,
        );
        expect(accepted, expected);
        expect(checks, <bool>[expected]);
        expect(carrier.opened.length, expected ? 1 : 0);
      });
    }
  });

  group('P2 mux reconnect with autoReconnect: false', () {
    test('explicit reconnect preserves ready and pending stream waiters for the fresh attempt', () async {
      final carrier = _ScriptedCarrier()..autoReady = false;
      carrier.onOpen = (link, streamId, endpoint, payload) {
        link.sendItemFrame(streamId, <String, Object?>{'ok': true});
      };
      final mux = DshMux(carrier, options: const MuxOptions(autoReconnect: false));
      addTearDown(mux.close);

      final readyFuture = mux.ready();
      final pendingStream = mux.open('workspace/follow', const <String, Object?>{});
      final firstItemFuture = pendingStream.items.first;

      await _eventually(() => carrier.links.length == 1 && carrier.links.single.eventsStreamId != null);
      final firstLink = carrier.links.single;

      // Explicit reconnect before the stuck first link ever sends ready.
      mux.reconnect();
      await _eventually(() => carrier.links.length == 2 && carrier.links.last.eventsStreamId != null);

      expect(firstLink.closed, isTrue);
      expect(pendingStream.isClosed, isFalse);

      carrier.links.last.sendReady(clientId: 'fresh-2');
      final generation = await readyFuture.timeout(const Duration(seconds: 2));
      expect(generation.clientId, 'fresh-2');
      expect(await firstItemFuture.timeout(const Duration(seconds: 2)), <String, Object?>{'ok': true});
      await pendingStream.cancel();
    });

    test('unexpected link loss with autoReconnect: false still fails waiters and returns to idle', () async {
      final carrier = _ScriptedCarrier()..autoReady = false;
      final mux = DshMux(carrier, options: const MuxOptions(autoReconnect: false));
      addTearDown(mux.close);

      final readyError = expectLater(mux.ready(), throwsA(isA<DshCarrierLostException>()));
      await _eventually(() => carrier.links.length == 1 && carrier.links.single.eventsStreamId != null);
      carrier.links.single.lose('unexpected drop');

      await readyError;
      expect(mux.state, DshConnectionState.idle);
    });
  });

  group('P2 session_api disconnect epoch retirement', () {
    test('retires follow epoch immediately on disconnect even when includeConnectionEvents is false', () async {
      final clock = FakeAsync();
      final carrier = _ScriptedCarrier()..autoReady = false;
      String? followId;
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        followId = streamId;
        link.sendItemFrame(streamId, <String, Object?>{
          'type': 'snapshot',
          'header': <String, Object?>{'version': 4, 'id': 's1', 'createdAt': 0, 'isSeeded': false},
          'cursor': 0,
          'records': <Object?>[
            <String, Object?>{
              'event': <String, Object?>{
                'seq': 0,
                'time': 0,
                'type': 'session/title',
                'data': <String, Object?>{'title': 'initial'},
              },
            },
          ],
          'hasMore': false,
          'projections': <String, Object?>{'asOfSeq': 0, 'values': <String, Object?>{}},
        });
      };
      final client = clock.run((_) => _HeldHistoryClient(carrier));
      final events = <DshEvent>[];
      final sub = clock.run(
        (_) => client
            .watch('s1', options: const WatchOptions(includeConnectionEvents: false, includeHostEvents: false))
            .listen(events.add, onError: (Object _) {}),
      );

      try {
        await _pumpFakeAsync(clock);
        carrier.links.single.sendReady(clientId: 'gen-1');
        await _pumpFakeAsync(clock);

        final snapshot = events.whereType<SessionSnapshotEvent>().single;
        final epoch = snapshot.followEpoch!;
        expect(epoch.isCurrent, isTrue);
        expect(events.whereType<ConnectionStateEvent>(), isEmpty);

        // Suspend _loop inside an in-flight history repair so stream.items
        // loss cannot retire epoch on its own; only _stateSub can retire it
        // while history() is still pending.
        carrier.links.single.sendItemFrame(followId!, <String, Object?>{
          'type': 'event',
          'event': <String, Object?>{
            'seq': 3,
            'time': 3,
            'type': 'session/title',
            'data': <String, Object?>{'title': 'gap'},
          },
        });
        await _pumpFakeAsync(clock);
        expect(client.historyReplies, hasLength(1));
        expect(epoch.isCurrent, isTrue);

        // Disconnect the link while history() is still pending.
        clock.run((_) => carrier.links.single.lose('network lost'));
        await _pumpFakeAsync(clock);

        expect(epoch.isCurrent, isFalse);
        expect(events.whereType<ConnectionStateEvent>(), isEmpty);
      } finally {
        unawaited(sub.cancel());
        for (final reply in client.historyReplies) {
          if (!reply.isCompleted) reply.complete(const HistoryPage(<SessionLogEvent>[], false));
        }
        unawaited(client.close());
        await _pumpFakeAsync(clock);
      }
    });
  });
}
