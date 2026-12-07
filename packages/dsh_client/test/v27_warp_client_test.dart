import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/binary_response.dart';
import 'package:dsh_client/src/json.dart';
import 'package:dsh_client/src/worker_isolate.dart';
import 'package:test/test.dart';

Map<String, Object?> _eventRecord(int seq, String type, Map<String, Object?> data) => {
  'type': 'event',
  'event': {'seq': seq, 'time': 1000 + seq, 'type': type, 'data': data},
};

Map<String, Object?> _userRecord(int seq, String text) => _eventRecord(seq, 'user/message', {
  'id': 'u$seq',
  'role': 'user',
  'source': {'kind': 'user'},
  'content': [
    {'type': 'text', 'text': text},
  ],
});

Map<String, Object?> _assistantRecord(int seq, int turn, int step, String text) =>
    _eventRecord(seq, 'assistant/message', {
      'turn': turn,
      'step': step,
      'message': {
        'id': 'a$seq',
        'role': 'assistant',
        'source': {'kind': 'model', 'model': 'm1'},
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });

Map<String, Object?> _toolCallRecord(int seq, String callId) => _eventRecord(seq, 'tool/call', {
  'turn': 1,
  'step': 1,
  'callId': callId,
  'name': 'bash',
  'arguments': '{"id":"$callId"}',
});

class _QueueTestLink implements DshMuxLink {
  late DshMuxFrameHandler onFrame;
  late DshMuxLossHandler onLost;
  String? eventsStreamId;
  final List<(String, Object?)> sentItems = [];
  final List<String> endedUplinks = [];
  final List<String> cancelled = [];

  void emitReady() {
    onFrame({
      'type': 'item',
      'streamId': eventsStreamId!,
      'value': {
        'type': 'ready',
        'clientId': 'queue-test-client',
        'host': {'home': '/home/test'},
      },
    });
  }

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    this.onFrame = onFrame;
    this.onLost = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == r'$events') {
      eventsStreamId = streamId;
    }
  }

  @override
  void sendItem(String streamId, Object? value) => sentItems.add((streamId, value));

  @override
  void endUplink(String streamId) => endedUplinks.add(streamId);

  @override
  void cancel(String streamId) => cancelled.add(streamId);

  @override
  Future<void> close(int code, String reason) async {}
}

class _QueueTestCarrier extends DshCarrier {
  final _QueueTestLink link = _QueueTestLink();

  @override
  String get kind => 'queue-test';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async =>
      const RpcError(DshRemoteException('test/unsupported', 'unused'));

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async => link;

  @override
  Future<void> close() async {}
}

void main() {
  group('ChatTranscript.durableItems & liveDraftItems (v2.7.0 zero-copy)', () {
    test('keeps identical durableItems across 50 streaming text/tool delta ticks', () {
      final t = ChatTranscript();
      t.apply(parseFollowFrame('s1', _userRecord(0, 'Hello')));
      t.apply(parseFollowFrame('s1', _assistantRecord(1, 1, 1, 'Sure, checking.')));
      t.apply(parseFollowFrame('s1', _toolCallRecord(2, 'call-1')));

      final durableBefore = t.durableItems;
      expect(durableBefore, hasLength(3));
      expect(t.liveDraftItems, isEmpty);
      expect(identical(t.liveDraftItems, const <ChatItem>[]), isTrue);
      expect(identical(t.items, durableBefore), isTrue);
      expect(() => durableBefore.removeLast(), throwsUnsupportedError);

      t.apply(const AssistantStreamStarted('att-1', 1, turn: 1, step: 2, startedAfterSeq: 2));
      t.apply(
        AssistantChunkEvent(
          'att-1',
          2,
          index: 0,
          time: DateTime(2026),
          chunk: const BlockStartChunk(0, 'text'),
        ),
      );

      for (var i = 0; i < 50; i++) {
        final StreamChunk chunk = i.isEven
            ? TextDeltaChunk(0, 'tok$i ')
            : ToolCallDeltaChunk(1, id: 'live-tool', name: 'read_file', argumentsDelta: '"k$i":$i,');
        t.apply(
          AssistantChunkEvent(
            'att-1',
            i + 3,
            index: i + 1,
            time: DateTime(2026),
            chunk: chunk,
          ),
        );

        // Durable list identity MUST never churn during streaming ticks.
        expect(identical(t.durableItems, durableBefore), isTrue);

        final drafts = t.liveDraftItems;
        expect(drafts, isNotEmpty);
        expect(() => drafts.removeLast(), throwsUnsupportedError);
        // Repeated read within the same tick returns the cached unmodifiable list.
        expect(identical(t.liveDraftItems, drafts), isTrue);

        // ChatTranscript.items remains a 100% compatible O(1) concat view.
        final all = t.items;
        expect(all.length, durableBefore.length + drafts.length);
        for (var j = 0; j < durableBefore.length; j++) {
          expect(identical(all[j], durableBefore[j]), isTrue);
        }
        for (var j = 0; j < drafts.length; j++) {
          expect(identical(all[durableBefore.length + j], drafts[j]), isTrue);
        }
      }

      // Unrelated approval for a non-existent callId does not churn _DurableFold snapshot.
      t.apply(
        const ApprovalRequestedEvent(
          ApprovalRequest(eventId: 'ev-other', sessionId: 's1', toolName: 'bash', callId: 'missing-call'),
        ),
      );
      expect(identical(t.durableItems, durableBefore), isTrue);

      // Committing the durable message replaces durableItems and retires the draft.
      t.apply(parseFollowFrame('s1', _assistantRecord(3, 1, 2, 'Final committed answer')));
      final durableAfter = t.durableItems;
      expect(identical(durableAfter, durableBefore), isFalse);
      expect(durableAfter, hasLength(4));
      expect(t.liveDraftItems, isEmpty);
      expect(identical(t.items, durableAfter), isTrue);
      // Previously published snapshot stays intact.
      expect(durableBefore, hasLength(3));
    });
  });

  group('MuxStream Queue uplink ordering', () {
    test('flushes 2,000 buffered uplink items in strict FIFO order once ready', () async {
      final carrier = _QueueTestCarrier();
      final mux = DshMux(
        carrier,
        options: const MuxOptions(autoReconnect: false, readyTimeout: Duration(seconds: 5)),
      );
      addTearDown(mux.close);

      final stream = mux.open('session/interactive', const <String, Object?>{});
      final cancelledStream = mux.open('session/interactive', const <String, Object?>{});

      const count = 2000;
      for (var i = 0; i < count; i++) {
        stream.send(i);
      }
      stream.endUplink();

      for (var i = 0; i < 50; i++) {
        cancelledStream.send('dropped-$i');
      }
      await cancelledStream.cancel();

      await Future<void>.delayed(Duration.zero);
      carrier.link.emitReady();
      await mux.ready();

      expect(carrier.link.sentItems, hasLength(count));
      for (var i = 0; i < count; i++) {
        expect(carrier.link.sentItems[i].$1, stream.streamId);
        expect(carrier.link.sentItems[i].$2, i);
      }
      expect(carrier.link.endedUplinks, [stream.streamId]);
      await stream.cancel();
    });
  });

  group('binary_response fast multipart scanning', () {
    test('decodes a 4 MiB multipart binary response with CRLF and boundary-prefix decoys', () {
      const boundary = 'dsh-v27-warp-boundary-998877';
      const part0Size = 2 * 1024 * 1024;
      const part1Size = 2 * 1024 * 1024;

      final part0 = Uint8List(part0Size);
      for (var i = 0; i < part0Size; i++) {
        part0[i] = (i * 29 + 11) & 0xff;
      }
      // Inject tricky CRLF + near-boundary decoy bytes right in the middle.
      final decoy = ascii.encode('\r\n--dsh-v27-warp-boundary-99887X\r\n');
      part0.setRange(part0Size ~/ 2, part0Size ~/ 2 + decoy.length, decoy);

      // CRLF-heavy text payload in part1 to stress fast first+last byte rejection.
      final part1 = Uint8List(part1Size);
      for (var i = 0; i < part1Size; i += 4) {
        part1[i] = 13;
        part1[i + 1] = 10;
        part1[i + 2] = 65;
        part1[i + 3] = 66;
      }

      final metadataBytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'type': 'server-response',
          'rpcId': 'rpc-large',
          'result': <String, Object?>{
            'ok': true,
            'value': <String, Object?>{
              'files': <Object?>[
                <String, Object?>{'bytes': null},
                <String, Object?>{'bytes': null},
              ],
            },
          },
          'attachments': <Object?>[
            <String, Object?>{
              'path': <Object?>['files', 0, 'bytes'],
              'codec': 'bytes',
              'part': 'p0',
            },
            <String, Object?>{
              'path': <Object?>['files', 1, 'bytes'],
              'codec': 'bytes',
              'part': 'p1',
            },
          ],
        }),
      );

      final builder = BytesBuilder(copy: false)
        ..add(utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n'))
        ..add(metadataBytes)
        ..add(utf8.encode('\r\n--$boundary\r\nContent-Disposition: form-data; name="p0"\r\n\r\n'))
        ..add(part0)
        ..add(utf8.encode('\r\n--$boundary\r\nContent-Disposition: form-data; name="p1"\r\n\r\n'))
        ..add(part1)
        ..add(utf8.encode('\r\n--$boundary--\r\n'));

      final body = builder.takeBytes();
      final decoded = decodeBinaryResponse(body, boundary);
      final result = decoded['result']! as Map<String, Object?>;
      final value = result['value']! as Map<String, Object?>;
      final files = value['files']! as List<Object?>;
      final decoded0 = (files[0]! as Map<String, Object?>)['bytes']! as Uint8List;
      final decoded1 = (files[1]! as Map<String, Object?>)['bytes']! as Uint8List;

      expect(decoded0.length, part0Size);
      expect(decoded1.length, part1Size);
      expect(decoded0, part0);
      expect(decoded1, part1);
    });

    test('parseFormData handles 1-byte part and boundary-at-EOF edge cases', () {
      const boundary = 'b';
      final body = Uint8List.fromList(
        utf8.encode('--b\r\nContent-Disposition: form-data; name="x"\r\n\r\nZ\r\n--b--'),
      );
      final fields = parseFormData(body, boundary);
      expect(fields.keys, ['x']);
      expect(fields['x'], [90]);
    });
  });

  group('Stream compaction and Message.isFinalAnswer memoization', () {
    test('compacts assistant stream arrays on transcript ingestion while preserving trace bounds and failure', () {
      final rawAttempt =
          parseFollowFrame(
                's1',
                _eventRecord(2, 'assistant/attempt', {
                  'turn': 1,
                  'step': 1,
                  'stream': [
                    {
                      'type': 'text-chunks',
                      'index': 0,
                      'time0': 1200,
                      'texts': ['partial'],
                      'dt': <int>[],
                    },
                    {
                      'type': 'chunk',
                      'time': 1250,
                      'chunk': {
                        'type': 'finish',
                        'reason': {
                          'kind': 'error',
                          'failure': {'code': 'RATE_LIMIT', 'message': 'slow down'},
                        },
                      },
                    },
                  ],
                }),
              )
              as AssistantAttemptEvent;
      final rawMessage =
          parseFollowFrame(
                's1',
                _eventRecord(3, 'assistant/message', {
                  'turn': 1,
                  'step': 1,
                  'message': {
                    'id': 'a3',
                    'role': 'assistant',
                    'source': {'kind': 'model', 'provider': 'p', 'model': 'm'},
                    'content': [
                      {'type': 'text', 'text': 'hello world'},
                    ],
                  },
                  'stream': [
                    {
                      'type': 'text-chunks',
                      'index': 0,
                      'time0': 1400,
                      'texts': ['hello ', 'world'],
                      'dt': [250],
                    },
                  ],
                }),
              )
              as AssistantMessageEvent;

      // Raw parsed events keep chunks intact for direct consumers.
      expect(rawAttempt.chunks, hasLength(2));
      expect(rawMessage.chunks, hasLength(2));

      final transcript = ChatTranscript();
      transcript.apply(parseFollowFrame('s1', _eventRecord(0, 'turn/start', {'turn': 1})));
      transcript.apply(parseFollowFrame('s1', _eventRecord(1, 'step/start', {'turn': 1, 'step': 1})));
      transcript.apply(rawAttempt);
      transcript.apply(rawMessage);
      transcript.apply(
        parseFollowFrame(
          's1',
          _eventRecord(4, 'turn/end', {
            'turn': 1,
            'reason': {'kind': 'completed'},
          }),
        ),
      );

      final storedAttempt = transcript.events.whereType<AssistantAttemptEvent>().single;
      final storedMessage = transcript.events.whereType<AssistantMessageEvent>().single;
      expect(storedAttempt.data.containsKey('stream'), isFalse);
      expect(storedMessage.data.containsKey('stream'), isFalse);
      expect(storedAttempt.failure?.code, 'RATE_LIMIT');
      expect(storedAttempt.failure?.message, 'slow down');
      expect(storedAttempt.streamBounds.first, DateTime.fromMillisecondsSinceEpoch(1200));
      expect(storedMessage.streamBounds.first, DateTime.fromMillisecondsSinceEpoch(1400));
      expect(storedMessage.streamBounds.last, DateTime.fromMillisecondsSinceEpoch(1650));

      final trace = transcript.turns.single;
      final modelSpan = trace.spans.where((s) => s.kind == TraceKind.model).single;
      // Earlier attempt first token (1200) is preserved alongside final last token (1650).
      expect(modelSpan.firstToken, DateTime.fromMillisecondsSinceEpoch(1200));
      expect(modelSpan.lastToken, DateTime.fromMillisecondsSinceEpoch(1650));
    });

    test('Message.fromJson memoizes isFinalAnswer identically to const Message', () {
      final finalSourceMap = <String, Object?>{
        'kind': 'model',
        'replayState': {
          'response': {'kind': 'pi-ai', 'version': 2},
          'blocks': [
            {'type': 'text', 'textSignature': '{"v":1,"phase":"final_answer","id":"msg-1"}'},
          ],
        },
      };
      final fromJsonFinal = Message.fromJson({
        'id': 'm1',
        'role': 'assistant',
        'source': finalSourceMap,
        'content': [
          {'type': 'text', 'text': 'Done.'},
        ],
      });
      final constFinal = Message(
        id: 'm1',
        role: MessageRole.assistant,
        source: MessageSource('model', finalSourceMap),
        parts: const [TextPart('Done.')],
      );
      expect(fromJsonFinal.isFinalAnswer, isTrue);
      expect(constFinal.isFinalAnswer, isTrue);

      final fromJsonPlain = Message.fromJson({
        'id': 'm2',
        'role': 'assistant',
        'source': {'kind': 'model'},
        'content': [
          {'type': 'text', 'text': 'Interim.'},
        ],
      });
      const constPlain = Message(
        id: 'm2',
        role: MessageRole.assistant,
        source: MessageSource('model', {}),
        parts: [TextPart('Interim.')],
      );
      expect(fromJsonPlain.isFinalAnswer, isFalse);
      expect(constPlain.isFinalAnswer, isFalse);
    });
  });

  group('ChatTranscript reverse title scan, incremental resync, and chunked snapshots', () {
    SessionHeader makeHeader() => SessionHeader(
      id: 's1',
      version: 4,
      createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      isSeeded: false,
    );

    test('recomputes latest title via reverse scan and handles incremental vs overlapping resyncs', () {
      final transcript = ChatTranscript();
      transcript.apply(
        SessionSnapshotEvent(
          sessionId: 's1',
          header: makeHeader(),
          cursor: 3,
          hasMore: true,
          projections: SessionProjections.empty,
          assistantRevision: 0,
          events: [
            parseFollowFrame('s1', _userRecord(1, 'hi')) as SessionLogEvent,
            parseFollowFrame('s1', _eventRecord(2, 'session/title', {'title': 'First Title'})) as SessionLogEvent,
            parseFollowFrame('s1', _assistantRecord(3, 1, 1, 'hello')) as SessionLogEvent,
          ],
        ),
      );
      expect(transcript.title, 'First Title');
      final durableInitial = transcript.durableItems;
      expect(durableInitial, hasLength(2));

      // Empty resync preserves durableItems identity while refreshing projections.
      transcript.apply(
        SessionSnapshotEvent(
          sessionId: 's1',
          header: makeHeader(),
          cursor: 3,
          hasMore: false,
          isResync: true,
          assistantRevision: 0,
          projections: SessionProjections.fromJson({
            'asOfSeq': 3,
            'values': {
              'todos': [
                {'content': 'check', 'status': 'pending'},
              ],
            },
          }),
          events: const [],
        ),
      );
      expect(identical(transcript.durableItems, durableInitial), isTrue);
      expect(transcript.todos, hasLength(1));

      // Strictly-after-last-seq resync appends incrementally and updates title.
      transcript.apply(
        SessionSnapshotEvent(
          sessionId: 's1',
          header: makeHeader(),
          cursor: 5,
          hasMore: false,
          isResync: true,
          assistantRevision: 0,
          projections: SessionProjections.empty,
          events: [
            parseFollowFrame('s1', _eventRecord(4, 'session/title', {'title': 'Second Title'})) as SessionLogEvent,
            parseFollowFrame('s1', _userRecord(5, 'follow up')) as SessionLogEvent,
          ],
        ),
      );
      expect(transcript.title, 'Second Title');
      expect(transcript.durableItems, hasLength(3));
      expect(durableInitial, hasLength(2));

      // Prepending an older title does not override the newer title.
      transcript.prependHistory(
        HistoryPage([
          parseFollowFrame('s1', _eventRecord(0, 'session/title', {'title': 'Older Title'})) as SessionLogEvent,
        ], false),
      );
      expect(transcript.title, 'Second Title');

      // Overlapping resync safely falls back to full rebuild.
      transcript.apply(
        SessionSnapshotEvent(
          sessionId: 's1',
          header: makeHeader(),
          cursor: 5,
          hasMore: false,
          isResync: true,
          assistantRevision: 0,
          projections: SessionProjections.empty,
          events: [
            parseFollowFrame('s1', _userRecord(5, 'replaced follow up')) as SessionLogEvent,
          ],
        ),
      );
      expect((transcript.durableItems.last as UserChatItem).text, 'replaced follow up');
    });

    test('chunked CoW durable snapshots stay isolated across >150 items and tool updates in earlier chunks', () {
      final transcript = ChatTranscript();
      transcript.apply(parseFollowFrame('s1', _userRecord(0, 'start')));
      transcript.apply(parseFollowFrame('s1', _toolCallRecord(1, 'early-call')));

      // Append 150 more durable items spanning 3 full 64-element chunks.
      for (var seq = 2; seq < 152; seq++) {
        transcript.apply(parseFollowFrame('s1', _userRecord(seq, 'msg-$seq')));
      }

      final snapshotBeforeToolResult = transcript.durableItems;
      expect(snapshotBeforeToolResult, hasLength(152));
      expect((snapshotBeforeToolResult[1] as ToolChatItem).status, ToolStatus.running);
      expect(() => snapshotBeforeToolResult[0] = snapshotBeforeToolResult[1], throwsUnsupportedError);
      expect(() => snapshotBeforeToolResult.length = 1, throwsUnsupportedError);
      expect(() => snapshotBeforeToolResult[-1], throwsRangeError);
      expect(() => snapshotBeforeToolResult[152], throwsRangeError);

      // Update the tool in chunk 0 after chunk 0 was published in a snapshot.
      transcript.apply(
        parseFollowFrame(
          's1',
          _eventRecord(152, 'tool/result', {
            'turn': 1,
            'step': 1,
            'callId': 'early-call',
            'name': 'bash',
            'isError': false,
            'message': {
              'id': 'tr-1',
              'role': 'tool',
              'toolCallId': 'early-call',
              'source': {'kind': 'tool'},
              'content': [
                {'type': 'text', 'text': 'ok'},
              ],
            },
          }),
        ),
      );

      final snapshotAfterToolResult = transcript.durableItems;
      expect(snapshotAfterToolResult, hasLength(152));
      expect((snapshotAfterToolResult[1] as ToolChatItem).status, ToolStatus.succeeded);
      // Earlier published snapshot must be completely unaffected by the chunk-0 CoW mutation.
      expect((snapshotBeforeToolResult[1] as ToolChatItem).status, ToolStatus.running);
      // Unmodified tail items retain exact object identity across snapshots.
      expect(identical(snapshotBeforeToolResult[150], snapshotAfterToolResult[150]), isTrue);
    });
  });

  group('DshDecoderWorker persistent isolate lifecycle', () {
    test('decodes large JSON bytes, JSON text, base64, handles errors, reaps on idle, and respawns', () async {
      final worker = DshDecoderWorker(idleTimeout: const Duration(milliseconds: 80));
      addTearDown(worker.close);
      expect(worker.isRunning, isFalse);

      // Large (>48 KiB) UTF-8 JSON payload.
      final largePayload = <String, Object?>{
        'items': List<String>.generate(2500, (i) => 'entry-$i-0123456789abcdef'),
      };
      final largeText = jsonEncode(largePayload);
      final largeBytes = Uint8List.fromList(utf8.encode(largeText));
      expect(largeBytes.length, greaterThan(48 * 1024));

      final rawBinary = Uint8List.fromList(List<int>.generate(4096, (i) => (i * 31) & 0xff));
      final encodedB64 = base64Encode(rawBinary);

      final results = await Future.wait<Object?>([
        worker.decodeJsonBytes(largeBytes),
        worker.decodeJsonText(largeText),
        worker.decodeBase64(encodedB64),
        worker.decodeJsonBytes(Uint8List.fromList(utf8.encode('{bad json'))),
        worker.decodeJsonText('{bad json'),
      ]);
      expect(worker.isRunning, isTrue);

      final decodedBytesMap = results[0]! as Map<String, Object?>;
      expect((decodedBytesMap['items']! as List<Object?>), hasLength(2500));
      final decodedTextMap = results[1]! as Map<String, Object?>;
      expect((decodedTextMap['items']! as List<Object?>), hasLength(2500));
      expect(results[2], rawBinary);
      expect(results[3], isNull);
      expect(results[4], isNull);

      await expectLater(worker.decodeBase64('!!!not-base64!!!'), throwsFormatException);

      // Wait past idleTimeout to confirm automatic isolate reaping.
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(worker.isRunning, isFalse);

      // Confirm clean respawn after idle shutdown.
      final respawned = await worker.decodeJsonText('{"ok":true}');
      expect(respawned, {'ok': true});
      expect(worker.isRunning, isTrue);
    });
  });

  group('Zero-alloc UTF-8 and fused JSON helpers', () {
    test('utf8ByteLength matches utf8.encode length across ASCII, BMP, emoji, and lone surrogates', () {
      const samples = <String>[
        '',
        'hello world 123',
        'café naïve résumé Ω',
        '中文测试 日本語 한국어 ✓',
        '🚀🔥👨‍👩‍👧‍👦',
        'mix-\u00e9-\u4e2d-\u{1f680}-end',
        '\uD800',
        '\uDC00',
        'a\uD800b\uDC00c',
        '\uD83D\uD83D\uDE80',
      ];
      for (final sample in samples) {
        expect(utf8ByteLength(sample), utf8.encode(sample).length, reason: 'mismatch for codeUnits=${sample.codeUnits}');
      }
    });

    test('isAsciiBlankBytes and fused UTF-8 JSON decoders operate on Uint8List.sublistView', () {
      final raw = Uint8List.fromList(utf8.encode('  \t\r\n{"k":"值"}\n'));
      expect(isAsciiBlankBytes(raw, 0, 5), isTrue);
      expect(isAsciiBlankBytes(raw, 5, raw.length - 1), isFalse);
      final slice = Uint8List.sublistView(raw, 5, raw.length - 1);
      expect(strictUtf8JsonDecoder.convert(slice), {'k': '值'});
      expect(tryDecodeUtf8Json(slice), {'k': '值'});
      expect(tryDecodeUtf8Json(Uint8List.fromList(utf8.encode('{broken'))), isNull);
    });
  });

  group('DshConnection loopback Accept-Encoding policy', () {
    test('sends identity on direct loopback, still auto-uncompresses gzip, and skips identity with hostHeader', () async {
      final seenAcceptEncoding = <String?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        seenAcceptEncoding.add(req.headers.value(HttpHeaders.acceptEncodingHeader));
        if (req.uri.path == '/gzip') {
          final compressed = gzip.encode(utf8.encode('{"compressed":true}'));
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
            ..add(compressed);
        } else {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write('{"ok":true}');
        }
        await req.response.close();
      });

      final base = Uri.parse('http://127.0.0.1:${server.port}');
      final direct = DshConnection(base);
      addTearDown(() => direct.close(force: true));

      final plainRes = await direct.get('/plain');
      expect(plainRes.statusCode, 200);
      expect(seenAcceptEncoding.last, 'identity');

      // Even if a loopback server responds with gzip anyway, autoUncompress still decodes it.
      final gzipRes = await direct.get('/gzip');
      expect(gzipRes.statusCode, 200);
      expect(tryDecodeUtf8Json(gzipRes.body), {'compressed': true});

      // Tunneled connection with custom hostHeader preserves default gzip negotiation.
      final tunneled = DshConnection(base, hostHeader: '127.0.0.1:3080');
      addTearDown(() => tunneled.close(force: true));
      final tunneledRes = await tunneled.get('/plain');
      expect(tunneledRes.statusCode, 200);
      expect(seenAcceptEncoding.last, isNot('identity'));
    });
  });
}
