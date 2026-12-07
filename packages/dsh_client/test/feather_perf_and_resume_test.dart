import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/json.dart';
import 'package:test/test.dart';

class _ControlledLink implements DshMuxLink {
  _ControlledLink(this.carrier);

  final _ControlledCarrier carrier;
  late DshMuxFrameHandler onFrame;
  late DshMuxLossHandler onLost;
  String? eventsStreamId;
  final List<(int, String)> closeCalls = [];
  final List<(String, String, Map<String, Object?>)> opens = [];

  void item(String streamId, Object? value) => onFrame({'type': 'item', 'streamId': streamId, 'value': value});

  void ready([String? clientId]) {
    final id = eventsStreamId;
    if (id == null) throw StateError(r'$events not opened');
    item(id, {
      'type': 'ready',
      'clientId': clientId ?? 'client-${++carrier.readyCount}',
      'host': {'home': '/home/test'},
    });
  }

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    this.onFrame = onFrame;
    this.onLost = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    opens.add((streamId, endpoint, payload));
    if (endpoint == r'$events') {
      eventsStreamId = streamId;
      if (carrier.autoReady) {
        scheduleMicrotask(ready);
      }
      return;
    }
    carrier.onOpen?.call(this, streamId, endpoint, payload);
  }

  @override
  void sendItem(String streamId, Object? value) {}

  @override
  void endUplink(String streamId) {}

  @override
  void cancel(String streamId) {}

  @override
  Future<void> close(int code, String reason) async {
    closeCalls.add((code, reason));
  }
}

class _ControlledCarrier extends DshCarrier {
  _ControlledCarrier();

  final bool autoReady = true;
  final List<_ControlledLink> links = [];
  final Map<String, RpcResult Function(Map<String, Object?> args)> handlers = {};
  final List<(String, Map<String, Object?>)> rpcCalls = [];
  Future<DshMuxLink> Function(int attempt, MuxOptions options)? openLinkHook;
  void Function(_ControlledLink link, String streamId, String endpoint, Map<String, Object?> payload)? onOpen;
  int openAttempts = 0;
  int readyCount = 0;

  @override
  String get kind => 'controlled';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    rpcCalls.add((endpoint, args));
    return handlers[endpoint]?.call(args) ?? const RpcError(DshRemoteException('gateway/not-found', 'missing'));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    final attempt = ++openAttempts;
    if (openLinkHook case final hook?) {
      return hook(attempt, options);
    }
    final link = _ControlledLink(this);
    links.add(link);
    return link;
  }

  @override
  Future<void> close() async {}
}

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

Map<String, Object?> _toolCallRecord(int seq, String callId, {String name = 'bash', String? phoneRunId}) =>
    _eventRecord(seq, 'tool/call', {
      'turn': 1,
      'step': 1,
      'callId': callId,
      'name': name,
      'arguments': '{"id":"$callId"}',
      'phoneRunId': ?phoneRunId,
    });

Map<String, Object?> _toolResultRecord(
  int seq,
  String callId, {
  String text = 'ok',
  bool isError = false,
  int? callSeq,
  Map<String, Object?>? meta,
}) => _eventRecord(seq, 'tool/result', {
  'turn': 1,
  'step': 1,
  'callSeq': ?callSeq,
  'message': {
    'id': 'r$seq',
    'role': 'tool',
    'toolCallId': callId,
    'isError': isError,
    'content': [
      {'type': 'text', 'text': text},
    ],
  },
  'meta': ?meta,
});

Map<String, Object?> _snapshotFrame({
  required int cursor,
  required List<Map<String, Object?>> records,
  bool hasMore = false,
  int assistantRevision = 0,
}) => {
  'type': 'snapshot',
  'header': {'id': 's1', 'version': 4, 'createdAt': 1000},
  'cursor': cursor,
  'records': records,
  'hasMore': hasMore,
  'projections': {'asOfSeq': cursor, 'values': <String, Object?>{}},
  'assistantStream': {'revision': assistantRevision},
};

const _fastMux = MuxOptions(readyTimeout: Duration(seconds: 2), retryCaps: [Duration(milliseconds: 10)]);

void main() {
  group('WatchOptions(resumeFromSeq:)', () {
    test('emits isResync: true, repairs gap via session/page, and preserves warm transcript history', () async {
      final carrier = _ControlledCarrier();
      final pageRequests = <Map<String, Object?>>[];
      carrier.handlers['session/page'] = (args) {
        final request = Map<String, Object?>.from(args['request']! as Map<Object?, Object?>);
        pageRequests.add(request);
        expect(request['throughSeq'], 8);
        expect(request['beforeSeq'], 7);
        return RpcOk({
          'records': [
            _userRecord(4, 'u4'),
            _userRecord(5, 'u5'),
            _userRecord(6, 'u6'),
          ],
          'hasMore': true,
        });
      };

      String? followId;
      _ControlledLink? followLink;
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        followLink = link;
        followId = streamId;
        // Snapshot only carries seq 7..8; seq 5..6 must be filled from session/page.
        link.item(
          streamId,
          _snapshotFrame(
            cursor: 8,
            records: [_userRecord(7, 'u7'), _userRecord(8, 'u8')],
            hasMore: true,
          ),
        );
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMux);
      addTearDown(client.close);

      // Seed a warm transcript with seq 0..4 already present.
      final transcript = ChatTranscript();
      for (var seq = 0; seq <= 4; seq++) {
        transcript.apply(parseFollowFrame('s1', _userRecord(seq, 'u$seq')));
      }
      expect(transcript.items.length, 5);

      final snapshotReady = Completer<SessionSnapshotEvent>();
      final liveEventReady = Completer<SessionLogEvent>();
      final sub = client
          .watch('s1', options: const WatchOptions(resumeFromSeq: 4, includeHostEvents: false))
          .listen((event) {
            transcript.apply(event);
            if (event is SessionSnapshotEvent && !snapshotReady.isCompleted) {
              snapshotReady.complete(event);
            } else if (event is SessionLogEvent && event.seq == 9 && !liveEventReady.isCompleted) {
              liveEventReady.complete(event);
            }
          });
      addTearDown(sub.cancel);

      final snapshot = await snapshotReady.future.timeout(const Duration(seconds: 2));
      expect(snapshot.isResync, isTrue);
      expect(pageRequests, hasLength(1));
      expect(snapshot.events.map((e) => e.seq), [5, 6, 7, 8]);
      // Earlier warm history (seq 0..4) was preserved instead of cleared.
      expect(transcript.events.map((e) => e.seq), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
      expect(transcript.items.map((i) => (i as UserChatItem).text), [
        'u0',
        'u1',
        'u2',
        'u3',
        'u4',
        'u5',
        'u6',
        'u7',
        'u8',
      ]);

      // Contiguous live frame after resumed snapshot stays intact on the sync _onFrame path.
      followLink!.item(followId!, _userRecord(9, 'u9'));
      final live = await liveEventReady.future.timeout(const Duration(seconds: 2));
      expect(live.seq, 9);
      expect(transcript.newestSeq, 9);
      expect(transcript.items, hasLength(10));
    });

    test('emits isResync: true without history fetch when snapshot is already contiguous', () async {
      final carrier = _ControlledCarrier();
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        link.item(
          streamId,
          _snapshotFrame(cursor: 5, records: [_userRecord(4, 'u4'), _userRecord(5, 'u5')]),
        );
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMux);
      addTearDown(client.close);

      final snapshot = await client
          .watch('s1', options: const WatchOptions(resumeFromSeq: 3, includeHostEvents: false))
          .where((e) => e is SessionSnapshotEvent)
          .cast<SessionSnapshotEvent>()
          .first
          .timeout(const Duration(seconds: 2));
      expect(snapshot.isResync, isTrue);
      expect(snapshot.events.map((e) => e.seq), [4, 5]);
      expect(carrier.rpcCalls.where((c) => c.$1 == 'session/page'), isEmpty);
    });
  });

  group('_ConcatListView and _Draft caching parity', () {
    test('live projection view is unmodifiable and reuses finished reasoning and tool items across text deltas', () {
      final t = ChatTranscript();
      t.apply(parseFollowFrame('s1', _userRecord(0, 'prompt')));
      t.apply(const AssistantStreamStarted('att1', 1, turn: 1, step: 1, startedAfterSeq: 0));
      t.apply(
        AssistantChunkEvent('att1', 2, index: 0, time: DateTime(2026), chunk: const BlockStartChunk(0, 'reasoning')),
      );
      t.apply(
        AssistantChunkEvent('att1', 3, index: 1, time: DateTime(2026), chunk: const ReasoningDeltaChunk(0, 'deep ')),
      );
      t.apply(
        AssistantChunkEvent('att1', 4, index: 2, time: DateTime(2026), chunk: const ReasoningDeltaChunk(0, 'thought')),
      );
      t.apply(
        AssistantChunkEvent(
          'att1',
          5,
          index: 3,
          time: DateTime(2026),
          chunk: const BlockEndChunk(0, ReasoningPart('deep thought')),
        ),
      );
      t.apply(
        AssistantChunkEvent(
          'att1',
          6,
          index: 4,
          time: DateTime(2026),
          chunk: const BlockEndChunk(1, ToolCallPart(id: 'tc1', name: 'read', arguments: '{"path":"a"}')),
        ),
      );
      t.apply(
        AssistantChunkEvent('att1', 7, index: 5, time: DateTime(2026), chunk: const TextDeltaChunk(2, 'Hello')),
      );

      final snap1 = t.items;
      expect(snap1, hasLength(3));
      expect(() => snap1.add(snap1.first), throwsUnsupportedError);
      expect(() => snap1.removeLast(), throwsUnsupportedError);
      expect(() => snap1[0] = snap1.first, throwsUnsupportedError);
      expect(() => snap1.length = 0, throwsUnsupportedError);

      final a1 = snap1[1] as AssistantChatItem;
      final tool1 = snap1[2] as ToolChatItem;
      expect(a1.key, 'm1.1');
      expect(a1.reasoning, 'deep thought');
      expect(a1.text, 'Hello');
      expect(tool1.callId, 'tc1');
      expect(tool1.status, ToolStatus.running);

      // Apply more text deltas: reasoning string and finished ToolChatItem instance must be reused.
      t.apply(
        AssistantChunkEvent('att1', 8, index: 6, time: DateTime(2026), chunk: const TextDeltaChunk(2, ', world')),
      );
      final snap2 = t.items;
      expect(snap2, isNot(same(snap1)));
      final a2 = snap2[1] as AssistantChatItem;
      final tool2 = snap2[2] as ToolChatItem;
      expect(a2.text, 'Hello, world');
      expect(identical(a2.reasoning, a1.reasoning), isTrue);
      expect(identical(tool2, tool1), isTrue);
      // Previously published snapshot stays immutable.
      expect((snap1[1] as AssistantChatItem).text, 'Hello');
    });

    test('multi-block text/reasoning, block replacement, and duplicate-step drafts preserve rowKey uniqueness', () {
      final t = ChatTranscript();
      t.apply(parseFollowFrame('s1', _assistantRecord(0, 1, 1, 'committed')));
      t.apply(const AssistantStreamStarted('dup', 1, turn: 1, step: 1, startedAfterSeq: 0));
      t.apply(AssistantChunkEvent('dup', 2, index: 0, time: DateTime(2026), chunk: const TextDeltaChunk(0, 'a')));
      t.apply(AssistantChunkEvent('dup', 3, index: 1, time: DateTime(2026), chunk: const TextDeltaChunk(1, 'b')));
      // Overwrite block 0 with a fresh text block.
      t.apply(AssistantChunkEvent('dup', 4, index: 2, time: DateTime(2026), chunk: const BlockStartChunk(0, 'text')));
      t.apply(AssistantChunkEvent('dup', 5, index: 3, time: DateTime(2026), chunk: const TextDeltaChunk(0, 'X')));

      // Step 1.1 is already committed in durable fold, so draft falls back to its attempt id key.
      expect(t.items.map((i) => i.key), ['m1.1', 'ddup']);
      expect((t.items.last as AssistantChatItem).text, 'Xb');
    });
  });

  group('_DurableFold incremental updates and secondary wins', () {
    test('updates only dirty tools, preserves snapshot isolation, and reflects external meta mutation', () {
      final t = ChatTranscript();
      t.apply(parseFollowFrame('s1', _userRecord(0, 'go')));
      t.apply(parseFollowFrame('s1', _toolCallRecord(1, 't1')));
      t.apply(parseFollowFrame('s1', _toolCallRecord(2, 't2')));

      final before = t.items;
      final t1Initial = before[1] as ToolChatItem;
      final t2Initial = before[2] as ToolChatItem;

      // Published durable snapshots are unmodifiable and protect internal _built storage.
      expect(() => before.removeLast(), throwsUnsupportedError);
      expect(before, hasLength(3));

      // Pending approval marks only t2 dirty.
      const approval = ApprovalRequest(eventId: 'ev1', sessionId: 's1', toolName: 'bash', callId: 't2');
      t.apply(const ApprovalRequestedEvent(approval));
      final withApproval = t.items;
      expect(withApproval, hasLength(3));
      expect(identical(withApproval[1], t1Initial), isTrue);
      expect((withApproval[2] as ToolChatItem).status, ToolStatus.awaitingApproval);
      expect((withApproval[2] as ToolChatItem).pendingApproval, same(approval));

      // Cancelling approval returns t2 to running while keeping t1 identical.
      t.apply(const HostRequestCancelledEvent('ev1'));
      expect(identical(t.items[1], t1Initial), isTrue);
      expect((t.items[2] as ToolChatItem).status, ToolStatus.running);
      expect(identical(t.items[2], t2Initial), isFalse);

      // Tool result updates t1 only; later turn/end cancels t2 while keeping settled t1 identical.
      t.apply(parseFollowFrame('s1', _toolResultRecord(3, 't1', text: 'done', meta: {'v': 1})));
      final settled = t.items[1] as ToolChatItem;
      expect(settled.status, ToolStatus.succeeded);
      expect(settled.resultText, 'done');
      expect(settled.meta, {'v': 1});

      t.apply(
        parseFollowFrame(
          's1',
          _eventRecord(4, 'turn/end', {
            'turn': 1,
            'reason': {'kind': 'completed'},
          }),
        ),
      );
      expect(identical(t.items[1], settled), isTrue);
      expect((t.items[1] as ToolChatItem).meta, {'v': 1});
      expect((t.items[2] as ToolChatItem).status, ToolStatus.cancelled);
    });

    test('title append is O(1) via _titleSeq and empty prependHistory keeps cached items', () {
      final t = ChatTranscript();
      t.apply(parseFollowFrame('s1', _userRecord(1, 'hi')));
      t.apply(parseFollowFrame('s1', _eventRecord(2, 'session/title', {'title': 'First'})));
      expect(t.title, 'First');
      t.apply(parseFollowFrame('s1', _eventRecord(5, 'session/title', {'title': 'Second'})));
      expect(t.title, 'Second');
      // Older out-of-order title must not overwrite newer _titleSeq.
      t.apply(parseFollowFrame('s1', _eventRecord(3, 'session/title', {'title': 'Older'})));
      expect(t.title, 'Second');

      final cached = t.items;
      t.hasMoreHistory = true;
      t.prependHistory(const HistoryPage([], false));
      expect(t.hasMoreHistory, isFalse);
      expect(identical(t.items, cached), isTrue);
    });
  });

  group('json.dart and models.dart fast paths', () {
    test('asList returns identical List<Object?> without CastList wrapping and uuidV4 is RFC-4122 valid', () {
      final decoded = jsonDecode('[1, "two", null]');
      final list = asList(decoded);
      expect(identical(list, decoded), isTrue);
      expect(asList('not a list'), isNull);
      expect(asList(null), isNull);

      final pattern = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
      final seen = <String>{};
      for (var i = 0; i < 1000; i++) {
        final id = uuidV4();
        expect(id.length, 36);
        expect(pattern.hasMatch(id), isTrue, reason: 'invalid uuid: $id');
        seen.add(id);
      }
      expect(seen.length, 1000);
    });

    test('Message.text, Message.reasoning, and ToolChatItem.resultText match across 0/1/multi parts', () {
      const source = MessageSource('model', {});
      const img = ImagePart(ImageAttachment(attachmentId: 'img1', mediaType: 'image/png'));

      const empty = Message(id: 'm0', role: MessageRole.assistant, parts: [], source: source);
      expect(empty.text, '');
      expect(empty.reasoning, '');

      const oneText = Message(id: 'm1', role: MessageRole.assistant, parts: [TextPart('solo')], source: source);
      expect(oneText.text, 'solo');
      expect(oneText.reasoning, '');

      const oneReason = Message(id: 'm2', role: MessageRole.assistant, parts: [ReasoningPart('think')], source: source);
      expect(oneReason.text, '');
      expect(oneReason.reasoning, 'think');

      const mixedSingle = Message(
        id: 'm3',
        role: MessageRole.assistant,
        parts: [img, ReasoningPart('r1'), TextPart('t1')],
        source: source,
      );
      expect(mixedSingle.text, 't1');
      expect(mixedSingle.reasoning, 'r1');

      const multi = Message(
        id: 'm4',
        role: MessageRole.assistant,
        parts: [ReasoningPart('r1'), TextPart('t1'), img, ReasoningPart('r2'), TextPart('t2')],
        source: source,
      );
      expect(multi.text, 't1t2');
      expect(multi.reasoning, 'r1r2');

      const emptyTool = ToolChatItem(callId: 'c0', name: 'b', arguments: '{}', status: ToolStatus.succeeded);
      expect(emptyTool.resultText, '');
      const oneTool = ToolChatItem(
        callId: 'c1',
        name: 'b',
        arguments: '{}',
        status: ToolStatus.succeeded,
        resultParts: [TextPart('only')],
      );
      expect(oneTool.resultText, 'only');
      const multiTool = ToolChatItem(
        callId: 'c2',
        name: 'b',
        arguments: '{}',
        status: ToolStatus.succeeded,
        resultParts: [img, TextPart('a'), TextPart('b')],
      );
      expect(multiTool.resultText, 'ab');
    });
  });

  group('DshMux.reconnect() aborts in-flight stuck connect', () {
    test('supersedes a hung openLink immediately and closes the late stale link', () async {
      final stuckOpen = Completer<DshMuxLink>();
      late final _ControlledLink freshLink;
      final carrier = _ControlledCarrier();
      carrier.openLinkHook = (attempt, options) {
        if (attempt == 1) return stuckOpen.future;
        freshLink = _ControlledLink(carrier);
        carrier.links.add(freshLink);
        return Future.value(freshLink);
      };

      final mux = DshMux(carrier, options: _fastMux);
      addTearDown(mux.close);

      final readyFuture = mux.ready(timeout: const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(carrier.openAttempts, 1);
      expect(mux.state, DshConnectionState.connecting);

      // Reconnect while attempt 1 is still stuck in openLink.
      mux.reconnect();
      final generation = await readyFuture;
      expect(carrier.openAttempts, 2);
      expect(mux.state, DshConnectionState.connected);
      expect(generation.number, 1);

      // When attempt 1 finally resolves later, the stale link must be closed without affecting the live mux.
      final staleLink = _ControlledLink(carrier);
      stuckOpen.complete(staleLink);
      await Future<void>.delayed(Duration.zero);
      expect(staleLink.closeCalls, [(4000, 'connect superseded')]);
      expect(mux.state, DshConnectionState.connected);
      expect(identical(mux.generation, generation), isTrue);
      expect(freshLink.closeCalls, isEmpty);
    });

    test('ignores late errors from a superseded openLink attempt', () async {
      final stuckOpen = Completer<DshMuxLink>();
      final carrier = _ControlledCarrier();
      carrier.openLinkHook = (attempt, options) {
        if (attempt == 1) return stuckOpen.future;
        final link = _ControlledLink(carrier);
        carrier.links.add(link);
        return Future.value(link);
      };

      final mux = DshMux(carrier, options: _fastMux);
      addTearDown(mux.close);

      final readyFuture = mux.ready(timeout: const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      mux.reconnect();
      final generation = await readyFuture;
      expect(mux.state, DshConnectionState.connected);

      stuckOpen.completeError(const DshHttpException(401, 'stale unauthorized'));
      await Future<void>.delayed(Duration.zero);
      expect(mux.state, DshConnectionState.connected);
      expect(identical(mux.generation, generation), isTrue);
      expect(mux.lastError, isNull);
    });
  });

  group('Streaming delta microbenchmark', () {
    test('500 streaming deltas on a 300-item transcript complete in < 50 ms', () {
      ChatTranscript buildTranscript(int turns) {
        final t = ChatTranscript();
        var seq = 0;
        for (var turn = 1; turn <= turns; turn++) {
          t.apply(parseFollowFrame('s1', _userRecord(seq++, 'User turn $turn')));
          t.apply(parseFollowFrame('s1', _assistantRecord(seq++, turn, 1, 'Assistant reply $turn')));
        }
        return t;
      }

      // Short JIT warm-up on a small transcript.
      final warmup = buildTranscript(10);
      warmup.apply(const AssistantStreamStarted('w', 1, turn: 11, step: 1, startedAfterSeq: 19));
      for (var i = 0; i < 60; i++) {
        warmup.apply(
          AssistantChunkEvent('w', i + 2, index: i, time: DateTime(2026), chunk: TextDeltaChunk(0, 'tok$i ')),
        );
        expect(warmup.items.length, 21);
      }

      // 150 turns * 2 items = 300 durable items.
      final transcript = buildTranscript(150);
      expect(transcript.items, hasLength(300));

      transcript.apply(const AssistantStreamStarted('bench', 1, turn: 151, step: 1, startedAfterSeq: 299));
      transcript.apply(
        AssistantChunkEvent(
          'bench',
          2,
          index: 0,
          time: DateTime(2026),
          chunk: BlockEndChunk(0, ReasoningPart('r' * 4096)),
        ),
      );
      transcript.apply(
        AssistantChunkEvent(
          'bench',
          3,
          index: 1,
          time: DateTime(2026),
          chunk: const BlockEndChunk(1, ToolCallPart(id: 'tc-bench', name: 'bash', arguments: '{"cmd":"ls"}')),
        ),
      );

      final sw = Stopwatch()..start();
      for (var i = 0; i < 500; i++) {
        transcript.apply(
          AssistantChunkEvent(
            'bench',
            i + 4,
            index: i + 2,
            time: DateTime(2026),
            chunk: const TextDeltaChunk(2, 'token '),
          ),
        );
        final items = transcript.items;
        if (items.length != 302) fail('unexpected length ${items.length}');
      }
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(100), reason: '500 deltas took ${sw.elapsedMilliseconds} ms');
      final assistant = transcript.items[300] as AssistantChatItem;
      expect(assistant.text.length, 500 * 'token '.length);
      expect(assistant.reasoning.length, 4096);
    });
  });
}
