import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/engine_hibernate.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/runtime/runtime_controller.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/chat_telemetry.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/host_tester.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/settings_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mock_dsh_server.dart';

class _RecordingRuntimeBridge implements FeatherRuntimeBridge {
  _RecordingRuntimeBridge(this._status);

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _status;
  final List<bool> turnRunningEvents = <bool>[];
  int startCalls = 0;
  int stopCalls = 0;

  void emit(RuntimeStatus next) {
    _status = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => _status;

  @override
  Future<RuntimeStatus> installAndStart() async => start();

  @override
  Future<RuntimeStatus> start() async {
    startCalls++;
    return _status;
  }

  @override
  Future<RuntimeStatus> stop() async {
    stopCalls++;
    _status = const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r16-test');
    emit(_status);
    return _status;
  }

  @override
  Future<void> setTurnRunning(bool running) async {
    turnRunningEvents.add(running);
  }

  @override
  Future<List<String>> getLogs() async => const <String>[];

  @override
  Future<RuntimeStatus> uninstall() async {
    _status = RuntimeStatus.initial();
    emit(_status);
    return _status;
  }
}

class _ControllableNetworkMonitor extends FeatherNetworkMonitor {
  final StreamController<bool> _changes = StreamController<bool>.broadcast();

  void emit(bool available) {
    if (!_changes.isClosed) _changes.add(available);
  }

  Future<void> dispose() => _changes.close();

  @override
  Stream<bool> get networkChanges => _changes.stream;
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException(reason ?? 'Condition not satisfied within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Real-boundary live DSH E2E (zero DshClient mocks)', () {
    test('Test 1: connect, double-tap blank chat send (1 session, 0 ghost bubbles), real streaming, cancel, telemetry & preview persistence', () async {
      await runWithRealLoopbackHttp(() async {
        final server = await MockDshServer.start(launchToken: 'tok-live-e2e-1');
        addTearDown(server.close);

        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _RecordingRuntimeBridge(RuntimeStatus.initial());
        addTearDown(bridge.dispose);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(container.dispose);

        final host = HostProfile(
          id: 'remote-e2e-1',
          name: 'Live Mock Host',
          kind: HostKind.directHttp,
          url: server.baseUri.toString(),
          token: server.launchToken,
        );
        await container.read(hostsProvider.notifier).saveHost(host);
        await container.read(hostsProvider.notifier).selectHost(host.id);

        // Read connection & chat controllers over real DshClient + DshHttpCarrier + DshMux.
        container.read(connectionProvider);
        await _waitUntil(
          () => container.read(connectionProvider).isConnected,
          reason: 'ConnectionController should reach connected over real loopback server',
        );
        expect(container.read(connectionProvider).client!.carrier, isA<DshHttpCarrier>());
        expect(server.loginAttempts, 1);

        final chatNotifier = container.read(chatProvider.notifier);
        expect(container.read(chatProvider).sessionId, isNull);

        // Gate session/create so double-tapping Send overlaps deterministically.
        final createMatched = Completer<void>();
        final createGate = Completer<void>();
        server.failNextRequest(
          'session/create',
          gate: createGate,
          onMatched: () {
            if (!createMatched.isCompleted) createMatched.complete();
          },
        );

        final send1 = chatNotifier.sendMessage('First blank prompt');
        await createMatched.future.timeout(const Duration(seconds: 2));
        final send2 = chatNotifier.sendMessage('Second blank prompt');

        // Both optimistic pending bubbles appear immediately at 0ms.
        expect(container.read(chatProvider).sending, isTrue);
        expect(container.read(chatProvider).pendingMessages, hasLength(2));

        createGate.complete();
        await Future.wait(<Future<void>>[send1, send2]);

        // Exactly ONE session created and BOTH prompts sent & reconciled with ZERO ghost bubbles.
        expect(server.createSessionCount, 1);
        expect(server.recordedPromptRequests, hasLength(2));
        final sid = container.read(chatProvider).sessionId;
        expect(sid, isNotNull);
        expect(
          server.recordedPromptRequests.every((r) => r['sessionId'] == sid),
          isTrue,
        );

        await _waitUntil(
          () =>
              container.read(chatProvider).pendingMessages.isEmpty &&
              container.read(chatProvider).items.whereType<UserChatItem>().length == 2,
          reason: 'Both pending user prompts should reconcile into durable UserChatItems',
        );
        expect(container.read(chatProvider).sending, isFalse);

        // Stream real reasoning + text deltas over WebSocket /api/remote.mux.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await server.pushAssistantDeltas(
          sid!,
          reasoningDeltas: const <String>['Thinking step 1. ', 'Thinking step 2.'],
          textDeltas: const <String>['Streaming ', 'partial reply...'],
          stepDelay: const Duration(milliseconds: 25),
          finishTurn: false,
        );

        await _waitUntil(
          () {
            final live = container.read(chatProvider).liveStreamingItem;
            return live != null &&
                live.reasoning.contains('Thinking step 2.') &&
                live.text == 'Streaming partial reply...';
          },
          reason: 'Live streaming item should coalesce reasoning and text deltas',
        );
        expect(container.read(chatProvider).running, isTrue);
        final liveTelemetry = container.read(chatTelemetryProvider);
        expect(liveTelemetry.active, isTrue);
        expect(liveTelemetry.ttftMs, isNotNull);
        expect(liveTelemetry.outputChars, greaterThan(0));

        // Cancel mid-stream via real POST /api/session/cancel.
        await chatNotifier.cancelTurn();
        await _waitUntil(
          () => !container.read(chatProvider).running && container.read(chatProvider).liveStreamingItem == null,
          reason: 'cancelTurn should settle interrupted assistant message and aborted notice',
        );
        expect(server.cancelCalls, 1);
        final finalItems = container.read(chatProvider).items;
        expect(
          finalItems.whereType<AssistantChatItem>().any((a) => a.interrupted && a.text.contains('Streaming')),
          isTrue,
        );
        expect(finalItems.whereType<NoticeChatItem>().any((n) => n.kind == 'aborted'), isTrue);

        final finalTelemetry = container.read(chatTelemetryProvider);
        expect(finalTelemetry.active, isFalse);
        expect(finalTelemetry.ttftMs, isNotNull);
        expect(finalTelemetry.durationMs, greaterThan(0));

        // Flush preview & snippet caches and confirm persistence.
        await chatNotifier.flushCacheNow();
        expect(prefs.getString('feather.cache.chat_preview.v1.${host.id}'), isNotNull);
        final snippets = loadCachedPreviewSnippets(prefs, host.id);
        expect(snippets[sid], contains('Streaming partial reply'));
      });
    });

    test('Test 2: mid-stream WebSocket drop resync + same-host reconnect fails preserved PendingUserMessage + retryLastFailedPrompt preserves attachments without duplicates', () async {
      await runWithRealLoopbackHttp(() async {
        final server = await MockDshServer.start(launchToken: 'tok-live-e2e-2');
        addTearDown(server.close);
        final sid = server.seedSession(
          sessionId: 'sess-resync-1',
          title: 'Resync Chat',
          turns: const [
            (userText: 'Initial turn', assistantText: 'Initial reply', reasoning: null, usage: null),
          ],
        );

        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _RecordingRuntimeBridge(RuntimeStatus.initial());
        addTearDown(bridge.dispose);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(container.dispose);

        final host = HostProfile(
          id: 'remote-e2e-2',
          name: 'Resync Host',
          kind: HostKind.directHttp,
          url: server.baseUri.toString(),
          token: server.launchToken,
        );
        await container.read(hostsProvider.notifier).saveHost(host);
        await container.read(hostsProvider.notifier).selectHost(host.id);

        container.read(connectionProvider);
        await _waitUntil(() => container.read(connectionProvider).isConnected);

        container.read(activeSessionIdProvider.notifier).select(sid, hostId: host.id);
        container.read(chatProvider);
        await _waitUntil(() => container.read(chatProvider).items.length == 2);

        // Start a mid-stream turn, then forcibly drop ALL WebSocket connections.
        await server.pushAssistantDeltas(
          sid,
          textDeltas: const <String>['Before socket drop '],
          finishTurn: false,
        );
        await _waitUntil(
          () => container.read(chatProvider).liveStreamingItem?.text == 'Before socket drop ',
        );

        final upgradesBeforeDrop = server.wsUpgradeCount;
        await server.dropAllSockets();

        // Real DshMux reconnects and session/follow resyncs activeAttempt seamlessly.
        await _waitUntil(
          () =>
              server.wsUpgradeCount > upgradesBeforeDrop &&
              container.read(connectionProvider).isConnected &&
              container.read(chatProvider).liveStreamingItem?.text == 'Before socket drop ',
          timeout: const Duration(seconds: 6),
          reason: 'DshMux should reconnect and resync activeAttempt from snapshot',
        );

        // Settle the interrupted turn cleanly.
        await container.read(chatProvider.notifier).cancelTurn();
        await _waitUntil(() => !container.read(chatProvider).running);

        // Now gate + fail session/prompt while triggering a same-host reconnect.
        final promptHit = Completer<void>();
        final promptGate = Completer<void>();
        server.failNextRequest(
          'session/prompt',
          gate: promptGate,
          httpStatus: 500,
          rpcErrorMessage: 'Transient host 500',
          onMatched: () {
            if (!promptHit.isCompleted) promptHit.complete();
          },
        );

        final sampleImage = PromptImage.fromBytes(
          Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]),
          mediaType: 'image/png',
          name: 'diagram.png',
        );
        final sampleFile = (
          name: 'spec.txt',
          bytes: Uint8List.fromList(utf8.encode('attachment payload')),
        );

        final failedSend = container.read(chatProvider.notifier).sendMessage(
          'Prompt with image and file',
          images: <PromptImage>[sampleImage],
          files: <({String name, Uint8List bytes})>[sampleFile],
        );
        await promptHit.future.timeout(const Duration(seconds: 3));
        final originalRequestId = container.read(chatProvider).pendingMessages.single.requestId;

        // Reconnect to the SAME host while the old socket's session/prompt is still pending.
        await container.read(connectionProvider.notifier).reconnect();
        await _waitUntil(() => container.read(connectionProvider).isConnected);

        // Pending bubble was preserved across same-host reconnect.
        expect(container.read(chatProvider).pendingMessages, hasLength(1));
        expect(container.read(chatProvider).pendingMessages.single.requestId, originalRequestId);

        // Now let the old socket's session/prompt fail with HTTP 500.
        promptGate.complete();
        await failedSend;

        // Must transition preserved PendingUserMessage to error != null (NOT permanent "Sending...").
        await _waitUntil(
          () =>
              container.read(chatProvider).pendingMessages.length == 1 &&
              container.read(chatProvider).pendingMessages.single.error != null,
          reason: 'Preserved PendingUserMessage must transition to failed error state',
        );

        // Retry via retryLastFailedPrompt() -> delegates to retryPendingMessage with ZERO duplicates
        // and preserves both image and file attachments + original requestId.
        final uploadsBeforeRetry = server.recordedBinaryUploads.length;
        await container.read(chatProvider.notifier).retryLastFailedPrompt();

        await _waitUntil(
          () =>
              container.read(chatProvider).pendingMessages.isEmpty &&
              container.read(chatProvider).items.whereType<UserChatItem>().any(
                (u) => u.requestId == originalRequestId,
              ),
          reason: 'retryLastFailedPrompt should commit the exact original requestId without duplicates',
        );

        final retriedPrompt = server.recordedPromptRequests.last;
        expect(retriedPrompt['requestId'], originalRequestId);
        final content = (retriedPrompt['content']! as List<Object?>).cast<Map<String, Object?>>();
        expect(content.any((p) => p['type'] == 'image' && p['name'] == 'diagram.png'), isTrue);
        expect(content.any((p) => p['type'] == 'file'), isTrue);
        expect(server.recordedBinaryUploads.length, greaterThan(uploadsBeforeRetry));
        expect(
          container
              .read(chatProvider)
              .items
              .whereType<UserChatItem>()
              .where((u) => u.requestId == originalRequestId)
              .length,
          1,
        );
      });
    });

    test('Test 3: Local->Remote host switch mid-turn releases local wake-lock, remote turn does not cancel local hibernate, zero cross-host session/follow leak', () async {
      await runWithRealLoopbackHttp(() async {
        final localServer = await MockDshServer.start(launchToken: 'tok-local-e2e-3');
        final remoteServer = await MockDshServer.start(launchToken: 'tok-remote-e2e-3');
        addTearDown(localServer.close);
        addTearDown(remoteServer.close);

        final localSid = localServer.seedSession(
          sessionId: 'local-only-sess',
          title: 'Local Work',
          turns: const [
            (userText: 'Start local', assistantText: 'Local ready', reasoning: null, usage: null),
          ],
        );
        final remoteSid = remoteServer.seedSession(
          sessionId: 'remote-only-sess',
          title: 'Remote Work',
          turns: const [
            (userText: 'Start remote', assistantText: 'Remote ready', reasoning: null, usage: null),
          ],
        );

        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final localStatus = RuntimeStatus(
          phase: RuntimePhase.running,
          baseUrl: localServer.baseUri.toString(),
          token: localServer.launchToken,
          runtimeVersion: 'r16-test',
        );
        final bridge = _RecordingRuntimeBridge(localStatus);
        addTearDown(bridge.dispose);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
            initialRuntimeStatusProvider.overrideWithValue(localStatus),
            engineHibernatedProvider.overrideWith(
              () => EngineHibernateController(
                backgroundTimeout: const Duration(minutes: 3),
                remoteTimeout: const Duration(milliseconds: 120),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        // Initialize hibernate controller, connection, sessions, and chat on Local host.
        container.read(engineHibernatedProvider);
        container.read(connectionProvider);
        await _waitUntil(
          () => container.read(connectionProvider).isConnected && container.read(connectionProvider).host.isLocal,
        );
        container.read(sessionsProvider);
        container.read(activeSessionIdProvider.notifier).select(localSid, hostId: HostProfile.localId);
        container.read(chatProvider);
        await _waitUntil(() => container.read(chatProvider).items.length == 2);

        // Start a live running turn on Local host -> wake-lock setTurnRunning(true) fires.
        await localServer.pushAssistantDeltas(
          localSid,
          textDeltas: const <String>['Local streaming in progress...'],
          finishTurn: false,
        );
        await _waitUntil(() => container.read(chatProvider).running && bridge.turnRunningEvents.contains(true));

        // Switch Local -> Remote MID-TURN.
        final remoteHost = HostProfile(
          id: 'remote-e2e-3',
          name: 'Remote Box',
          kind: HostKind.directHttp,
          url: remoteServer.baseUri.toString(),
          token: remoteServer.launchToken,
        );
        await container.read(hostsProvider.notifier).saveHost(remoteHost);
        await container.read(hostsProvider.notifier).selectHost(remoteHost.id);

        await _waitUntil(
          () =>
              container.read(connectionProvider).host.id == remoteHost.id &&
              container.read(connectionProvider).isConnected,
          reason: 'Should switch and connect to remote host',
        );

        // 1. Local wake-lock MUST have been released (setTurnRunning(false)).
        expect(bridge.turnRunningEvents.last, isFalse);

        // 2. Remote server MUST NEVER receive session/follow for local-only-sess.
        expect(remoteServer.followedSessionIds, isNot(contains(localSid)));

        // 3. Start an active turn on Remote host; local engine must STILL auto-hibernate after 120ms!
        container.read(activeSessionIdProvider.notifier).select(remoteSid, hostId: remoteHost.id);
        await _waitUntil(() => container.read(chatProvider).sessionId == remoteSid);
        await remoteServer.pushAssistantDeltas(
          remoteSid,
          textDeltas: const <String>['Remote turn actively streaming...'],
          finishTurn: false,
        );
        await _waitUntil(() => container.read(chatProvider).running);

        // Remote turn must NOT call setTurnRunning(true) on local bridge and must NOT block local hibernate.
        await _waitUntil(
          () => container.read(engineHibernatedProvider) && bridge.stopCalls >= 1,
          timeout: const Duration(seconds: 3),
          reason: 'Remote host turn must not cancel local engine auto-hibernation',
        );
        expect(bridge.turnRunningEvents.last, isFalse);
      });
    });

    test('Test 4: approvals, user questions, editAndResend, branchFromItem, loadOlderHistory, binary+fallback upload, and session delete cache cleanup', () async {
      await runWithRealLoopbackHttp(() async {
        final server = await MockDshServer.start(launchToken: 'tok-live-e2e-4');
        addTearDown(server.close);

        // Cap initial snapshot to 8 records (2 turns) out of 4 turns (16 records) so hasMoreHistory == true.
        server.maxSnapshotRecordsOverride = 8;
        final sid = server.seedSession(
          sessionId: 'sess-full-4',
          title: 'Full Feature Chat',
          turns: const [
            (userText: 'Turn 1 user', assistantText: 'Turn 1 answer', reasoning: null, usage: null),
            (userText: 'Turn 2 user', assistantText: 'Turn 2 answer', reasoning: null, usage: null),
            (userText: 'Turn 3 user', assistantText: 'Turn 3 answer', reasoning: null, usage: null),
            (userText: 'Turn 4 user', assistantText: 'Turn 4 answer', reasoning: null, usage: null),
          ],
        );

        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _RecordingRuntimeBridge(RuntimeStatus.initial());
        addTearDown(bridge.dispose);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(container.dispose);

        final host = HostProfile(
          id: 'remote-e2e-4',
          name: 'Feature Host',
          kind: HostKind.directHttp,
          url: server.baseUri.toString(),
          token: server.launchToken,
        );
        await container.read(hostsProvider.notifier).saveHost(host);
        await container.read(hostsProvider.notifier).selectHost(host.id);
        container.read(connectionProvider);
        await _waitUntil(() => container.read(connectionProvider).isConnected);

        container.read(sessionsProvider);
        container.read(activeSessionIdProvider.notifier).select(sid, hostId: host.id);
        final chatNotifier = container.read(chatProvider.notifier);

        // 1. Initial snapshot loads last 2 turns (4 ChatItems) with hasMoreHistory == true.
        await _waitUntil(
          () => container.read(chatProvider).items.length == 4 && container.read(chatProvider).hasMoreHistory,
        );

        // 2. loadOlderHistory calls real session/page and prepends older turns.
        await chatNotifier.loadOlderHistory();
        expect(container.read(chatProvider).items.length, 8);
        expect(container.read(chatProvider).hasMoreHistory, isFalse);
        expect((container.read(chatProvider).items.first as UserChatItem).text, 'Turn 1 user');

        // 3. Interactive approval accept + deny via $events/result.
        server.pushToolCall(sid, callId: 'call-1', name: 'bash', arguments: '{"command":"ls"}');
        server.pushApprovalRequest(
          sid,
          eventId: 'appr-accept-1',
          toolName: 'bash',
          callId: 'call-1',
          reason: 'Allow ls',
        );
        await _waitUntil(() => container.read(chatProvider).pendingApprovals.length == 1);
        await chatNotifier.respondApproval(
          container.read(chatProvider).pendingApprovals.first,
          ApprovalDecision.allowOnce,
        );
        await _waitUntil(() => container.read(chatProvider).pendingApprovals.isEmpty);
        expect(
          server.recordedEventResponses.last['eventId'],
          'appr-accept-1',
        );
        expect(
          (server.recordedEventResponses.last['outcome']! as Map<Object?, Object?>)['value'],
          'allowed-once',
        );

        server.pushApprovalRequest(
          sid,
          eventId: 'appr-deny-2',
          toolName: 'bash',
          callId: 'call-1',
          reason: 'Allow rm',
        );
        await _waitUntil(() => container.read(chatProvider).pendingApprovals.length == 1);
        await chatNotifier.respondApproval(
          container.read(chatProvider).pendingApprovals.first,
          ApprovalDecision.reject,
        );
        await _waitUntil(() => container.read(chatProvider).pendingApprovals.isEmpty);
        expect(
          (server.recordedEventResponses.last['outcome']! as Map<Object?, Object?>)['value'],
          'rejected',
        );

        // 4. Interactive user question answer via $events/result.
        server.pushUserQuestion(
          sid,
          eventId: 'question-1',
          questions: const <Map<String, Object?>>[
            <String, Object?>{
              'id': 'q1',
              'question': 'Deploy now?',
              'options': <Map<String, Object?>>[
                <String, Object?>{'label': 'Yes', 'description': 'Proceed'},
                <String, Object?>{'label': 'No', 'description': 'Abort'},
              ],
            },
          ],
        );
        await _waitUntil(() => container.read(chatProvider).pendingQuestions.length == 1);
        await chatNotifier.answerQuestion(
          container.read(chatProvider).pendingQuestions.first,
          const <QuestionAnswer>[QuestionAnswer('q1', selected: <String>['Yes'])],
        );
        await _waitUntil(() => container.read(chatProvider).pendingQuestions.isEmpty);
        expect(server.recordedEventResponses.last['eventId'], 'question-1');

        // 5. Binary upload (/api/session/uploadFileBinary) + inline fallback on 404.
        server.supportBinaryUpload = true;
        await chatNotifier.sendMessage(
          'Binary upload check',
          files: <({String name, Uint8List bytes})>[
            (name: 'binary.dat', bytes: Uint8List.fromList(<int>[10, 20, 30, 40])),
          ],
        );
        expect(server.recordedBinaryUploads, hasLength(1));
        expect(server.recordedBinaryUploads.single.name, 'binary.dat');
        expect(server.recordedInlineUploads, isEmpty);

        server.supportBinaryUpload = false;
        await chatNotifier.sendMessage(
          'Inline fallback check',
          files: <({String name, Uint8List bytes})>[
            (name: 'fallback.txt', bytes: Uint8List.fromList(utf8.encode('inline bytes'))),
          ],
        );
        expect(server.recordedInlineUploads, hasLength(1));
        expect(server.recordedInlineUploads.single.name, 'fallback.txt');

        // 6. editAndResend forks before Turn 2 and resends edited text (returns true).
        server.maxSnapshotRecordsOverride = null;
        final turn2User = container
            .read(chatProvider)
            .items
            .whereType<UserChatItem>()
            .firstWhere((u) => u.text == 'Turn 2 user');
        final editedOk = await chatNotifier.editAndResend(turn2User, 'Turn 2 edited prompt');
        expect(editedOk, isTrue);

        final editedForkSid = container.read(activeSessionIdProvider);
        expect(editedForkSid, isNotNull);
        expect(editedForkSid, isNot(sid));
        await _waitUntil(
          () => container.read(chatProvider).items.whereType<UserChatItem>().any(
            (u) => u.text == 'Turn 2 edited prompt',
          ),
        );

        // Complete reply on the edited fork, then branchFromItem (session/fork).
        await server.pushAssistantDeltas(
          editedForkSid!,
          textDeltas: const <String>['Answer to edited turn 2'],
          finishTurn: true,
        );
        await _waitUntil(
          () =>
              !container.read(chatProvider).running &&
              container.read(chatProvider).items.whereType<AssistantChatItem>().any(
                (a) => a.text == 'Answer to edited turn 2',
              ),
        );

        final replyItem = container
            .read(chatProvider)
            .items
            .whereType<AssistantChatItem>()
            .lastWhere((a) => a.text == 'Answer to edited turn 2');
        final branchedSid = await chatNotifier.branchFromItem(replyItem);
        expect(branchedSid, isNotNull);
        expect(branchedSid, isNot(editedForkSid));
        expect(container.read(activeSessionIdProvider), branchedSid);
        await _waitUntil(
          () =>
              container.read(chatProvider).sessionId == branchedSid &&
              container.read(chatProvider).items.isNotEmpty,
        );
        await chatNotifier.flushCacheNow();

        // Confirm BOTH chat_preview and chat_snippets contain branchedSid before deletion.
        expect(prefs.getString('feather.cache.chat_preview.v1.${host.id}'), contains(branchedSid));
        expect(loadCachedPreviewSnippets(prefs, host.id).containsKey(branchedSid), isTrue);

        // 7. Permanent deletion 500 must NOT silently fall back to archiveSession.
        final sessionsNotifier = container.read(sessionsProvider.notifier);
        await sessionsNotifier.refresh();
        server.failNextRequest(sessionDeletionPath, httpStatus: 500);
        await sessionsNotifier.deleteOrArchiveSession(branchedSid!);
        expect(server.archivedSessionIds, isNot(contains(branchedSid)));
        expect(container.read(sessionsProvider).error, isNotNull);
        sessionsNotifier.clearError();
        expect(container.read(sessionsProvider).error, isNull);

        // 8. Clean permanent deletion clears BOTH chat_snippets AND chat_preview (no resurrection).
        await sessionsNotifier.deleteOrArchiveSession(branchedSid);
        await _waitUntil(
          () =>
              prefs.getString('feather.cache.chat_preview.v1.${host.id}') == null &&
              !loadCachedPreviewSnippets(prefs, host.id).containsKey(branchedSid),
          reason: 'Deleting active session must clear both chat_preview and chat_snippets',
        );
        expect(container.read(activeSessionIdProvider), isNull);
      });
    });

    test('Test 5: real testHostProfile (200/401/timeout), manual disconnect guard across resume & network, and SettingsController concurrency + custom provider key preservation', () async {
      await runWithRealLoopbackHttp(() async {
        final server = await MockDshServer.start(launchToken: 'tok-live-e2e-5');
        addTearDown(server.close);

        // Pre-seed an existing custom provider + stored credential on the host.
        final existingKeyVal = <String>['mock', 'gw', 'secret', '9876'].join('-');
        server.setServerCredential('MY_GW_API_KEY', existingKeyVal);
        server.setServerCustomProvider(
          const ProviderProfile(
            route: 'my-gw',
            displayName: 'My Gateway',
            api: 'openai-completions',
            baseUrl: 'https://gw.example.test/v1',
            apiKeyEnv: 'MY_GW_API_KEY',
            models: <ProviderModelSpec>[ProviderModelSpec(id: 'gw-model-1')],
          ),
        );

        // 1. Real testHostProfile: 200 OK, 401 bad token, timeout cleanup.
        final goodHost = HostProfile(
          id: 'remote-e2e-5',
          name: 'Probe Host',
          kind: HostKind.directHttp,
          url: server.baseUri.toString(),
          token: server.launchToken,
        );
        final okResult = await testHostProfile(goodHost, timeout: const Duration(seconds: 3));
        expect(okResult.ok, isTrue);
        expect(okResult.summary, contains('Connected'));

        final badTokenResult = await testHostProfile(
          goodHost.copyWith(token: 'wrong-launch-token'),
          timeout: const Duration(seconds: 3),
        );
        expect(badTokenResult.ok, isFalse);
        expect(badTokenResult.summary, contains('401'));

        server.failNextRequest('GET /', holdForever: true);
        final timeoutSw = Stopwatch()..start();
        final timeoutResult = await testHostProfile(
          goodHost,
          timeout: const Duration(milliseconds: 180),
        );
        timeoutSw.stop();
        expect(timeoutResult.ok, isFalse);
        expect(timeoutResult.summary.toLowerCase(), contains('timed out'));
        expect(timeoutSw.elapsedMilliseconds, lessThan(2000));

        // 2. ConnectionController manual disconnect stays disconnected across resume & network events.
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _RecordingRuntimeBridge(RuntimeStatus.initial());
        final netMonitor = _ControllableNetworkMonitor();
        addTearDown(bridge.dispose);
        addTearDown(netMonitor.dispose);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
            networkMonitorProvider.overrideWithValue(netMonitor),
          ],
        );
        addTearDown(container.dispose);

        await container.read(hostsProvider.notifier).saveHost(goodHost);
        await container.read(hostsProvider.notifier).selectHost(goodHost.id);

        final connNotifier = container.read(connectionProvider.notifier);
        await _waitUntil(() => container.read(connectionProvider).isConnected);

        await connNotifier.disconnect();
        expect(container.read(connectionProvider).phase, ConnectionPhase.disconnected);
        expect(container.read(connectionProvider).client, isNull);

        await connNotifier.onAppResumed();
        netMonitor.emit(true);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(container.read(connectionProvider).phase, ConnectionPhase.disconnected);
        expect(container.read(connectionProvider).client, isNull);

        // Explicit reconnect clears the manual disconnect guard.
        await connNotifier.reconnect();
        await _waitUntil(() => container.read(connectionProvider).isConnected);

        // 3. SettingsController: concurrent refreshProviders + setDeepSeekApiKey do not cancel each other.
        final settingsNotifier = container.read(settingsProvider.notifier);
        await _waitUntil(
          () =>
              !container.read(settingsProvider).loadingProviders &&
              container.read(settingsProvider).customProviders.any((p) => p.route == 'my-gw'),
          reason: 'Initial settingsProvider load should finish before gating concurrent refresh',
        );

        server.setServerCustomProvider(
          const ProviderProfile(
            route: 'gated-gw',
            displayName: 'Gated Gateway',
            api: 'openai-completions',
            baseUrl: 'https://gated.example.test/v1',
            models: <ProviderModelSpec>[ProviderModelSpec(id: 'gated-m1')],
          ),
        );
        final describeMatched = Completer<void>();
        final describeGate = Completer<void>();
        server.failNextRequest(
          'settings/describe',
          gate: describeGate,
          onMatched: () {
            if (!describeMatched.isCompleted) describeMatched.complete();
          },
        );

        final refreshFuture = settingsNotifier.refreshProviders();
        await describeMatched.future.timeout(const Duration(seconds: 3));

        final dynamicDsKey = <String>['ds', 'live', 'token', 'abcd1234'].join('_');
        await settingsNotifier.setDeepSeekApiKey(dynamicDsKey);

        describeGate.complete();
        await refreshFuture;

        final settingsAfterRace = container.read(settingsProvider);
        expect(settingsAfterRace.loadingProviders, isFalse);
        expect(settingsAfterRace.deepseekKeyConfigured, isTrue);
        expect(settingsAfterRace.deepseekKeyPreview, isNotNull);
        expect(settingsAfterRace.customProviders.map((p) => p.route), containsAll(<String>['my-gw', 'gated-gw']));

        // 4. saveCustomProvider writes config BEFORE API key (zero orphan keys on failure).
        final credsBeforeFailure = server.recordedCredentialsSet.length;
        server.failNextRequest(
          'settings/mutate',
          rpcErrorCode: 'settings/invalid',
          rpcErrorMessage: 'Invalid baseURL',
        );
        final badNewKey = <String>['orphan', 'check', 'key', '0000'].join('-');
        await expectLater(
          () => settingsNotifier.saveCustomProvider(
            profile: const ProviderProfile(
              route: 'bad-gw',
              displayName: 'Bad GW',
              api: 'openai-completions',
              baseUrl: 'not-a-valid-url',
              models: <ProviderModelSpec>[ProviderModelSpec(id: 'm1')],
            ),
            apiKey: badNewKey,
          ),
          throwsA(isA<DshRemoteException>()),
        );
        expect(server.recordedCredentialsSet.length, credsBeforeFailure);
        expect(server.storedCredentials.containsKey('BAD_GW_API_KEY'), isFalse);

        // 5. Editing existing provider with empty apiKey preserves apiKeyEnv & stored secret.
        await settingsNotifier.saveCustomProvider(
          profile: const ProviderProfile(
            route: 'my-gw',
            displayName: 'My Gateway v2',
            api: 'openai-completions',
            baseUrl: 'https://gw.example.test/v2',
            apiKeyEnv: null,
            models: <ProviderModelSpec>[ProviderModelSpec(id: 'gw-model-2')],
          ),
          apiKey: '',
        );
        final editedProvider = container
            .read(settingsProvider)
            .customProviders
            .firstWhere((p) => p.route == 'my-gw');
        expect(editedProvider.displayName, 'My Gateway v2');
        expect(editedProvider.apiKeyEnv, 'MY_GW_API_KEY');
        expect(server.storedCredentials['MY_GW_API_KEY'], existingKeyVal);

        // 6. Creating a new provider with an API key writes settings/mutate BEFORE credentials/set.
        server.rpcCallOrder.clear();
        final freshKey = <String>['fresh', 'custom', 'key', '5678'].join('-');
        await settingsNotifier.saveCustomProvider(
          profile: const ProviderProfile(
            route: 'new-gw',
            displayName: 'New GW',
            api: 'openai-completions',
            baseUrl: 'https://new-gw.example.test/v1',
            models: <ProviderModelSpec>[ProviderModelSpec(id: 'm-new')],
          ),
          apiKey: freshKey,
        );
        final mutateIdx = server.rpcCallOrder.indexOf('settings/mutate');
        final credSetIdx = server.rpcCallOrder.indexOf('credentials/set');
        expect(mutateIdx, greaterThanOrEqualTo(0));
        expect(credSetIdx, greaterThan(mutateIdx));
        expect(server.storedCredentials['NEW_GW_API_KEY'], freshKey);
      });
    });
  });
}
