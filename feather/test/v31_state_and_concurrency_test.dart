import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/ssh_tunnel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mock_dsh_server.dart';

// -----------------------------------------------------------------------------
// Deterministic test doubles
// -----------------------------------------------------------------------------

class _IdleRuntimeBridge implements FeatherRuntimeBridge {
  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => RuntimeStatus.initial();

  @override
  Future<RuntimeStatus> installAndStart() async => RuntimeStatus.initial();

  @override
  Future<RuntimeStatus> start() async => RuntimeStatus.initial();

  @override
  Future<RuntimeStatus> stop() async => RuntimeStatus.initial();

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async => const <String>[];

  @override
  Future<RuntimeStatus> uninstall() async => RuntimeStatus.initial();

  Future<void> dispose() => _controller.close();
}

class _FixedConnectionController extends ConnectionController {
  _FixedConnectionController(this._initial);

  final FeatherConnectionState _initial;

  @override
  FeatherConnectionState build() => _initial;
}

class _FakeNetworkMonitor extends FeatherNetworkMonitor {
  final StreamController<bool> _changes = StreamController<bool>.broadcast();

  @override
  Stream<bool> get networkChanges => _changes.stream;

  void emit(bool available) {
    if (!_changes.isClosed) _changes.add(available);
  }

  Future<void> dispose() => _changes.close();
}

class _ScriptedMuxLink implements DshMuxLink {
  _ScriptedMuxLink(this.carrier);

  final _ScriptedCarrier carrier;
  late DshMuxFrameHandler onFrame;
  late DshMuxLossHandler onLost;
  String? eventsStreamId;

  void item(String streamId, Object? value) {
    onFrame(<String, Object?>{'type': 'item', 'streamId': streamId, 'value': value});
  }

  void emitHostEvent(Map<String, Object?> value) {
    final id = eventsStreamId;
    if (id == null) return;
    item(id, value);
  }

  void ready() {
    final id = eventsStreamId;
    if (id == null) return;
    item(id, <String, Object?>{
      'type': 'ready',
      'clientId': 'v31-client-${++carrier.readyCount}',
      'host': <String, Object?>{'home': '/home/test'},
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
      scheduleMicrotask(ready);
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
  Future<void> close(int code, String reason) async {}
}

class _ScriptedCarrier extends DshCarrier {
  final Map<String, FutureOr<RpcResult> Function(Map<String, Object?> args)> handlers =
      <String, FutureOr<RpcResult> Function(Map<String, Object?> args)>{};
  void Function(_ScriptedMuxLink link, String streamId, String endpoint, Map<String, Object?> payload)? onOpen;
  int readyCount = 0;
  _ScriptedMuxLink? latestLink;

  @override
  String get kind => 'scripted';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    final handler = handlers[endpoint];
    if (handler != null) return handler(args);
    return const RpcError(DshRemoteException('gateway/not-found', 'unhandled test endpoint'));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async => latestLink = _ScriptedMuxLink(this);

  @override
  Future<void> close() async {}
}

class _TwoPhaseSecretStore implements FeatherSecretStore {
  _TwoPhaseSecretStore({
    required this.plaintextByCipher,
    required this.gatedCiphers,
    required this.gate,
  });

  final Map<String, String> plaintextByCipher;
  final Set<String> gatedCiphers;
  final Completer<void> gate;
  final List<String> decryptOrder = <String>[];

  @override
  Future<String> encryptSecret(String plaintext) async =>
      '${FeatherSecretStore.encryptedPrefix}enc:$plaintext';

  @override
  Future<String?> decryptSecret(String stored) async {
    if (!FeatherSecretStore.isEncrypted(stored)) return stored;
    decryptOrder.add(stored);
    if (gatedCiphers.contains(stored)) {
      await gate.future;
    }
    return plaintextByCipher[stored];
  }

  @override
  Future<String?> decryptNullable(String? stored) async {
    if (stored == null || stored.isEmpty) return stored;
    return decryptSecret(stored);
  }
}

class _FakeSshTunnel implements FeatherSshTunnel {
  _FakeSshTunnel(this.localBaseUri, {this.alive = true});

  @override
  final Uri localBaseUri;

  bool alive;
  bool _closed = false;
  final Completer<void> _done = Completer<void>();

  @override
  int get localPort => localBaseUri.port;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> get done => _done.future;

  @override
  int get activeBridgeCountForTest => 0;

  @override
  Future<bool> probeAlive({Duration timeout = const Duration(seconds: 3)}) async => !_closed && alive;

  @override
  Future<void> close() async {
    _closed = true;
    if (!_done.isCompleted) _done.complete();
  }
}

class _RecordingSink implements StreamSink<List<int>> {
  final BytesBuilder received = BytesBuilder(copy: false);
  int receivedBytes = 0;
  int closeCalls = 0;
  final Completer<void> closed = Completer<void>();

  @override
  void add(List<int> event) {
    if (closed.isCompleted) {
      throw StateError('Cannot add after sink closed');
    }
    received.add(event);
    receivedBytes += event.length;
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) => throw UnimplementedError();

  @override
  Future<void> close() {
    closeCalls++;
    if (!closed.isCompleted) closed.complete();
    return closed.future;
  }

  @override
  Future<void> get done => closed.future;
}

class _FakeForwardChannel implements SSHForwardChannel {
  _FakeForwardChannel({this.onFlush, this.onWaitForWritable});

  final Future<void> Function(int flushNumber)? onFlush;
  final Future<void> Function(int callNumber, int maxBufferedBytes)? onWaitForWritable;
  final StreamController<Uint8List> remoteController = StreamController<Uint8List>();
  final _RecordingSink recordingSink = _RecordingSink();
  final Completer<void> doneCompleter = Completer<void>();
  int flushCalls = 0;
  int waitForWritableCalls = 0;
  int? lastMaxBufferedBytes;
  bool destroyed = false;

  @override
  Stream<Uint8List> get stream => remoteController.stream;

  @override
  StreamSink<List<int>> get sink => recordingSink;

  @override
  Future<void> get done => doneCompleter.future;

  @override
  Future<void> waitForWritable({int maxBufferedBytes = 256 * 1024}) async {
    final callNo = ++waitForWritableCalls;
    lastMaxBufferedBytes = maxBufferedBytes;
    final hook = onWaitForWritable;
    if (hook != null) {
      await hook(callNo, maxBufferedBytes);
    }
  }

  @override
  Future<void> flush() async {
    final callNo = ++flushCalls;
    final hook = onFlush;
    if (hook != null) {
      await hook(callNo);
    }
  }

  @override
  Future<void> close() async {
    await recordingSink.close();
    if (!doneCompleter.isCompleted) doneCompleter.complete();
  }

  @override
  void destroy() {
    destroyed = true;
    if (!remoteController.isClosed) {
      unawaited(remoteController.close());
    }
    if (!recordingSink.closed.isCompleted) {
      unawaited(recordingSink.close());
    }
    if (!doneCompleter.isCompleted) doneCompleter.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSshClient implements SSHClient {
  _FakeSshClient(this._channelFactory);

  final Future<SSHForwardChannel> Function() _channelFactory;
  final Completer<void> _done = Completer<void>();
  bool _closed = false;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> get done => _done.future;

  @override
  Future<SSHForwardChannel> forwardLocal(
    String remoteHost,
    int remotePort, {
    String localHost = 'localhost',
    int localPort = 0,
  }) => _channelFactory();

  @override
  Future<void> close() async {
    _closed = true;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const MuxOptions _fastMuxOptions = MuxOptions(
  readyTimeout: Duration(seconds: 2),
  retryCaps: <Duration>[Duration(milliseconds: 15)],
);

Map<String, Object?> _snapshotFrame({
  required String sessionId,
  required int cursor,
  required List<Map<String, Object?>> records,
}) => <String, Object?>{
  'type': 'snapshot',
  'header': <String, Object?>{'id': sessionId, 'version': 4, 'createdAt': 1700000000000},
  'cursor': cursor,
  'records': records,
  'hasMore': false,
  'projections': <String, Object?>{'asOfSeq': cursor, 'values': const <String, Object?>{}},
  'assistantStream': const <String, Object?>{'revision': 0},
};

Map<String, Object?> _logRecord(int seq, String type, Map<String, Object?> data) => <String, Object?>{
  'type': 'event',
  'event': <String, Object?>{
    'seq': seq,
    'time': 1700000000000 + seq * 10,
    'type': type,
    'data': data,
  },
};

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason ?? 'Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChatController buffered delta flush, cache ownership & concurrency guards', () {
    test('buffered streaming deltas are NOT dropped when a no-op event arrives during active _flushTimer', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _IdleRuntimeBridge();
      addTearDown(bridge.dispose);

      String? followStreamId;
      _ScriptedMuxLink? followLink;
      final followReady = Completer<void>();

      // Seed 200 settled items so computeChatCoalesceDelay(200) == 120ms, giving a
      // wide deterministic window while _flushTimer is active before expiring.
      final seedRecords = <Map<String, Object?>>[
        for (var i = 1; i <= 200; i++)
          _logRecord(i, 'user/message', <String, Object?>{
            'id': 'u$i',
            'role': 'user',
            'source': const <String, Object?>{'kind': 'user'},
            'content': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'History prompt $i'},
            ],
          }),
        _logRecord(201, 'turn/start', const <String, Object?>{'turn': 201}),
      ];

      final carrier = _ScriptedCarrier();
      carrier.handlers['session/modelCatalog'] = (_) => const RpcOk(<String, Object?>{
        'groups': <Object?>[],
        'routableProviders': <Object?>[],
      });
      carrier.handlers['session/list'] = (_) => const RpcOk(<String, Object?>{'items': <Object?>[]});
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        followLink = link;
        followStreamId = streamId;
        link.item(
          streamId,
          _snapshotFrame(
            sessionId: 's-delta',
            cursor: 201,
            records: seedRecords,
          ),
        );
        if (!followReady.isCompleted) followReady.complete();
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
          connectionProvider.overrideWith(
            () => _FixedConnectionController(
              FeatherConnectionState(
                phase: ConnectionPhase.connected,
                host: HostProfile.local,
                client: client,
                muxState: DshConnectionState.connected,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeSessionIdProvider.notifier).select('s-delta');
      container.read(chatProvider);
      await followReady.future;
      await _waitUntil(() => container.read(chatProvider).running && container.read(chatProvider).items.length == 200);

      // Start streaming draft and send two deltas (arms 120ms _flushTimer).
      followLink!.item(followStreamId!, const <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'start',
          'attemptId': 'att-flush',
          'revision': 1,
          'turn': 201,
          'step': 1,
          'startedAfterSeq': 201,
        },
      });
      followLink!.item(followStreamId!, const <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': 'att-flush',
          'revision': 2,
          'index': 0,
          'time': 1700000001000,
          'chunk': <String, Object?>{'type': 'text-delta', 'index': 0, 'text': 'Never '},
        },
      });
      followLink!.item(followStreamId!, const <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': 'att-flush',
          'revision': 3,
          'index': 1,
          'time': 1700000001005,
          'chunk': <String, Object?>{'type': 'text-delta', 'index': 0, 'text': 'dropped!'},
        },
      });

      // Confirm deltas are currently buffered inside the 120ms _flushTimer.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(container.read(chatProvider).liveStreamingItem, isNull);

      // Deliver a non-delta no-op UnknownFrameEvent (transcript.apply returns false)
      // while _flushTimer is still active.
      followLink!.item(followStreamId!, const <String, Object?>{
        'type': 'future-noop-frame',
      });

      // Buffered deltas must be flushed IMMEDIATELY (well before 120ms) rather than dropped!
      await _waitUntil(
        () => container.read(chatProvider).liveStreamingItem?.text == 'Never dropped!',
        timeout: const Duration(milliseconds: 80),
        reason: 'Buffered deltas must be flushed when a no-op event arrives during _flushTimer',
      );

      // Repeat with a third delta followed by a non-visual durable event (StepEndedEvent).
      followLink!.item(followStreamId!, const <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': 'att-flush',
          'revision': 4,
          'index': 2,
          'time': 1700000001010,
          'chunk': <String, Object?>{'type': 'text-delta', 'index': 0, 'text': ' Still live.'},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(container.read(chatProvider).liveStreamingItem?.text, 'Never dropped!');

      followLink!.item(followStreamId!, _logRecord(202, 'step/end', const <String, Object?>{'turn': 201, 'step': 1}));

      await _waitUntil(
        () => container.read(chatProvider).liveStreamingItem?.text == 'Never dropped! Still live.',
        timeout: const Duration(milliseconds: 80),
        reason: 'Buffered deltas must flush when non-visual StepEndedEvent arrives during _flushTimer',
      );
    });

    test('regenerateLastTurn double-tap guard prevents duplicate attachment fetch and fork', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _IdleRuntimeBridge();
      addTearDown(bridge.dispose);

      final attachmentGate = Completer<void>();
      final attachmentStarted = Completer<void>();
      var attachmentCalls = 0;
      var forkCalls = 0;
      var promptCalls = 0;

      final carrier = _ScriptedCarrier();
      carrier.handlers['session/modelCatalog'] = (_) => const RpcOk(<String, Object?>{
        'groups': <Object?>[],
        'routableProviders': <Object?>[],
      });
      carrier.handlers['session/list'] = (_) => const RpcOk(<String, Object?>{'items': <Object?>[]});
      carrier.handlers['session/attachment'] = (args) async {
        attachmentCalls++;
        if (!attachmentStarted.isCompleted) attachmentStarted.complete();
        await attachmentGate.future;
        return RpcOk(<String, Object?>{
          'attachment': <String, Object?>{
            'attachmentId': 'img-1',
            'mediaType': 'image/png',
            'name': 'shot.png',
          },
          'data': base64Encode(Uint8List.fromList(const <int>[137, 80, 78, 71])),
        });
      };
      carrier.handlers['session/fork'] = (_) {
        forkCalls++;
        return const RpcOk(<String, Object?>{'sessionId': 's-forked-1'});
      };
      carrier.handlers['session/projections'] = (_) => const RpcOk(<String, Object?>{
        'projections': <String, Object?>{'asOfSeq': 0, 'values': <String, Object?>{}},
      });
      carrier.handlers['session/prompt'] = (_) {
        promptCalls++;
        return const RpcOk(<String, Object?>{'ok': true});
      };
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        final args = payload['args'] as Map<Object?, Object?>?;
        final request = args?['request'] as Map<Object?, Object?>?;
        final address = request?['address'] as Map<Object?, Object?>?;
        final sid = address?['sessionId'] as String? ?? 's-regen';
        if (sid == 's-regen') {
          link.item(
            streamId,
            _snapshotFrame(
              sessionId: sid,
              cursor: 4,
              records: <Map<String, Object?>>[
                _logRecord(0, 'model/selection', const <String, Object?>{
                  'provider': 'deepseek',
                  'model': 'deepseek-chat',
                }),
                _logRecord(1, 'turn/start', const <String, Object?>{'turn': 1}),
                _logRecord(2, 'user/message', <String, Object?>{
                  'id': 'u2',
                  'role': 'user',
                  'source': const <String, Object?>{'kind': 'user'},
                  'content': <Map<String, Object?>>[
                    const <String, Object?>{'type': 'text', 'text': 'Describe this image'},
                    const <String, Object?>{
                      'type': 'image',
                      'attachment': <String, Object?>{
                        'attachmentId': 'img-1',
                        'mediaType': 'image/png',
                        'name': 'shot.png',
                      },
                    },
                  ],
                }),
                _logRecord(3, 'assistant/message', const <String, Object?>{
                  'turn': 1,
                  'step': 1,
                  'message': <String, Object?>{
                    'id': 'a3',
                    'role': 'assistant',
                    'source': <String, Object?>{'kind': 'model', 'model': 'deepseek-chat'},
                    'content': <Map<String, Object?>>[
                      <String, Object?>{'type': 'text', 'text': 'Old answer'},
                    ],
                  },
                }),
                _logRecord(4, 'turn/end', const <String, Object?>{
                  'turn': 1,
                  'reason': <String, Object?>{'kind': 'completed'},
                }),
              ],
            ),
          );
        } else {
          link.item(streamId, _snapshotFrame(sessionId: sid, cursor: 0, records: const <Map<String, Object?>>[]));
        }
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
          connectionProvider.overrideWith(
            () => _FixedConnectionController(
              FeatherConnectionState(
                phase: ConnectionPhase.connected,
                host: HostProfile.local,
                client: client,
                muxState: DshConnectionState.connected,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeSessionIdProvider.notifier).select('s-regen');
      container.read(chatProvider);
      await _waitUntil(() => container.read(chatProvider).items.length == 2);

      final chatNotifier = container.read(chatProvider.notifier);
      final firstRegen = chatNotifier.regenerateLastTurn();
      await attachmentStarted.future;

      // Second concurrent tap AND concurrent branchFromItem must be ignored while downloading attachments.
      final secondRegen = chatNotifier.regenerateLastTurn();
      final blockedBranch = await chatNotifier.branchFromItem(container.read(chatProvider).items.last);
      expect(blockedBranch, isNull);

      attachmentGate.complete();
      await Future.wait<void>(<Future<void>>[firstRegen, secondRegen]);

      expect(attachmentCalls, 1);
      expect(forkCalls, 1);
      expect(promptCalls, 1);
      expect(container.read(activeSessionIdProvider), 's-forked-1');
    });

    test('preview flush cannot resurrect deleted/archived session preview or snippet', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _IdleRuntimeBridge();
      addTearDown(bridge.dispose);

      final carrier = _ScriptedCarrier();
      carrier.handlers['session/modelCatalog'] = (_) => const RpcOk(<String, Object?>{
        'groups': <Object?>[],
        'routableProviders': <Object?>[],
      });
      carrier.handlers['session/list'] = (_) => const RpcOk(<String, Object?>{'items': <Object?>[]});
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        link.item(
          streamId,
          _snapshotFrame(
            sessionId: 's-delete-race',
            cursor: 2,
            records: <Map<String, Object?>>[
              _logRecord(1, 'user/message', const <String, Object?>{
                'id': 'u1',
                'role': 'user',
                'source': <String, Object?>{'kind': 'user'},
                'content': <Map<String, Object?>>[
                  <String, Object?>{'type': 'text', 'text': 'Secret prompt to delete'},
                ],
              }),
              _logRecord(2, 'assistant/message', const <String, Object?>{
                'turn': 1,
                'step': 1,
                'message': <String, Object?>{
                  'id': 'a2',
                  'role': 'assistant',
                  'source': <String, Object?>{'kind': 'model', 'model': 'm'},
                  'content': <Map<String, Object?>>[
                    <String, Object?>{'type': 'text', 'text': 'Secret reply to delete'},
                  ],
                },
              }),
            ],
          ),
        );
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
          connectionProvider.overrideWith(
            () => _FixedConnectionController(
              FeatherConnectionState(
                phase: ConnectionPhase.connected,
                host: HostProfile.local,
                client: client,
                muxState: DshConnectionState.connected,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeSessionIdProvider.notifier).select('s-delete-race');
      container.read(chatProvider);
      await _waitUntil(() => container.read(chatProvider).items.length == 2);

      // Ordering 1: flushCacheNow starts first, then delete races concurrently.
      final chatNotifier = container.read(chatProvider.notifier);
      final flushFirst = chatNotifier.flushCacheNow();
      final deleteSecond = removeCachedPreviewSnippets(
        prefs,
        HostProfile.localId,
        const <String>{'s-delete-race'},
      );
      await Future.wait<void>(<Future<void>>[flushFirst, deleteSecond]);

      expect(prefs.getString('feather.cache.chat_preview.v1.local'), isNull);
      expect(loadCachedPreviewSnippets(prefs, HostProfile.localId).containsKey('s-delete-race'), isFalse);

      // Ordering 2: switch session (schedules preview save), then delete BEFORE flushCacheNow.
      container.read(activeSessionIdProvider.notifier).select(null);
      final deleteFirst = removeCachedPreviewSnippets(
        prefs,
        HostProfile.localId,
        const <String>{'s-delete-race'},
      );
      final flushSecond = chatNotifier.flushCacheNow();
      await Future.wait<void>(<Future<void>>[deleteFirst, flushSecond]);

      expect(prefs.getString('feather.cache.chat_preview.v1.local'), isNull);
      expect(loadCachedPreviewSnippets(prefs, HostProfile.localId).containsKey('s-delete-race'), isFalse);
    });

    test('_takeCachedSession detaches active transcript from _memoryCache and updates byte accounting', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _IdleRuntimeBridge();
      addTearDown(bridge.dispose);

      final carrier = _ScriptedCarrier();
      carrier.handlers['session/modelCatalog'] = (_) => const RpcOk(<String, Object?>{
        'groups': <Object?>[],
        'routableProviders': <Object?>[],
      });
      carrier.handlers['session/list'] = (_) => const RpcOk(<String, Object?>{'items': <Object?>[]});
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        final args = payload['args'] as Map<Object?, Object?>?;
        final request = args?['request'] as Map<Object?, Object?>?;
        final address = request?['address'] as Map<Object?, Object?>?;
        final sid = address?['sessionId'] as String? ?? 'unknown';
        link.item(
          streamId,
          _snapshotFrame(
            sessionId: sid,
            cursor: 2,
            records: <Map<String, Object?>>[
              _logRecord(1, 'tool/call', const <String, Object?>{
                'turn': 1,
                'step': 1,
                'callId': 'c1',
                'name': 'read_file',
                'arguments': '{"path":"a.txt"}',
              }),
              _logRecord(2, 'tool/result', <String, Object?>{
                'turn': 1,
                'step': 1,
                'message': <String, Object?>{
                  'id': 'tr2',
                  'role': 'tool',
                  'toolCallId': 'c1',
                  'source': const <String, Object?>{'kind': 'tool'},
                  'content': <Map<String, Object?>>[
                    <String, Object?>{'type': 'text', 'text': 'part1-' * 500},
                    <String, Object?>{'type': 'text', 'text': 'part2-' * 500},
                  ],
                },
              }),
            ],
          ),
        );
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
          connectionProvider.overrideWith(
            () => _FixedConnectionController(
              FeatherConnectionState(
                phase: ConnectionPhase.connected,
                host: HostProfile.local,
                client: client,
                muxState: DshConnectionState.connected,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final active = container.read(activeSessionIdProvider.notifier);
      final chat = container.read(chatProvider.notifier);

      active.select('sess-a');
      container.read(chatProvider);
      await _waitUntil(() => container.read(chatProvider).sessionId == 'sess-a' && container.read(chatProvider).items.length == 1);
      expect(chat.memoryCacheCount, 0);
      expect(chat.memoryCacheBytes, 0);

      // Switching to sess-b stashes sess-a (including multi-part ToolChatItem resultParts + log estimate).
      active.select('sess-b');
      await _waitUntil(() => container.read(chatProvider).sessionId == 'sess-b' && container.read(chatProvider).items.length == 1);
      expect(chat.memoryCacheCount, 1);
      final bytesForA = chat.memoryCacheBytes;
      expect(bytesForA, greaterThan(4096 + 6000 * 4));

      // Switching back to sess-a takes ownership out of _memoryCache (stashing sess-b only).
      active.select('sess-a');
      await _waitUntil(() => container.read(chatProvider).sessionId == 'sess-a');
      expect(chat.memoryCacheCount, 1);
      expect(chat.memoryCacheBytes, bytesForA);
    });
  });

  group('ConnectionController SSH recovery & preserveBackoff', () {
    test('onAppPaused + onAppResumed + dead-probe recovery preserves SSH reconnect backoff instead of stranding', () async {
      await runWithRealLoopbackHttp(() async {
        final dshServer = await MockDshServer.start(launchToken: 'tok-v31-ssh');
        addTearDown(dshServer.close);
        dshServer.expectedHostHeader = '127.0.0.1:${dshServer.port}';

        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _IdleRuntimeBridge();
        addTearDown(bridge.dispose);
        final netMonitor = _FakeNetworkMonitor();
        addTearDown(netMonitor.dispose);

        var openCalls = 0;
        var failNextTunnel = false;
        _FakeSshTunnel? currentTunnel;

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            secureStorageProvider.overrideWithValue(const FeatherSecureStorage()),
            runtimeBridgeProvider.overrideWithValue(bridge),
            networkMonitorProvider.overrideWithValue(netMonitor),
            connectionProvider.overrideWith(
              () => ConnectionController(
                sshTunnelOpener: (host, _, _) async {
                  openCalls++;
                  if (failNextTunnel) {
                    throw const SocketException('Simulated transient SSH disconnect');
                  }
                  return currentTunnel = _FakeSshTunnel(dshServer.baseUri, alive: true);
                },
              ),
            ),
          ],
        );
        addTearDown(() async {
          await container.read(connectionProvider.notifier).disconnect();
          container.dispose();
        });

        final sshHost = HostProfile(
          id: 'ssh-recovery-host',
          name: 'Recovery Box',
          kind: HostKind.sshTunnel,
          sshHost: '127.0.0.1',
          sshPort: 2222,
          sshUsername: 'alice',
          sshPassword: 'pw',
          remotePort: dshServer.port,
          remoteToken: dshServer.launchToken,
        );
        await container.read(hostsProvider.notifier).saveHost(sshHost);
        await container.read(hostsProvider.notifier).selectHost(sshHost.id);

        container.read(connectionProvider);
        await _waitUntil(
          () => container.read(connectionProvider).isConnected,
          reason: 'Initial SSH connection should succeed',
        );
        expect(openCalls, 1);
        expect(dshServer.wsUpgradeCount, 1);

        // Simulate app pause, silently dead SSH tunnel, and transient failure on resume.
        final connNotifier = container.read(connectionProvider.notifier);
        connNotifier.onAppPaused();
        currentTunnel!.alive = false;
        failNextTunnel = true;

        await connNotifier.onAppResumed();

        // Must enter SSH auto-reconnect backoff (connecting/reconnecting 1/5), NOT strand in error!
        final afterDeadProbe = container.read(connectionProvider);
        expect(openCalls, 2);
        expect(afterDeadProbe.phase, ConnectionPhase.connecting);
        expect(afterDeadProbe.muxState, DshConnectionState.reconnecting);
        expect(afterDeadProbe.errorMessage, contains('reconnecting (1/5)'));

        // Allow the scheduled 1s backoff timer to succeed and verify automatic recovery!
        failNextTunnel = false;
        await _waitUntil(
          () => container.read(connectionProvider).isConnected,
          timeout: const Duration(seconds: 4),
          reason: 'Scheduled SSH reconnect timer should automatically recover to connected',
        );
        expect(openCalls, 3);

        // Also verify network handoff recovery preserves SSH reconnect backoff on transient failure.
        currentTunnel!.alive = false;
        failNextTunnel = true;
        netMonitor.emit(true);
        await _waitUntil(
          () =>
              openCalls == 4 &&
              container.read(connectionProvider).phase == ConnectionPhase.connecting &&
              container.read(connectionProvider).muxState == DshConnectionState.reconnecting,
          reason: 'Network handoff dead-probe recovery must schedule SSH reconnect backoff',
        );
        expect(container.read(connectionProvider).errorMessage, contains('reconnecting (1/5)'));
      });
    });
  });

  group('HostsController two-phase active-host-first secret hydration', () {
    test('hydrates and connects active host immediately while slow inactive hosts hydrate in background', () async {
      await runWithRealLoopbackHttp(() async {
        final dshServer = await MockDshServer.start(launchToken: 'tok-active-fast');
        addTearDown(dshServer.close);

        const activeCipher = '${FeatherSecretStore.encryptedPrefix}active-cipher';
        const slowCipher1 = '${FeatherSecretStore.encryptedPrefix}slow-cipher-1';
        const slowCipher2 = '${FeatherSecretStore.encryptedPrefix}slow-cipher-2';

        SharedPreferences.setMockInitialValues(<String, Object>{
          'feather.hosts.v1': jsonEncode(<Map<String, Object?>>[
            HostProfile(
              id: 'h-slow-1',
              name: 'Slow One',
              kind: HostKind.directHttp,
              url: 'http://127.0.0.1:19991',
              token: slowCipher1,
            ).toJson(),
            HostProfile(
              id: 'h-active',
              name: 'Active Fast',
              kind: HostKind.directHttp,
              url: dshServer.baseUri.toString(),
              token: activeCipher,
            ).toJson(),
            HostProfile(
              id: 'h-slow-2',
              name: 'Slow Two',
              kind: HostKind.directHttp,
              url: 'http://127.0.0.1:19992',
              token: slowCipher2,
            ).toJson(),
          ]),
          'feather.active_host_id.v1': 'h-active',
        });
        final prefs = await SharedPreferences.getInstance();
        final bridge = _IdleRuntimeBridge();
        addTearDown(bridge.dispose);

        final inactiveGate = Completer<void>();
        final store = _TwoPhaseSecretStore(
          plaintextByCipher: <String, String>{
            activeCipher: dshServer.launchToken,
            slowCipher1: 'tok-slow-1',
            slowCipher2: 'tok-slow-2',
          },
          gatedCiphers: const <String>{slowCipher1, slowCipher2},
          gate: inactiveGate,
        );

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            secureStorageProvider.overrideWithValue(store),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(container.dispose);

        expect(container.read(hostsProvider).secretsHydrated, isFalse);
        expect(container.read(hostsProvider).activeHostHydrated, isFalse);

        // Start ConnectionController immediately on cold start.
        container.read(connectionProvider);

        // Phase 1: active host decrypts & emits immediately, and ConnectionController connects
        // BEFORE inactiveGate is released!
        await _waitUntil(
          () => container.read(connectionProvider).isConnected,
          reason: 'ConnectionController must connect in Phase 1 while inactive hosts are still decrypting',
        );

        final phase1Hosts = container.read(hostsProvider);
        expect(store.decryptOrder.first, activeCipher);
        expect(phase1Hosts.activeHostHydrated, isTrue);
        expect(phase1Hosts.secretsHydrated, isFalse);
        expect(phase1Hosts.activeHost.token, dshServer.launchToken);
        expect(phase1Hosts.unhydratedHostIds, containsAll(<String>['h-slow-1', 'h-slow-2']));

        final phase1Client = container.read(connectionProvider).client;
        final upgradesAfterPhase1 = dshServer.wsUpgradeCount;

        // Phase 2: release slow inactive hosts -> secretsHydrated becomes true with ZERO reconnects.
        inactiveGate.complete();
        await _waitUntil(
          () => container.read(hostsProvider).secretsHydrated,
          reason: 'Phase 2 should complete hydrating remaining inactive hosts',
        );

        final phase2Hosts = container.read(hostsProvider);
        expect(phase2Hosts.unhydratedHostIds, isEmpty);
        expect(phase2Hosts.hosts.firstWhere((h) => h.id == 'h-slow-1').token, 'tok-slow-1');
        expect(phase2Hosts.hosts.firstWhere((h) => h.id == 'h-slow-2').token, 'tok-slow-2');
        expect(identical(container.read(connectionProvider).client, phase1Client), isTrue);
        expect(dshServer.wsUpgradeCount, upgradesAfterPhase1);
      });
    });
  });

  group('SessionsController overlapping refresh race & index-0 fast-path', () {
    test('out-of-order overlapping refresh() calls cannot clobber newer state or set stale errors', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _IdleRuntimeBridge();
      addTearDown(bridge.dispose);

      var baselineCalls = 0;
      var armed = false;
      var scriptedCall = 0;
      final call1Gate = Completer<void>();
      final call1Started = Completer<void>();
      final call3Gate = Completer<void>();
      final call3Started = Completer<void>();

      Map<String, Object?> summaryJson(String id, int updatedMs, {String? title}) => <String, Object?>{
        'sessionId': id,
        'updatedAt': updatedMs,
        'running': false,
        'blank': false,
        'agentAvailable': true,
        'projections': <String, Object?>{
          'asOfSeq': 1,
          'values': <String, Object?>{'title': ?title},
        },
      };

      final carrier = _ScriptedCarrier();
      carrier.handlers['session/list'] = (_) async {
        if (!armed) {
          baselineCalls++;
          // Initial build + HostReadyEvent baseline refreshes return empty immediately.
          return const RpcOk(<String, Object?>{'items': <Object?>[]});
        }
        final n = ++scriptedCall;
        if (n == 1) {
          if (!call1Started.isCompleted) call1Started.complete();
          await call1Gate.future;
          return RpcOk(<String, Object?>{
            'items': <Map<String, Object?>>[summaryJson('s-stale', 1000, title: 'Stale')],
          });
        }
        if (n == 2) {
          return RpcOk(<String, Object?>{
            'items': <Map<String, Object?>>[
              summaryJson('s-fresh-2', 3000, title: 'Fresh 2'),
              summaryJson('s-fresh-1', 2000, title: 'Fresh 1'),
            ],
          });
        }
        if (n == 3) {
          if (!call3Started.isCompleted) call3Started.complete();
          await call3Gate.future;
          return const RpcError(DshRemoteException('stale/error', 'Old refresh failed'));
        }
        return RpcOk(<String, Object?>{
          'items': <Map<String, Object?>>[summaryJson('s-final', 4000, title: 'Final')],
        });
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
          connectionProvider.overrideWith(
            () => _FixedConnectionController(
              FeatherConnectionState(
                phase: ConnectionPhase.connected,
                host: HostProfile.local,
                client: client,
                muxState: DshConnectionState.connected,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(sessionsProvider);
      await _waitUntil(
        () =>
            baselineCalls >= 2 &&
            carrier.latestLink != null &&
            client.mux.state == DshConnectionState.connected &&
            !container.read(sessionsProvider).loading,
        reason: 'Initial build + HostReadyEvent baseline refreshes should settle before scripted race',
      );
      armed = true;

      final notifier = container.read(sessionsProvider.notifier);

      // Start slow refresh #1, then overlapping fast refresh #2.
      final slowRefresh = notifier.refresh();
      await call1Started.future;
      final fastRefresh = notifier.refresh();
      await fastRefresh;

      expect(container.read(sessionsProvider).sessions.map((s) => s.sessionId), <String>['s-fresh-2', 's-fresh-1']);
      expect(container.read(sessionsProvider).loading, isFalse);

      // Now release slow refresh #1 -> must be ignored (cannot clobber newer list!).
      call1Gate.complete();
      await slowRefresh;
      expect(container.read(sessionsProvider).sessions.map((s) => s.sessionId), <String>['s-fresh-2', 's-fresh-1']);
      expect(container.read(sessionsProvider).error, isNull);

      // Now verify stale error from an earlier refresh cannot overwrite a newer success.
      final failingSlow = notifier.refresh();
      await call3Started.future;
      final succeedingFast = notifier.refresh();
      await succeedingFast;
      expect(container.read(sessionsProvider).sessions.map((s) => s.sessionId), <String>['s-final']);

      call3Gate.complete();
      await failingSlow;
      expect(container.read(sessionsProvider).sessions.map((s) => s.sessionId), <String>['s-final']);
      expect(container.read(sessionsProvider).error, isNull);
    });

    test('index-0 activity fast-path updates in place and skips no-op status/activity churn', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _IdleRuntimeBridge();
      addTearDown(bridge.dispose);

      final carrier = _ScriptedCarrier();
      carrier.handlers['session/list'] = (_) => const RpcOk(<String, Object?>{
        'items': <Map<String, Object?>>[
          <String, Object?>{
            'sessionId': 's-top',
            'updatedAt': 2000,
            'running': false,
            'blank': false,
            'agentAvailable': true,
          },
          <String, Object?>{
            'sessionId': 's-second',
            'updatedAt': 1000,
            'running': false,
            'blank': false,
            'agentAvailable': true,
          },
        ],
      });

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
          connectionProvider.overrideWith(
            () => _FixedConnectionController(
              FeatherConnectionState(
                phase: ConnectionPhase.connected,
                host: HostProfile.local,
                client: client,
                muxState: DshConnectionState.connected,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(sessionsProvider);
      await _waitUntil(() => container.read(sessionsProvider).sessions.length == 2);
      await _waitUntil(() => carrier.latestLink != null && client.mux.state == DshConnectionState.connected);

      final initialList = container.read(sessionsProvider).sessions;

      // No-op status & identical timestamp events preserve exact list reference.
      carrier.latestLink!.emitHostEvent(const <String, Object?>{
        'type': 'emit',
        'event': 'api-session/status',
        'args': <Object?>['s-top', false],
      });
      carrier.latestLink!.emitHostEvent(const <String, Object?>{
        'type': 'emit',
        'event': 'api-session/activity',
        'args': <Object?>['s-top', 2000],
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(identical(container.read(sessionsProvider).sessions, initialList), isTrue);

      // Newer activity on index-0 session updates in place at index 0.
      carrier.latestLink!.emitHostEvent(const <String, Object?>{
        'type': 'emit',
        'event': 'api-session/activity',
        'args': <Object?>['s-top', 3000],
      });
      await _waitUntil(() => container.read(sessionsProvider).sessions.first.updatedAt.millisecondsSinceEpoch == 3000);
      expect(container.read(sessionsProvider).sessions.map((s) => s.sessionId), <String>['s-top', 's-second']);

      // Newer activity on index-1 session re-sorts it to index 0.
      carrier.latestLink!.emitHostEvent(const <String, Object?>{
        'type': 'emit',
        'event': 'api-session/activity',
        'args': <Object?>['s-second', 4000],
      });
      await _waitUntil(() => container.read(sessionsProvider).sessions.first.sessionId == 's-second');
      expect(container.read(sessionsProvider).sessions.map((s) => s.sessionId), <String>['s-second', 's-top']);
    });

    test('deleting the currently active session does NOT resurrect preview, snippet, or memory cache', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _IdleRuntimeBridge();
      addTearDown(bridge.dispose);

      var sessionsOnServer = <Map<String, Object?>>[
        <String, Object?>{
          'sessionId': 's-active',
          'updatedAt': 5000,
          'running': false,
          'blank': false,
          'agentAvailable': true,
          'projections': const <String, Object?>{
            'asOfSeq': 2,
            'values': <String, Object?>{'title': 'Active Secret Chat'},
          },
        },
        <String, Object?>{
          'sessionId': 's-keep',
          'updatedAt': 4000,
          'running': false,
          'blank': false,
          'agentAvailable': true,
          'projections': const <String, Object?>{
            'asOfSeq': 1,
            'values': <String, Object?>{'title': 'Remaining Chat'},
          },
        },
      ];

      final carrier = _ScriptedCarrier();
      carrier.handlers['session/modelCatalog'] = (_) => const RpcOk(<String, Object?>{
        'groups': <Object?>[],
        'routableProviders': <Object?>[],
      });
      carrier.handlers['session/list'] = (_) => RpcOk(<String, Object?>{'items': sessionsOnServer});
      carrier.handlers['workspace/archiveSession'] = (args) {
        final req = args['request'] as Map<String, Object?>?;
        final id = req?['sessionId'] as String? ?? '';
        sessionsOnServer = <Map<String, Object?>>[
          for (final row in sessionsOnServer)
            if (row['sessionId'] != id) row,
        ];
        return RpcOk(<String, Object?>{
          'archivedSessionIds': <String>[if (id.isNotEmpty) id],
        });
      };
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        final req = payload['request'] as Map<String, Object?>?;
        final sid = req?['sessionId'] as String? ?? 's-active';
        if (sid != 's-active') return;
        link.item(
          streamId,
          _snapshotFrame(
            sessionId: 's-active',
            cursor: 2,
            records: <Map<String, Object?>>[
              _logRecord(1, 'user/message', const <String, Object?>{
                'id': 'u-secret',
                'role': 'user',
                'source': <String, Object?>{'kind': 'user'},
                'content': <Map<String, Object?>>[
                  <String, Object?>{'type': 'text', 'text': 'Confidential prompt to purge'},
                ],
              }),
              _logRecord(2, 'assistant/message', const <String, Object?>{
                'turn': 1,
                'step': 1,
                'message': <String, Object?>{
                  'id': 'a-secret',
                  'role': 'assistant',
                  'source': <String, Object?>{'kind': 'model', 'model': 'deepseek-chat'},
                  'content': <Map<String, Object?>>[
                    <String, Object?>{'type': 'text', 'text': 'Confidential reply to purge'},
                  ],
                },
              }),
            ],
          ),
        );
      };

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
          connectionProvider.overrideWith(
            () => _FixedConnectionController(
              FeatherConnectionState(
                phase: ConnectionPhase.connected,
                host: HostProfile.local,
                client: client,
                muxState: DshConnectionState.connected,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Keep both providers alive and wait for initial session list + active transcript.
      final subSessions = container.listen(sessionsProvider, (_, _) {});
      final subChat = container.listen(chatProvider, (_, _) {});
      addTearDown(subSessions.close);
      addTearDown(subChat.close);

      await _waitUntil(() => container.read(sessionsProvider).sessions.length == 2);

      container.read(activeSessionIdProvider.notifier).select('s-active', hostId: HostProfile.localId);
      await _waitUntil(() => container.read(chatProvider).items.length == 2);

      // Flush preview & snippet to SharedPreferences before deleting.
      await container.read(chatProvider.notifier).flushCacheNow();
      expect(container.read(sessionsProvider).previewSnippets['s-active'], contains('Confidential'));
      expect(loadCachedPreviewSnippets(prefs, HostProfile.localId)['s-active'], contains('Confidential'));
      expect(prefs.getString('feather.cache.chat_preview.v1.${HostProfile.localId}'), contains('s-active'));

      // Delete/archive the CURRENTLY ACTIVE session -> must clear active selection
      // WITHOUT stashing to memory cache or resurrecting preview/snippet!
      await container.read(sessionsProvider.notifier).deleteOrArchiveSession('s-active');
      await container.read(chatProvider.notifier).flushCacheNow();
      // Wait beyond the 500ms preview debounce window to ensure no delayed save fires.
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(container.read(activeSessionIdProvider), isNull);
      expect(container.read(chatProvider.notifier).hasMemoryCacheEntryForTest('s-active'), isFalse);
      expect(container.read(sessionsProvider).previewSnippets.containsKey('s-active'), isFalse);
      expect(loadCachedPreviewSnippets(prefs, HostProfile.localId).containsKey('s-active'), isFalse);
      expect(prefs.getString('feather.cache.chat_preview.v1.${HostProfile.localId}'), isNull);

      // Refresh also prunes any stale snippet keys not present in authoritative session list.
      container.read(sessionsProvider.notifier).updatePreviewSnippet('s-ghost-removed-remotely', 'Ghost snippet');
      expect(container.read(sessionsProvider).previewSnippets.containsKey('s-ghost-removed-remotely'), isTrue);
      await container.read(sessionsProvider.notifier).refresh();
      expect(container.read(sessionsProvider).previewSnippets.containsKey('s-ghost-removed-remotely'), isFalse);
    });
  });

  group('FeatherSshTunnel uplink backpressure & half-close teardown safety', () {
    test('pauses localSocket uplink at 512 KiB via waitForWritable under a blocked remote window', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final windowBlockedGate = Completer<void>();
      final waitForWritableStarted = Completer<void>();

      late _FakeForwardChannel channel;
      final sshClient = _FakeSshClient(() async {
        channel = _FakeForwardChannel(
          onWaitForWritable: (callNo, maxBufferedBytes) async {
            if (callNo == 1) {
              if (!waitForWritableStarted.isCompleted) waitForWritableStarted.complete();
              await windowBlockedGate.future;
            }
          },
        );
        return channel;
      });
      final tunnel = FeatherSshTunnel.fromClientForTest(
        client: sshClient,
        server: server,
        remotePort: 3080,
      );
      addTearDown(tunnel.close);

      final localSocket = await Socket.connect(InternetAddress.loopbackIPv4, tunnel.localPort);
      addTearDown(localSocket.destroy);

      // Batch 1: Push 1 MiB (16 x 64 KiB) to cross the 512 KiB high-water mark and
      // enter waitForWritable() while the simulated remote SSH window is blocked.
      const chunkSize = 64 * 1024;
      const batchChunks = 16;
      const totalChunks = batchChunks * 2;
      const totalBytes = chunkSize * totalChunks;
      Uint8List makeChunk(int c) {
        final chunk = Uint8List(chunkSize);
        for (var i = 0; i < chunkSize; i++) {
          chunk[i] = (c * 13 + i) & 0xff;
        }
        return chunk;
      }

      for (var c = 0; c < batchChunks; c++) {
        localSocket.add(makeChunk(c));
      }

      // Wait until uplink backpressure pauses localSocket and awaits waitForWritable().
      await waitForWritableStarted.future.timeout(const Duration(seconds: 5));
      expect(channel.waitForWritableCalls, 1);
      expect(channel.lastMaxBufferedBytes, FeatherSshTunnel.backpressureHighWaterBytes);
      expect(channel.flushCalls, 0);
      final bytesWhilePaused = channel.recordingSink.receivedBytes;
      expect(bytesWhilePaused, greaterThanOrEqualTo(FeatherSshTunnel.backpressureHighWaterBytes));
      expect(bytesWhilePaused, lessThan(totalBytes));

      // Batch 2: While waitForWritable() is held (remote window = 0, even though flush()
      // would be a no-op), push another 1 MiB and confirm ZERO additional bytes enter sink!
      for (var c = batchChunks; c < totalChunks; c++) {
        localSocket.add(makeChunk(c));
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(channel.recordingSink.receivedBytes, bytesWhilePaused);
      expect(channel.flushCalls, 0);

      // Release blocked remote window -> waitForWritable() unblocks, flush() runs,
      // localToRemote resumes, and all 2 MiB arrive intact in order.
      windowBlockedGate.complete();
      await localSocket.flush();
      await localSocket.close();
      await channel.recordingSink.closed.future.timeout(const Duration(seconds: 5));

      final received = channel.recordingSink.received.takeBytes();
      expect(received.length, totalBytes);
      expect(received[0], 0);
      expect(received[chunkSize], 13);
      expect(received[totalBytes - 1], ((totalChunks - 1) * 13 + (chunkSize - 1)) & 0xff);
      expect(channel.flushCalls, greaterThanOrEqualTo(1));
      expect(channel.recordingSink.closeCalls, 1);

      // Close remote direction cleanly and confirm zero leaked bridge closers.
      await channel.remoteController.close();
      if (!channel.doneCompleter.isCompleted) channel.doneCompleter.complete();
      await _waitUntil(() => tunnel.activeBridgeCountForTest == 0);
    });

    test('rejects incoming connections beyond maxConcurrentBridges (64) cap cleanly', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final channels = <_FakeForwardChannel>[];
      final sshClient = _FakeSshClient(() async {
        final ch = _FakeForwardChannel();
        channels.add(ch);
        return ch;
      });
      final tunnel = FeatherSshTunnel.fromClientForTest(
        client: sshClient,
        server: server,
        remotePort: 3080,
      );
      addTearDown(tunnel.close);

      final sockets = <Socket>[];
      addTearDown(() {
        for (final s in sockets) {
          s.destroy();
        }
      });

      for (var i = 0; i < FeatherSshTunnel.maxConcurrentBridges; i++) {
        sockets.add(await Socket.connect(InternetAddress.loopbackIPv4, tunnel.localPort));
      }
      await _waitUntil(
        () =>
            tunnel.activeBridgeCountForTest == FeatherSshTunnel.maxConcurrentBridges &&
            channels.length == FeatherSshTunnel.maxConcurrentBridges,
      );

      // 65th connection must be rejected immediately without opening another SSH channel.
      final channelsBefore = channels.length;
      final overflowSocket = await Socket.connect(InternetAddress.loopbackIPv4, tunnel.localPort);
      addTearDown(overflowSocket.destroy);
      final overflowClosed = Completer<void>();
      final overflowSub = overflowSocket.listen(
        (_) {},
        onError: (Object _) {
          if (!overflowClosed.isCompleted) overflowClosed.complete();
        },
        onDone: () {
          if (!overflowClosed.isCompleted) overflowClosed.complete();
        },
      );
      addTearDown(overflowSub.cancel);

      await overflowClosed.future.timeout(const Duration(seconds: 3));
      expect(tunnel.activeBridgeCountForTest, FeatherSshTunnel.maxConcurrentBridges);
      expect(channels.length, channelsBefore);
    });

    test('half-close race between activeChannel.done, remoteEofTimer, and closeRemote closes sink once', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final flushGate = Completer<void>();
      final flushStarted = Completer<void>();

      late _FakeForwardChannel channel;
      final channelOpened = Completer<void>();
      final sshClient = _FakeSshClient(() async {
        channel = _FakeForwardChannel(
          onFlush: (_) async {
            if (!flushStarted.isCompleted) flushStarted.complete();
            await flushGate.future;
          },
        );
        if (!channelOpened.isCompleted) channelOpened.complete();
        return channel;
      });
      final tunnel = FeatherSshTunnel.fromClientForTest(
        client: sshClient,
        server: server,
        remotePort: 3080,
        remoteEofGraceTimeout: const Duration(milliseconds: 100),
      );
      addTearDown(tunnel.close);

      final localSocket = await Socket.connect(InternetAddress.loopbackIPv4, tunnel.localPort);
      addTearDown(localSocket.destroy);
      await channelOpened.future;

      final receivedLocal = BytesBuilder(copy: false);
      final localDone = Completer<void>();
      final localSub = localSocket.listen(
        receivedLocal.add,
        onDone: () {
          if (!localDone.isCompleted) localDone.complete();
        },
      );
      addTearDown(localSub.cancel);

      // Remote sends payload then half-closes -> local receives EOF and arms 100ms remoteEofTimer.
      channel.remoteController.add(Uint8List.fromList(utf8.encode('hello-remote')));
      await channel.remoteController.close();
      await localDone.future.timeout(const Duration(seconds: 3));
      expect(utf8.decode(receivedLocal.takeBytes()), 'hello-remote');

      // Local sends response and half-closes BEFORE 100ms timer expires -> enters closeRemote() flush.
      localSocket.add(utf8.encode('bye-local'));
      await localSocket.flush();
      await localSocket.close();
      await flushStarted.future.timeout(const Duration(seconds: 3));

      // Fire activeChannel.done while closeRemote() is still flushing AND wait past 100ms grace timeout!
      channel.doneCompleter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 160));

      // remoteEofTimer must have been cancelled on local EOF (channel NOT destroyed),
      // and activeChannel.done must NOT have raced to double-close sink while flushing.
      expect(channel.destroyed, isFalse);
      expect(channel.recordingSink.closeCalls, 0);

      // Release flush -> closeRemote closes sink exactly once and cleans up bridge cleanly.
      flushGate.complete();
      await channel.recordingSink.closed.future.timeout(const Duration(seconds: 3));
      expect(channel.recordingSink.closeCalls, 1);
      expect(utf8.decode(channel.recordingSink.received.takeBytes()), 'bye-local');
      await _waitUntil(() => tunnel.activeBridgeCountForTest == 0);
    });
  });
}
