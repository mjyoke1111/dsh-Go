import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/main.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/crash_log.dart';
import 'package:dsh_feather/state/diagnostics_state.dart';
import 'package:dsh_feather/state/drafts_state.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/settings_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/ssh_tunnel.dart';
import 'package:dsh_feather/state/update_checker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  _FakeRuntimeBridge([RuntimeStatus? initial])
    : _status = initial ?? RuntimeStatus.initial();

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  final RuntimeStatus _status;

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => _status;

  @override
  Future<RuntimeStatus> installAndStart() async => _status;

  @override
  Future<RuntimeStatus> start() async => _status;

  @override
  Future<RuntimeStatus> stop() async => _status;

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async => const <String>[];

  @override
  Future<RuntimeStatus> uninstall() async => RuntimeStatus.initial();
}

class _StaticDiagnosticsBridge extends FeatherDiagnosticsBridge {
  const _StaticDiagnosticsBridge(this._payload);

  final Map<String, Object?>? _payload;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async => _payload;

  @override
  Future<int?> clearCompileCache() async => 0;
}

/// Test double verifying parallel decryption (barrier requires `parallelBarrierCount`
/// simultaneous in-flight decrypt calls before releasing) and counting every
/// `encryptSecret` invocation.
class _CountingParallelSecureStorage extends FeatherSecureStorage {
  _CountingParallelSecureStorage({this.parallelBarrierCount = 0});

  static const String _tag = 'v27:';

  static String encode(String plaintext) =>
      '${FeatherSecureStorage.encryptedPrefix}$_tag${base64Url.encode(utf8.encode(plaintext))}';

  final int parallelBarrierCount;
  final List<String> encryptedPlaintexts = <String>[];
  final List<String> decryptOrder = <String>[];
  int _inFlightDecrypts = 0;
  int maxConcurrentDecrypts = 0;
  final Completer<void> _barrier = Completer<void>();

  @override
  Future<String> encryptSecret(String plaintext) async {
    if (plaintext.isEmpty) return plaintext;
    encryptedPlaintexts.add(plaintext);
    return encode(plaintext);
  }

  @override
  Future<String?> decryptSecret(String stored) async {
    if (stored.isEmpty || !FeatherSecureStorage.isEncrypted(stored)) {
      return stored;
    }
    decryptOrder.add(stored);
    _inFlightDecrypts++;
    if (_inFlightDecrypts > maxConcurrentDecrypts) {
      maxConcurrentDecrypts = _inFlightDecrypts;
    }
    if (parallelBarrierCount > 0) {
      if (_inFlightDecrypts >= parallelBarrierCount && !_barrier.isCompleted) {
        _barrier.complete();
      }
      await _barrier.future.timeout(const Duration(seconds: 3));
    }
    _inFlightDecrypts--;
    final payload = stored.substring(FeatherSecureStorage.encryptedPrefix.length);
    if (payload.startsWith(_tag)) {
      return utf8.decode(base64Url.decode(payload.substring(_tag.length)));
    }
    return 'plain:$payload';
  }
}

class _FixedConnectionController extends ConnectionController {
  _FixedConnectionController(this._initial);

  final FeatherConnectionState _initial;

  @override
  FeatherConnectionState build() => _initial;
}

class _TestMuxLink implements DshMuxLink {
  _TestMuxLink(this.carrier);

  final _TestCarrier carrier;
  late DshMuxFrameHandler onFrame;
  late DshMuxLossHandler onLost;
  String? eventsStreamId;

  void item(String streamId, Object? value) {
    onFrame(<String, Object?>{'type': 'item', 'streamId': streamId, 'value': value});
  }

  void ready() {
    final id = eventsStreamId;
    if (id == null) return;
    item(id, <String, Object?>{
      'type': 'ready',
      'clientId': 'v27-client-${++carrier.readyCount}',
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

class _TestCarrier extends DshCarrier {
  final Map<String, FutureOr<RpcResult> Function(Map<String, Object?> args)> handlers = {};
  void Function(_TestMuxLink link, String streamId, String endpoint, Map<String, Object?> payload)? onOpen;
  int readyCount = 0;

  @override
  String get kind => 'test';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    final handler = handlers[endpoint];
    if (handler != null) return handler(args);
    return const RpcError(DshRemoteException('gateway/not-found', 'unhandled test endpoint'));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async => _TestMuxLink(this);

  @override
  Future<void> close() async {}
}

const MuxOptions _fastMuxOptions = MuxOptions(
  readyTimeout: Duration(seconds: 2),
  retryCaps: <Duration>[Duration(milliseconds: 10)],
);

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException(reason ?? 'Condition was not satisfied within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Map<String, Object?> _userEventRecord(int seq, String text) => <String, Object?>{
  'type': 'event',
  'event': <String, Object?>{
    'seq': seq,
    'time': DateTime.now().millisecondsSinceEpoch,
    'type': 'user/message',
    'data': <String, Object?>{
      'id': 'u$seq',
      'role': 'user',
      'source': <String, Object?>{'kind': 'user'},
      'content': <Map<String, Object?>>[
        <String, Object?>{'type': 'text', 'text': text},
      ],
    },
  },
};

Map<String, Object?> _assistantEventRecord(int seq, int turn, int step, String text) => <String, Object?>{
  'type': 'event',
  'event': <String, Object?>{
    'seq': seq,
    'time': DateTime.now().millisecondsSinceEpoch,
    'type': 'assistant/message',
    'data': <String, Object?>{
      'turn': turn,
      'step': step,
      'message': <String, Object?>{
        'id': 'a$seq',
        'role': 'assistant',
        'source': <String, Object?>{'kind': 'model', 'model': 'deepseek-chat'},
        'content': <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': text},
        ],
      },
    },
  },
};

Map<String, Object?> _snapshotFrame({
  required String sessionId,
  required int cursor,
  required List<Map<String, Object?>> records,
  int assistantRevision = 0,
}) => <String, Object?>{
  'type': 'snapshot',
  'header': <String, Object?>{'id': sessionId, 'version': 4, 'createdAt': 1000},
  'cursor': cursor,
  'records': records,
  'hasMore': false,
  'projections': <String, Object?>{'asOfSeq': cursor, 'values': <String, Object?>{}},
  'assistantStream': <String, Object?>{'revision': assistantRevision},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FeatherCrashLog & FeatherFrameMetrics', () {
    setUp(() {
      FeatherCrashLog.clear();
      FeatherFrameMetrics.reset();
    });

    tearDown(() {
      FeatherCrashLog.clear();
      FeatherFrameMetrics.reset();
    });

    test('enforces 20-entry newest-first ring buffer and scrubs all secret formats', () {
      final skKey = <String>['sk', 'live', '9988776655443322'].join('-');
      final ghpToken = <String>['ghp', 'AaBbCcDdEeFf1122334455'].join('_');
      final ghPat = <String>['github', 'pat', '11ABCDEF_0123456789abcdef'].join('_');
      final dshToken = <String>['dsh', 'auth', 'xyz987654321'].join('-');
      final dshCookie = '${<String>['dsh', 'auth', '3080'].join('-')}=cookieSecretValue98765';
      final geminiKey = <String>['AIza', 'SyAbCdEfGhIjKlMnOpQrStUvWxYz0123456'].join();
      final rawJwt = <String>['eyJhbGciOiJIUzI1NiJ9', 'eyJzdWIiOiJ1c2VyMTIzIn0', 'sigPart0123456789'].join('.');
      final bearerSecret = <String>['eyJhbGci', 'fakeJwtPayload', 'sig999'].join('.');
      final pemKey = <String>[
        '-----BEGIN ',
        'OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmU=\n-----END ',
        'OPENSSH PRIVATE KEY-----',
      ].join();

      final raw = 'Failed auth with $skKey, Authorization: Bearer $bearerSecret, '
          'url=https://alice:hunter2pass@host.test:3080/?token=launchSecret123&ok=1, '
          'Cookie: $dshCookie; sshPassword=sshSecret42 session_token=sessSecret99 '
          'gemini=$geminiKey jwt=$rawJwt gh=$ghpToken, pat=$ghPat, dsh=$dshToken, pem:\n$pemKey';

      final redacted = FeatherCrashLog.redact(raw);
      expect(redacted, isNot(contains(skKey)));
      expect(redacted, isNot(contains(bearerSecret)));
      expect(redacted, isNot(contains('hunter2pass')));
      expect(redacted, isNot(contains('launchSecret123')));
      expect(redacted, isNot(contains('cookieSecretValue98765')));
      expect(redacted, isNot(contains('sshSecret42')));
      expect(redacted, isNot(contains('sessSecret99')));
      expect(redacted, isNot(contains(geminiKey)));
      expect(redacted, isNot(contains('eyJzdWIiOiJ1c2VyMTIzIn0')));
      expect(redacted, isNot(contains(ghpToken)));
      expect(redacted, isNot(contains(ghPat)));
      expect(redacted, isNot(contains(dshToken)));
      expect(redacted, isNot(contains('b3BlbnNzaC1rZXktdjE')));
      expect(redacted, contains('https://alice:[REDACTED]@host.test:3080/'));
      expect(redacted, contains('token=[REDACTED]'));
      expect(redacted, contains('sshPassword=[REDACTED]'));
      expect(redacted, contains('session_token=[REDACTED]'));
      expect(redacted, contains('&ok=1'));
      expect(redacted, contains('[REDACTED_PEM_KEY]'));

      // Push 25 entries and verify ring buffer caps at 20 newest-first.
      for (var i = 1; i <= 25; i++) {
        FeatherCrashLog.record(
          StateError('err-$i secret=$skKey'),
          stack: StackTrace.fromString('#0 frame$i (package:test/a.dart:$i:1)\n#1 token=stackTok$i'),
          source: 'test-$i',
        );
      }

      final entries = FeatherCrashLog.entries;
      expect(entries, hasLength(FeatherCrashLog.maxEntries));
      expect(entries.first.source, 'test-25');
      expect(entries.last.source, 'test-6');
      expect(entries.first.message, isNot(contains(skKey)));
      expect(entries.first.stackPreview, isNot(contains('stackTok25')));
      expect(() => entries.add(entries.first), throwsUnsupportedError);

      FeatherCrashLog.clear();
      expect(FeatherCrashLog.entries, isEmpty);
    });

    test('FeatherFrameMetrics computes p95 over rolling 120-frame window and counts jank > 16.67ms', () {
      expect(FeatherFrameMetrics.p95FrameMs, isNull);
      expect(FeatherFrameMetrics.jankFrameCount, 0);
      expect(FeatherFrameMetrics.totalFrames, 0);

      // Record 100 frames: 1..100 ms (84 frames > 16.67 ms, p95 = 95.0 ms).
      for (var i = 1; i <= 100; i++) {
        FeatherFrameMetrics.recordFrameMs(i.toDouble());
      }
      expect(FeatherFrameMetrics.totalFrames, 100);
      expect(FeatherFrameMetrics.jankFrameCount, 84);
      expect(FeatherFrameMetrics.p95FrameMs, 95.0);

      // Push 120 smooth 8.0 ms frames -> rolling 120-frame window now holds only 8.0 ms.
      for (var i = 0; i < 120; i++) {
        FeatherFrameMetrics.recordFrameMs(8.0);
      }
      expect(FeatherFrameMetrics.totalFrames, 220);
      expect(FeatherFrameMetrics.jankFrameCount, 84);
      expect(FeatherFrameMetrics.p95FrameMs, 8.0);

      // Invalid values are ignored.
      FeatherFrameMetrics.recordFrameMs(double.nan);
      FeatherFrameMetrics.recordFrameMs(-5.0);
      expect(FeatherFrameMetrics.totalFrames, 220);

      FeatherFrameMetrics.reset();
      expect(FeatherFrameMetrics.p95FrameMs, isNull);
      expect(FeatherFrameMetrics.jankFrameCount, 0);
      expect(FeatherFrameMetrics.totalFrames, 0);
    });
  });

  group('DiagnosticsController redacted report & crash log controls', () {
    setUp(() {
      FeatherCrashLog.clear();
      FeatherFrameMetrics.reset();
    });

    tearDown(() {
      FeatherCrashLog.clear();
      FeatherFrameMetrics.reset();
    });

    test('populates v2.7 metrics, formats redacted report, and clears crash log', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        FeatherSshKnownHosts.prefsKey: jsonEncode(<String, String>{
          'box.example:22': 'ssh-ed25519 SHA256:TESTFINGERPRINT',
        }),
      });
      final prefs = await SharedPreferences.getInstance();

      final leakSecret = <String>['sk', 'secret', 'reportLeak987654'].join('-');
      FeatherCrashLog.record('HTTP failure token=$leakSecret', source: 'network');
      FeatherFrameMetrics.recordFrameMs(10.0);
      FeatherFrameMetrics.recordFrameMs(24.5);

      final diagBridge = _StaticDiagnosticsBridge(<String, Object?>{
        'nativeExtractorAvailable': true,
        'launchMethod': 'direct',
        'runtimeVersion': 'r18-node24',
        'v8HeapCapMb': 512,
        'rootfsBytes': 450 * 1024 * 1024,
        'compileCacheBytes': 8 * 1024 * 1024,
        'compileCacheFiles': 32,
        'runtimeSchemaVersion': 2,
        'baseLayerCached': true,
        'lastExtractMs': 2000,
        'lastExtractBytes': 200 * 1024 * 1024,
        'lastExtractEntries': 4200,
        'nativeLoadError': 'dlopen fallback Bearer $leakSecret',
      });

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          diagnosticsBridgeProvider.overrideWithValue(diagBridge),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(diagnosticsProvider.notifier);
      await controller.refresh();

      final state = container.read(diagnosticsProvider);
      expect(state.crashCount, 1);
      expect(state.recentErrors, hasLength(1));
      expect(state.frameP95Ms, 24.5);
      expect(state.jankFrameCount, 1);
      expect(state.imageCacheBytes, greaterThanOrEqualTo(0));
      expect(state.imageCacheCount, greaterThanOrEqualTo(0));

      final report = controller.formatRedactedReport();
      expect(report, contains('App Version: $kFeatherAppVersion'));
      expect(report, contains('Runtime Schema: v2 (baseLayerCached: true)'));
      expect(report, contains('100.0 MiB/s'));
      expect(report, contains('Frame p95: 24.50 ms'));
      expect(report, contains('Jank Frames (>16.67 ms): 1 / 2 total'));
      expect(report, contains('Recent Errors (1)'));
      expect(report, isNot(contains(leakSecret)));

      controller.clearCrashLog();
      final afterClear = container.read(diagnosticsProvider);
      expect(afterClear.crashCount, 0);
      expect(afterClear.recentErrors, isEmpty);
    });
  });

  group('DraftsController O(1) keystroke performance & 16 KiB invariant', () {
    test('50 drafts x 1,000 keystrokes runs fast and strictly honors 16 KiB UTF-8 JSON cap', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final drafts = container.read(draftsProvider.notifier);

      // Seed 49 sibling drafts (~220 bytes each -> ~11 KB total).
      final siblingBody = 'Draft context line for session benchmark. ' * 5;
      for (var i = 0; i < 49; i++) {
        drafts.setDraft('sess-$i', 's$i: $siblingBody', hostId: 'local');
      }

      // Measure 1,000 incremental keystrokes on the 50th active draft.
      final buf = StringBuffer();
      final sw = Stopwatch()..start();
      for (var k = 0; k < 1000; k++) {
        buf.writeCharCode(0x61 + (k % 26));
        drafts.setDraft('active-typing', buf.toString(), hostId: 'local');
      }
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(container.read(draftsProvider).length, lessThanOrEqualTo(DraftsController.maxEntries));
      expect(drafts.draftFor('active-typing', hostId: 'local').length, 1000);

      await drafts.flushNow();
      final persisted = prefs.getString(DraftsController.prefsKey)!;
      expect(utf8.encode(persisted).length, lessThanOrEqualTo(DraftsController.maxTotalBytes));

      // Verify exact byte cap holds under escaped quotes, control chars, and emoji surrogate pairs.
      for (final tricky in <String>[
        '"' * 11000,
        '\u0007' * 4000,
        '🔥' * 5000,
      ]) {
        drafts.setDraft('tricky-draft', tricky, hostId: 'local');
        await drafts.flushNow();
        final jsonStr = prefs.getString(DraftsController.prefsKey)!;
        expect(utf8.encode(jsonStr).length, lessThanOrEqualTo(DraftsController.maxTotalBytes));
        final saved = drafts.draftFor('tricky-draft', hostId: 'local');
        if (saved.isNotEmpty) {
          final lastUnit = saved.codeUnitAt(saved.length - 1);
          expect(lastUnit >= 0xD800 && lastUnit <= 0xDBFF, isFalse);
        }
      }
    });
  });

  group('HostsController parallel hydration & sibling ciphertext reuse', () {
    test('hydrates activeHostId first and all remote hosts in parallel via Future.wait', () async {
      final cipher1 = _CountingParallelSecureStorage.encode('tok-1');
      final cipher2 = _CountingParallelSecureStorage.encode('tok-2');
      final cipher3 = _CountingParallelSecureStorage.encode('tok-3');
      final cipher4 = _CountingParallelSecureStorage.encode('tok-4');

      SharedPreferences.setMockInitialValues(<String, Object>{
        'feather.hosts.v1': jsonEncode(<Map<String, Object?>>[
          HostProfile(
            id: 'h-1',
            name: 'Host 1',
            kind: HostKind.directHttp,
            url: 'https://h1.example.test',
            token: cipher1,
          ).toJson(),
          HostProfile(
            id: 'h-2',
            name: 'Host 2',
            kind: HostKind.directHttp,
            url: 'https://h2.example.test',
            token: cipher2,
          ).toJson(),
          HostProfile(
            id: 'h-3',
            name: 'Host 3',
            kind: HostKind.directHttp,
            url: 'https://h3.example.test',
            token: cipher3,
          ).toJson(),
          HostProfile(
            id: 'h-4',
            name: 'Host 4',
            kind: HostKind.directHttp,
            url: 'https://h4.example.test',
            token: cipher4,
          ).toJson(),
        ]),
        'feather.active_host_id.v1': 'h-3',
      });
      final prefs = await SharedPreferences.getInstance();

      // Barrier requires all 4 decryptSecret calls to be in flight concurrently!
      final storage = _CountingParallelSecureStorage(parallelBarrierCount: 4);
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(hostsProvider).secretsHydrated, isFalse);
      await _waitUntil(() => container.read(hostsProvider).secretsHydrated);

      expect(storage.maxConcurrentDecrypts, 4);
      // Active host h-3 must be dispatched first.
      expect(storage.decryptOrder.first, cipher3);

      final hosts = container.read(hostsProvider).hosts;
      expect(hosts.firstWhere((h) => h.id == 'h-1').token, 'tok-1');
      expect(hosts.firstWhere((h) => h.id == 'h-3').token, 'tok-3');
      expect(hosts.firstWhere((h) => h.id == 'h-4').token, 'tok-4');

      // Adding a 5th host after cold-start hydration MUST NOT re-encrypt hydrated siblings h-1..h-4.
      storage.encryptedPlaintexts.clear();
      await container.read(hostsProvider.notifier).saveHost(
        const HostProfile(
          id: 'h-5',
          name: 'Host 5',
          kind: HostKind.directHttp,
          url: 'https://h5.example.test',
          token: 'tok-5',
        ),
      );
      expect(storage.encryptedPlaintexts, <String>['tok-5']);
    });

    test('saveHost and removeHost skip encryptSecret for unmodified sibling hosts', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final storage = _CountingParallelSecureStorage();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(hostsProvider.notifier);

      await notifier.saveHost(
        const HostProfile(
          id: 'host-a',
          name: 'Alpha',
          kind: HostKind.directHttp,
          url: 'https://alpha.example.test',
          token: 'secret-alpha',
        ),
      );
      expect(storage.encryptedPlaintexts, <String>['secret-alpha']);

      // Saving sibling host-b must encrypt ONLY secret-beta, NOT re-encrypt secret-alpha.
      storage.encryptedPlaintexts.clear();
      await notifier.saveHost(
        const HostProfile(
          id: 'host-b',
          name: 'Beta',
          kind: HostKind.directHttp,
          url: 'https://beta.example.test',
          token: 'secret-beta',
        ),
      );
      expect(storage.encryptedPlaintexts, <String>['secret-beta']);

      // Renaming host-a without changing its token triggers ZERO encryptSecret calls.
      storage.encryptedPlaintexts.clear();
      await notifier.saveHost(
        const HostProfile(
          id: 'host-a',
          name: 'Alpha Renamed',
          kind: HostKind.directHttp,
          url: 'https://alpha.example.test',
          token: 'secret-alpha',
        ),
      );
      expect(storage.encryptedPlaintexts, isEmpty);

      // Removing host-b triggers ZERO encryptSecret calls for unmodified sibling host-a.
      storage.encryptedPlaintexts.clear();
      await notifier.removeHost('host-b');
      expect(storage.encryptedPlaintexts, isEmpty);

      final persistedRaw = prefs.getString('feather.hosts.v1')!;
      expect(persistedRaw, isNot(contains('secret-alpha')));
      expect(persistedRaw, contains(FeatherSecureStorage.encryptedPrefix));
    });
  });

  group('SessionsController atomic batch snippet cleanup & dedicated lastActiveSessionId key', () {
    test('removeCachedPreviewSnippets atomically purges a batch without RMW race', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'feather.cache.chat_snippets.v1.host-1': jsonEncode(<String, String>{
          's1': 'One',
          's2': 'Two',
          's3': 'Three',
          's4': 'Four',
          's5': 'Five',
        }),
        'feather.cache.chat_preview.v1.host-1': jsonEncode(<String, Object?>{
          'v': 1,
          'sessionId': 's3',
          'items': <Object?>[],
        }),
      });
      final prefs = await SharedPreferences.getInstance();

      await removeCachedPreviewSnippets(prefs, 'host-1', const <String>{'s1', 's3', 's5'});

      final remaining = loadCachedPreviewSnippets(prefs, 'host-1');
      expect(remaining.keys.toSet(), const <String>{'s2', 's4'});
      expect(prefs.getString('feather.cache.chat_preview.v1.host-1'), isNull);
    });

    test('ActiveSessionIdController uses dedicated pref key with legacy fallback', () async {
      final legacyBlob = jsonEncode(<String, Object?>{
        'v': 1,
        'lastActiveSessionId': 'legacy-sess',
        'sessions': <Map<String, Object?>>[
          <String, Object?>{
            'sessionId': 'legacy-sess',
            'updatedAt': 1000,
            'title': 'Legacy Session',
          },
        ],
      });
      SharedPreferences.setMockInitialValues(<String, Object>{
        'feather.cache.sessions.v1.local': legacyBlob,
      });
      final prefs = await SharedPreferences.getInstance();

      final container1 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container1.dispose);

      // Falls back to legacy blob when dedicated key is absent.
      expect(container1.read(activeSessionIdProvider), 'legacy-sess');

      // Selecting a new session writes ONLY the tiny dedicated key, leaving the
      // 40-session JSON blob completely untouched.
      container1.read(activeSessionIdProvider.notifier).select('sess-2', hostId: 'local');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(prefs.getString('feather.last_active_session.v1.local'), 'sess-2');
      expect(prefs.getString('feather.cache.sessions.v1.local'), legacyBlob);

      // Clearing to null persists empty sentinel so legacy-sess is never resurrected.
      container1.read(activeSessionIdProvider.notifier).select(null, hostId: 'local');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(prefs.getString('feather.last_active_session.v1.local'), '');

      final container2 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container2.dispose);
      expect(container2.read(activeSessionIdProvider), isNull);
    });
  });

  group('ChatController byte-bounded LRU cache & streaming ToolChatItem live-tail isolation', () {
    test('isolates streaming ToolChatItem in live tail while keeping settledItems identical in O(1)', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge();
      addTearDown(bridge.dispose);

      final carrier = _TestCarrier();
      carrier.handlers['models/list'] = (_) => const RpcOk(<String, Object?>{'models': <Object?>[]});
      carrier.handlers['session/list'] = (_) => const RpcOk(<String, Object?>{'items': <Object?>[]});

      _TestMuxLink? followLink;
      String? followStreamId;
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        followLink = link;
        followStreamId = streamId;
        link.item(
          streamId,
          _snapshotFrame(
            sessionId: 'sess-tool-live',
            cursor: 2,
            records: <Map<String, Object?>>[
              _userEventRecord(1, 'Run diagnostics'),
              _assistantEventRecord(2, 1, 1, 'Sure, checking now.'),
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

      container.read(activeSessionIdProvider.notifier).select('sess-tool-live');
      container.read(chatProvider);
      await _waitUntil(() => followStreamId != null && container.read(chatProvider).items.length == 2);

      final settledBeforeTool = container.read(chatProvider).settledItems;
      expect(settledBeforeTool, hasLength(2));

      // Stream a tool call across multiple argument deltas.
      followLink!.item(followStreamId!, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'start',
          'attemptId': 'att-tool-1',
          'revision': 1,
          'turn': 2,
          'step': 1,
          'startedAfterSeq': 2,
        },
      });
      followLink!.item(followStreamId!, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': 'att-tool-1',
          'revision': 2,
          'index': 0,
          'time': DateTime.now().millisecondsSinceEpoch,
          'chunk': <String, Object?>{'type': 'block-start', 'index': 0, 'blockType': 'tool-call'},
        },
      });
      followLink!.item(followStreamId!, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': 'att-tool-1',
          'revision': 3,
          'index': 1,
          'time': DateTime.now().millisecondsSinceEpoch,
          'chunk': <String, Object?>{
            'type': 'tool-call-delta',
            'index': 0,
            'id': 'call-42',
            'name': 'bash',
            'argumentsDelta': '{"cmd":"ls ',
          },
        },
      });

      await _waitUntil(
        () => container.read(chatProvider).liveStreamingToolItem?.arguments == '{"cmd":"ls ',
      );
      final stateTick1 = container.read(chatProvider);
      expect(identical(stateTick1.settledItems, settledBeforeTool), isTrue);
      expect(stateTick1.liveStreamingToolItem?.status, ToolStatus.streaming);
      expect(stateTick1.liveTailItems.whereType<ToolChatItem>(), hasLength(1));

      followLink!.item(followStreamId!, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': 'att-tool-1',
          'revision': 4,
          'index': 2,
          'time': DateTime.now().millisecondsSinceEpoch,
          'chunk': <String, Object?>{
            'type': 'tool-call-delta',
            'index': 0,
            'id': 'call-42',
            'argumentsDelta': '-la"}',
          },
        },
      });

      await _waitUntil(
        () => container.read(chatProvider).liveStreamingToolItem?.arguments == '{"cmd":"ls -la"}',
      );
      final stateTick2 = container.read(chatProvider);
      expect(identical(stateTick2.settledItems, settledBeforeTool), isTrue);
      expect(stateTick2.items, hasLength(3));
    });

    test('enforces 24 MiB LRU byte budget on _memoryCache across large sessions', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge();
      addTearDown(bridge.dispose);

      // ~2.5M chars * 4 bytes/char = ~10 MiB estimated per session.
      // 3 sessions would be ~30 MiB > 24 MiB cap -> LRU evicts oldest so <= 2 remain.
      final largeText = 'A' * 2500000;
      final carrier = _TestCarrier();
      carrier.handlers['models/list'] = (_) => const RpcOk(<String, Object?>{'models': <Object?>[]});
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
              _userEventRecord(1, 'Prompt for $sid'),
              _assistantEventRecord(2, 1, 1, largeText),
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
      final chatNotifier = container.read(chatProvider.notifier);

      for (final sid in const <String>['big-1', 'big-2', 'big-3', 'big-4']) {
        active.select(sid);
        container.read(chatProvider);
        await _waitUntil(
          () => container.read(chatProvider).sessionId == sid && container.read(chatProvider).items.length == 2,
        );
        expect(chatNotifier.memoryCacheBytes, lessThanOrEqualTo(ChatController.memoryCacheMaxBytes));
      }

      // Switching away from big-4 stashes it and must evict older entries under 24 MiB.
      active.select(null);
      expect(chatNotifier.memoryCacheBytes, lessThanOrEqualTo(ChatController.memoryCacheMaxBytes));
      expect(chatNotifier.memoryCacheCount, lessThanOrEqualTo(2));
    });
  });

  group('computeSessionStats zero-allocation parity & formatTranscriptJson', () {
    test('counts fenced code blocks identically across CommonMark edge cases and reuses precomputed stats', () {
      const trickyMarkdown =
          'Intro\r\n'
          '```dart\r\n'
          'final x = 1;\r\n'
          '```\r\n'
          '  ~~~python\n'
          'print("hi")\n'
          '  ~~~\t  \n'
          '````md\n'
          '```inner\n'
          'not closed yet\n'
          '````\n'
          '```bad`info\n'
          'ignored because backtick in info string\n'
          '    ```indented-four-spaces-not-fence\n'
          '```\n'
          'unclosed trailing block line';

      final items = <ChatItem>[
        UserChatItem(
          seq: 1,
          time: DateTime.utc(2026, 1, 1),
          text: 'Show code',
          images: const <ImageAttachment>[],
          files: const <FileAttachment>[],
        ),
        const AssistantChatItem(
          id: 'a2',
          seq: 2,
          text: trickyMarkdown,
          reasoning: 'Checking fences',
          usage: TokenUsage(inputTokens: 120, outputTokens: 80, cacheReadTokens: 40),
        ),
        const AssistantChatItem(
          id: 'a3',
          seq: 3,
          text: '```', // unclosed with ZERO body lines -> 0 blocks
          reasoning: '',
        ),
        const AssistantChatItem(
          id: 'a4',
          seq: 4,
          text: '```\n', // unclosed with trailing empty line -> 1 block (parity with split)
          reasoning: '',
        ),
      ];

      final stats = computeSessionStats(items);
      // 4 blocks in a2 (dart, python, 4-backtick md, unclosed) + 0 in a3 + 1 in a4 = 5 blocks.
      expect(stats.codeBlocks, 5);
      expect(stats.userTurns, 1);
      expect(stats.assistantTurns, 3);
      expect(stats.reasoningBlocks, 1);
      expect(stats.totalInputTokens, 120);
      expect(stats.totalOutputTokens, 80);
      expect(stats.totalCachedTokens, 40);

      // Verify exact parity with formatTranscriptCodeBlocks extraction.
      final extractedMarkdown = formatTranscriptCodeBlocks(items);
      expect(extractedMarkdown, contains('## Assistant Turn 1'));
      expect(extractedMarkdown, contains('## Assistant Turn 3'));
      expect(extractedMarkdown, isNot(contains('## Assistant Turn 2')));

      // Verify precomputed stats override is emitted directly in formatTranscriptJson.
      const customStats = SessionTranscriptStats(userTurns: 9, assistantTurns: 9, codeBlocks: 42);
      final encoded = formatTranscriptJson(
        items,
        title: 'Bench',
        sessionId: 's-bench',
        stats: customStats,
      );
      final decoded = jsonDecode(encoded) as Map<String, Object?>;
      expect((decoded['stats']! as Map<String, Object?>)['codeBlocks'], 42);

      // Micro-benchmark across 100 rich assistant messages with cleanly closed fences.
      const closedBenchmarkMarkdown =
          'Summary\r\n'
          '```dart\r\n'
          'final x = 1;\r\n'
          '```\r\n'
          '  ~~~python\n'
          'print("hi")\n'
          '  ~~~\t  \n'
          '````md\n'
          '```inner\n'
          'still inside 4-backtick fence\n'
          '````\n';
      final manyItems = List<ChatItem>.generate(
        100,
        (i) => AssistantChatItem(
          id: 'bench-$i',
          seq: i + 1,
          text: closedBenchmarkMarkdown * 3,
          reasoning: 'Reasoning $i',
        ),
      );
      final sw = Stopwatch()..start();
      final benchStats = computeSessionStats(manyItems);
      sw.stop();
      expect(benchStats.codeBlocks, 100 * 9);
      expect(sw.elapsedMilliseconds, lessThan(500));
    });
  });

  group('Startup settings isolation & FeatherErrorCard redaction', () {
    test('themeModeProvider and autoHibernatePreferenceProvider avoid instantiating settingsProvider', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{
        'feather.theme_mode.v1': 'dark',
        'feather.auto_hibernate.v1': false,
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      expect(container.read(themeModeProvider), ThemeMode.dark);
      expect(container.read(autoHibernatePreferenceProvider), isFalse);
      expect(container.read(settingsProvider.exists), isFalse);

      // Updating theme through settingsProvider keeps themeModeProvider synchronized.
      await container.read(settingsProvider.notifier).setThemeMode(ThemeMode.light);
      expect(container.read(themeModeProvider), ThemeMode.light);
    });

    testWidgets('FeatherErrorCard renders calmly outside MaterialApp and redacts secrets', (tester) async {
      final rawSecret = <String>['sk', 'card', 'doNotShow123456'].join('-');
      await tester.pumpWidget(
        FeatherErrorCard(
          details: FlutterErrorDetails(
            exception: StateError('Render failure with key $rawSecret'),
            library: 'widgets library',
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Something went wrong'), findsOneWidget);
      expect(find.text('Copy Redacted Details'), findsOneWidget);
      expect(find.textContaining(rawSecret), findsNothing);
      expect(find.textContaining('[REDACTED_KEY]'), findsOneWidget);
    });
  });
}
