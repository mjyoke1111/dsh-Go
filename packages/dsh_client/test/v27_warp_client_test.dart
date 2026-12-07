import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/binary_response.dart';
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
}
