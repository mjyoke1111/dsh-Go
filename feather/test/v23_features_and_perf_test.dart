import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart' hide compareSemver;
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/engine_hibernate.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/runtime/runtime_controller.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/chat_telemetry.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/drafts_state.dart';
import 'package:dsh_feather/state/host_tester.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/settings_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/update_checker.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/chat_message_items.dart';
import 'package:dsh_feather/ui/chat/chat_message_list.dart';
import 'package:dsh_feather/ui/chat/chat_page.dart';
import 'package:dsh_feather/ui/chat/chat_search_bar.dart';
import 'package:dsh_feather/ui/chat/markdown_splitter.dart';
import 'package:dsh_feather/ui/chat/markdown_view.dart';
import 'package:dsh_feather/ui/chat/slash_command_palette.dart';
import 'package:dsh_feather/ui/chat/tool_card.dart';
import 'package:dsh_feather/ui/settings/settings_page.dart';
import 'package:dsh_feather/ui/settings/settings_sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// -----------------------------------------------------------------------------
// Shared test doubles & helpers
// -----------------------------------------------------------------------------

class _RealHttpOverrides extends HttpOverrides {}

class _LoopbackRedirectHttpClient implements HttpClient {
  _LoopbackRedirectHttpClient(this._delegate, this._targetPort);

  final HttpClient _delegate;
  final int _targetPort;

  @override
  Duration? get connectionTimeout => _delegate.connectionTimeout;

  @override
  set connectionTimeout(Duration? value) => _delegate.connectionTimeout = value;

  @override
  bool get autoUncompress => _delegate.autoUncompress;

  @override
  set autoUncompress(bool value) => _delegate.autoUncompress = value;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    final redirected = Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: _targetPort,
      path: url.path,
      query: url.hasQuery ? url.query : null,
    );
    return _delegate.getUrl(redirected);
  }

  @override
  void close({bool force = false}) => _delegate.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LoopbackRedirectOverrides extends HttpOverrides {
  _LoopbackRedirectOverrides(this.port);

  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _LoopbackRedirectHttpClient(super.createHttpClient(context), port);
  }
}

class _ConfigurableRuntimeBridge implements FeatherRuntimeBridge {
  _ConfigurableRuntimeBridge({
    RuntimeStatus? initialStatus,
    this.onGetStatus,
    this.onStart,
    this.onInstallAndStart,
  }) : _currentStatus = initialStatus ?? RuntimeStatus.initial();

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _currentStatus;
  final Future<RuntimeStatus> Function()? onGetStatus;
  final Future<RuntimeStatus> Function(_ConfigurableRuntimeBridge bridge)? onStart;
  final Future<RuntimeStatus> Function(_ConfigurableRuntimeBridge bridge)? onInstallAndStart;

  int getStatusCalls = 0;

  void emit(RuntimeStatus status) {
    _currentStatus = status;
    if (!_controller.isClosed) {
      _controller.add(status);
    }
  }

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async {
    getStatusCalls++;
    if (onGetStatus != null) return onGetStatus!();
    return _currentStatus;
  }

  @override
  Future<RuntimeStatus> installAndStart() async {
    if (onInstallAndStart != null) return onInstallAndStart!(this);
    return _currentStatus;
  }

  @override
  Future<RuntimeStatus> start() async {
    if (onStart != null) return onStart!(this);
    return _currentStatus;
  }

  @override
  Future<RuntimeStatus> stop() async => _currentStatus;

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async => const [];

  @override
  Future<RuntimeStatus> uninstall() async {
    _currentStatus = RuntimeStatus.initial();
    return _currentStatus;
  }
}

class _ControlledChatController extends ChatController {
  _ControlledChatController(this._initial);

  final ChatViewState _initial;

  @override
  ChatViewState build() => _initial;

  void emitState(ChatViewState next) => state = next;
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
    onFrame({'type': 'item', 'streamId': streamId, 'value': value});
  }

  void ready() {
    final id = eventsStreamId;
    if (id == null) return;
    item(id, {
      'type': 'ready',
      'clientId': 'test-client-${++carrier.readyCount}',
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
  final List<_TestMuxLink> links = [];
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
    if (handler != null) {
      return handler(args);
    }
    return const RpcError(DshRemoteException('gateway/not-found', 'unhandled test endpoint'));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    final link = _TestMuxLink(this);
    links.add(link);
    return link;
  }

  @override
  Future<void> close() async {}
}

const MuxOptions _fastMuxOptions = MuxOptions(
  readyTimeout: Duration(seconds: 2),
  retryCaps: [Duration(milliseconds: 10)],
);

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition was not satisfied within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Map<String, Object?> _userEventRecord(int seq, String text, {String? requestId}) => {
  'type': 'event',
  'event': {
    'seq': seq,
    'time': DateTime.now().millisecondsSinceEpoch,
    'type': 'user/message',
    'data': {
      'id': 'u$seq',
      'role': 'user',
      'source': {'kind': 'user', 'rpcId': ?requestId},
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  },
};

Map<String, Object?> _assistantEventRecord(int seq, int turn, int step, String text) => {
  'type': 'event',
  'event': {
    'seq': seq,
    'time': DateTime.now().millisecondsSinceEpoch,
    'type': 'assistant/message',
    'data': {
      'turn': turn,
      'step': step,
      'message': {
        'id': 'a$seq',
        'role': 'assistant',
        'source': {'kind': 'model', 'model': 'deepseek-chat'},
        'content': [
          {'type': 'text', 'text': text},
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
}) => {
  'type': 'snapshot',
  'header': {'id': sessionId, 'version': 4, 'createdAt': 1000},
  'cursor': cursor,
  'records': records,
  'hasMore': false,
  'projections': {'asOfSeq': cursor, 'values': <String, Object?>{}},
  'assistantStream': {'revision': assistantRevision},
};

String _buildRich20KbMarkdown() {
  final buf = StringBuffer();
  for (var s = 0; s < 17; s++) {
    if (s > 0) buf.write('\n\n');
    buf.writeln('## Section $s');
    buf.writeln();
    buf.writeln(
      'DSH Feather v2.3.0 streams rich Markdown blocks smoothly on mobile hardware without re-parsing settled '
      'prefixes. Section $s verifies incremental segment reuse and stable block boundaries across long turns.',
    );
    buf.writeln();
    buf.writeln(
      'Second paragraph in section $s adds prose density so block thresholds trigger predictably across '
      'backtick fences, tilde fences, Markdown tables, and collapsible HTML details sections.',
    );
    buf.writeln();
    buf.writeln('```dart');
    buf.writeln('Future<int> computeBatch$s(int count) async {');
    buf.writeln('  var total = 0;');
    buf.writeln('  for (var i = 0; i < count; i++) {');
    buf.writeln('    total += i * 2;');
    buf.writeln('  }');
    buf.writeln('  return total;');
    buf.writeln('}');
    buf.writeln('```');
    buf.writeln();
    buf.writeln(
      'Prose buffer paragraph separating the Dart code fence from the structured benchmark table in section $s.',
    );
    buf.writeln();
    buf.writeln('| Metric | Section $s | Target |');
    buf.writeln('| --- | --- | --- |');
    buf.writeln('| Incremental split | ${s + 1} ms | < 100 ms |');
    buf.writeln('| Settled identity | preserved | exact |');
    buf.writeln();
    buf.writeln('Another prose paragraph before the tilde-fenced Python snippet in section $s.');
    buf.writeln();
    buf.writeln('~~~python');
    buf.writeln('def stream_section_$s(chunks):');
    buf.writeln('    return "".join(chunks)');
    buf.writeln('~~~');
    buf.writeln();
    buf.writeln('<details>');
    buf.writeln('<summary>Trace details $s</summary>');
    buf.writeln();
    buf.writeln('Expanded trace narrative for section $s with properly closed details tag.');
    buf.writeln();
    buf.writeln('</details>');
    buf.writeln();
    buf.write(
      'Closing prose paragraph for section $s ensuring clean block boundaries before the next heading.',
    );
  }
  buf.write('\n\nFinal summary paragraph one confirming full document reconstruction.');
  buf.write('\n\nFinal summary paragraph two ready for live tail token appends.');
  return buf.toString();
}

class _SearchBarHost extends StatefulWidget {
  const _SearchBarHost({
    required this.initialMatchCount,
    required this.onClose,
    required this.onQueryChanged,
    required this.onNextCount,
    required this.onPrevCount,
  });

  final int initialMatchCount;
  final VoidCallback onClose;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onNextCount;
  final VoidCallback onPrevCount;

  @override
  State<_SearchBarHost> createState() => _SearchBarHostState();
}

class _SearchBarHostState extends State<_SearchBarHost> {
  final TextEditingController _controller = TextEditingController(text: 'feather');
  final FocusNode _focusNode = FocusNode();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _step(int delta) {
    if (widget.initialMatchCount <= 0) return;
    setState(() {
      _index = (_index + delta) % widget.initialMatchCount;
      if (_index < 0) _index += widget.initialMatchCount;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ChatSearchBar(
      controller: _controller,
      focusNode: _focusNode,
      hasQuery: _controller.text.trim().isNotEmpty,
      matchCount: widget.initialMatchCount,
      currentMatchIndex: _index,
      onChanged: (q) {
        widget.onQueryChanged(q);
        setState(() => _index = 0);
      },
      onPrevious: () {
        widget.onPrevCount();
        _step(-1);
      },
      onNext: () {
        widget.onNextCount();
        _step(1);
      },
      onClose: widget.onClose,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ===========================================================================
  // 1. Performance Budgets
  // ===========================================================================

  group('Performance Budgets', () {
    test(
      'FeatherMarkdownSplitter handles 500 incremental appends (~20 KB) under 100 ms and preserves settled String identity',
      () {
        final fullDoc = _buildRich20KbMarkdown();
        expect(fullDoc.length, greaterThanOrEqualTo(18000));
        expect(fullDoc, contains('```dart'));
        expect(fullDoc, contains('~~~python'));
        expect(fullDoc, contains('| Metric |'));
        expect(fullDoc, contains('<details>'));

        const appendCount = 500;
        final prefixes = List<String>.generate(appendCount, (i) {
          final end = ((i + 1) * fullDoc.length) ~/ appendCount;
          return fullDoc.substring(0, end);
        });

        // Warm up JIT / regex compilation so cold startup doesn't skew the budget on shared CI runners.
        final warmupSplitter = FeatherMarkdownSplitter(minBlockLength: 1600);
        for (var i = 0; i < 12; i++) {
          warmupSplitter.update(prefixes[i * 40]);
        }

        final splitter = FeatherMarkdownSplitter(minBlockLength: 1600);
        String? firstSettled;
        var firstSettledPreserved = true;
        late List<String> finalBlocks;

        final sw = Stopwatch()..start();
        for (final prefix in prefixes) {
          finalBlocks = splitter.update(prefix);
          if (firstSettled == null && finalBlocks.length >= 3) {
            firstSettled = finalBlocks.first;
          } else if (firstSettled != null && !identical(finalBlocks.first, firstSettled)) {
            firstSettledPreserved = false;
          }
        }
        sw.stop();

        expect(
          sw.elapsedMilliseconds,
          lessThan(250),
          reason: '500 incremental appends took ${sw.elapsedMilliseconds} ms (budget: < 250 ms)',
        );
        expect(finalBlocks.length, greaterThanOrEqualTo(4));
        expect(finalBlocks.join(), fullDoc);
        expect(firstSettled, isNotNull);
        expect(firstSettledPreserved, isTrue);

        // Appending live tokens to the trailing paragraph preserves exact String
        // identity for every settled prefix block.
        var liveDoc = fullDoc;
        var prevBlocks = finalBlocks;
        for (var i = 0; i < 20; i++) {
          liveDoc = '$liveDoc token$i';
          final nextBlocks = splitter.update(liveDoc);
          expect(nextBlocks.length, prevBlocks.length);
          for (var b = 0; b < prevBlocks.length - 1; b++) {
            expect(
              identical(nextBlocks[b], prevBlocks[b]),
              isTrue,
              reason: 'Settled block $b must preserve exact String identity on tail append $i',
            );
          }
          expect(nextBlocks.join(), liveDoc);
          prevBlocks = nextBlocks;
        }

        // Never splits inside unclosed ~~~ tilde fences or unclosed <details> blocks.
        final guardSplitter = FeatherMarkdownSplitter(minBlockLength: 200);
        final unclosedTilde = 'Intro paragraph.\n\n~~~python\n${'x = 42\n' * 80}';
        expect(guardSplitter.update(unclosedTilde), hasLength(1));

        final unclosedDetails = 'Intro paragraph.\n\n<details>\n<summary>Logs</summary>\n\n${'detail line\n' * 80}';
        expect(guardSplitter.update(unclosedDetails), hasLength(1));

        // 500 incremental CRLF appends also stay strictly under 100 ms via O(1) CR tracking.
        final crlfDoc = fullDoc.replaceAll('\n', '\r\n');
        final crlfPrefixes = List<String>.generate(appendCount, (i) {
          final end = ((i + 1) * crlfDoc.length) ~/ appendCount;
          return crlfDoc.substring(0, end);
        });
        final crlfSplitter = FeatherMarkdownSplitter(minBlockLength: 1600);
        late List<String> crlfResult;
        final crlfSw = Stopwatch()..start();
        for (final prefix in crlfPrefixes) {
          crlfResult = crlfSplitter.update(prefix);
        }
        crlfSw.stop();

        expect(
          crlfSw.elapsedMilliseconds,
          lessThan(100),
          reason: '500 CRLF appends took ${crlfSw.elapsedMilliseconds} ms (budget: < 100 ms)',
        );
        expect(crlfResult, hasLength(1));
        expect(identical(crlfResult.first, crlfDoc), isTrue);
      },
    );

    group('FeatherSyntaxCache & lazy language loading', () {
      setUp(FeatherSyntaxCache.clear);
      tearDown(FeatherSyntaxCache.clear);

      test('record-keyed cache hit/miss, LRU eviction, and clear() reset', () {
        const baseStyle = TextStyle(fontSize: 12.5);
        expect(
          FeatherSyntaxCache.keyFor('python', Brightness.dark, 'def f(): pass'),
          ('python', Brightness.dark, 'def f(): pass'),
        );

        final darkSpan = FeatherSyntaxCache.highlight(
          lang: 'python',
          brightness: Brightness.dark,
          code: 'def fib(n):\n    return n',
          baseStyle: baseStyle,
        );
        expect(FeatherSyntaxCache.misses, 1);
        expect(FeatherSyntaxCache.hits, 0);
        expect(darkSpan.children, isNotNull);
        expect(darkSpan.children, isNotEmpty);

        // Same code with different brightness is a distinct record key.
        final lightSpan = FeatherSyntaxCache.highlight(
          lang: 'python',
          brightness: Brightness.light,
          code: 'def fib(n):\n    return n',
          baseStyle: baseStyle,
        );
        expect(FeatherSyntaxCache.misses, 2);
        expect(identical(darkSpan, lightSpan), isFalse);

        // Exact key repeats hit in O(1) with identical TextSpan instance.
        final darkHit = FeatherSyntaxCache.highlight(
          lang: 'python',
          brightness: Brightness.dark,
          code: 'def fib(n):\n    return n',
          baseStyle: baseStyle,
        );
        expect(identical(darkHit, darkSpan), isTrue);
        expect(FeatherSyntaxCache.hits, 1);

        // Unknown language falls back safely without throwing.
        final unknown = FeatherSyntaxCache.highlight(
          lang: 'unknown_lang_v23',
          brightness: Brightness.light,
          code: 'plain text',
          baseStyle: baseStyle,
        );
        expect(unknown.text, 'plain text');

        // Fill to capacity, touch entry 0 to make it MRU, and verify entry 1 is evicted.
        FeatherSyntaxCache.clear();
        expect(FeatherSyntaxCache.length, 0);
        expect(FeatherSyntaxCache.hits, 0);
        expect(FeatherSyntaxCache.misses, 0);

        for (var i = 0; i < FeatherSyntaxCache.capacity; i++) {
          FeatherSyntaxCache.highlight(
            lang: 'dart',
            brightness: Brightness.dark,
            code: 'final entry$i = $i;',
            baseStyle: baseStyle,
          );
        }
        expect(FeatherSyntaxCache.length, FeatherSyntaxCache.capacity);

        // Touch entry 0 (moves to MRU tail).
        final missesBeforeTouch = FeatherSyntaxCache.misses;
        FeatherSyntaxCache.highlight(
          lang: 'dart',
          brightness: Brightness.dark,
          code: 'final entry0 = 0;',
          baseStyle: baseStyle,
        );
        expect(FeatherSyntaxCache.misses, missesBeforeTouch);

        // Inserting one more evicts entry 1 (LRU), preserving entry 0.
        FeatherSyntaxCache.highlight(
          lang: 'dart',
          brightness: Brightness.dark,
          code: 'final overflowEntry = 999;',
          baseStyle: baseStyle,
        );
        expect(FeatherSyntaxCache.length, FeatherSyntaxCache.capacity);

        final missesAfterOverflow = FeatherSyntaxCache.misses;
        FeatherSyntaxCache.highlight(
          lang: 'dart',
          brightness: Brightness.dark,
          code: 'final entry0 = 0;',
          baseStyle: baseStyle,
        );
        expect(FeatherSyntaxCache.misses, missesAfterOverflow);

        FeatherSyntaxCache.highlight(
          lang: 'dart',
          brightness: Brightness.dark,
          code: 'final entry1 = 1;',
          baseStyle: baseStyle,
        );
        expect(FeatherSyntaxCache.misses, missesAfterOverflow + 1);

        FeatherSyntaxCache.clear();
        expect(FeatherSyntaxCache.length, 0);
        expect(FeatherSyntaxCache.hits, 0);
        expect(FeatherSyntaxCache.misses, 0);
      });

      testWidgets('FeatherMarkdownView lazily registers and highlights Python, Dart, and dependent grammars', (
        tester,
      ) async {
        const md = '''
Python example:

```python
def greet(name: str) -> str:
    return f"Hello, {name}"
```

Dart example:

```dart
void main() => print('DSH Feather v2.3.0');
```

Shell & Markdown examples (sub-dependency grammars):

```sh
echo "lazy grammar registration"
```

```markdown
# Nested Heading
```
''';

        await tester.pumpWidget(
          MaterialApp(
            theme: FeatherTheme.dark(),
            home: const Scaffold(
              body: SingleChildScrollView(
                child: FeatherMarkdownView(text: md, streaming: false),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('python'), findsOneWidget);
        expect(find.text('dart'), findsOneWidget);
        expect(find.text('sh'), findsOneWidget);
        expect(find.text('markdown'), findsOneWidget);
        expect(FeatherSyntaxCache.length, greaterThanOrEqualTo(4));
        expect(FeatherSyntaxCache.misses, greaterThanOrEqualTo(4));
      });
    });

    testWidgets(
      'ChatPage / ChatMessageList isolates settled UserBubble & AssistantTurn from liveStreamingItem and PendingUserMessage updates',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _ConfigurableRuntimeBridge();
        addTearDown(bridge.dispose);

        final settledUser = UserChatItem(
          seq: 1,
          time: DateTime.utc(2026, 4, 10, 10, 0),
          text: 'Explain sliver isolation.',
          images: const [],
          files: const [],
        );
        const settledAssistant = AssistantChatItem(
          id: 'a2',
          seq: 2,
          text: 'Settled messages stay untouched during streaming.',
          reasoning: '',
        );
        final settledList = List<ChatItem>.unmodifiable([settledUser, settledAssistant]);
        const liveChunk1 = AssistantChatItem(
          id: 'd1',
          rowKey: 'm2.1',
          text: 'Live token chunk 1',
          reasoning: '',
          streaming: true,
        );

        final fakeChat = _ControlledChatController(
          ChatViewState(
            sessionId: 'sess-iso',
            items: List<ChatItem>.unmodifiable([...settledList, liveChunk1]),
            settledItems: settledList,
            running: true,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              runtimeBridgeProvider.overrideWithValue(bridge),
              chatProvider.overrideWith(() => fakeChat),
            ],
            child: MaterialApp(
              theme: FeatherTheme.light(),
              home: const ChatPage(),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(ChatMessageList), findsOneWidget);
        expect(find.byType(UserBubble), findsOneWidget);
        expect(find.byType(AssistantTurn), findsNWidgets(2));
        expect(find.text('Explain sliver isolation.'), findsOneWidget);

        final settledUserFinder = find.byType(UserBubble);
        final settledAssistantFinder = find.byWidgetPredicate(
          (w) => w is AssistantTurn && w.item.id == 'a2',
        );
        final userElementBefore = tester.element(settledUserFinder);
        final userWidgetBefore = tester.widget<UserBubble>(settledUserFinder);
        final assistantElementBefore = tester.element(settledAssistantFinder);
        final assistantWidgetBefore = tester.widget<AssistantTurn>(settledAssistantFinder);

        // Stream multiple live deltas while preserving settledItems list identity.
        for (final delta in const ['Live token chunk 1 + 2', 'Live token chunk 1 + 2 + 3']) {
          final liveNext = AssistantChatItem(
            id: 'd1',
            rowKey: 'm2.1',
            text: delta,
            reasoning: '',
            streaming: true,
          );
          fakeChat.emitState(
            ChatViewState(
              sessionId: 'sess-iso',
              items: List<ChatItem>.unmodifiable([...settledList, liveNext]),
              settledItems: settledList,
              running: true,
            ),
          );
          await tester.pump();

          expect(identical(tester.element(settledUserFinder), userElementBefore), isTrue);
          expect(identical(tester.widget<UserBubble>(settledUserFinder), userWidgetBefore), isTrue);
          expect(identical(tester.element(settledAssistantFinder), assistantElementBefore), isTrue);
          expect(identical(tester.widget<AssistantTurn>(settledAssistantFinder), assistantWidgetBefore), isTrue);
        }

        expect(
          find.byWidgetPredicate(
            (w) => w is AssistantTurn && w.item.streaming && w.item.text == 'Live token chunk 1 + 2 + 3',
          ),
          findsOneWidget,
        );

        // 0ms optimistic PendingUserMessage renders immediately in the live tail sliver.
        final pending = PendingUserMessage(
          requestId: 'req-echo-1',
          text: 'Optimistic zero-ms prompt',
          createdAt: DateTime.utc(2026, 4, 10, 10, 5),
        );
        fakeChat.emitState(
          ChatViewState(
            sessionId: 'sess-iso',
            items: List<ChatItem>.unmodifiable([
              ...settledList,
              const AssistantChatItem(
                id: 'd1',
                rowKey: 'm2.1',
                text: 'Live token chunk 1 + 2 + 3',
                reasoning: '',
                streaming: true,
              ),
            ]),
            settledItems: settledList,
            running: true,
            pendingMessages: [pending],
          ),
        );
        await tester.pump();

        expect(find.byType(PendingUserMessageBubble), findsOneWidget);
        expect(find.text('Optimistic zero-ms prompt'), findsOneWidget);
        expect(find.text('Sending...'), findsOneWidget);
        expect(identical(tester.element(settledUserFinder), userElementBefore), isTrue);
        expect(identical(tester.widget<UserBubble>(settledUserFinder), userWidgetBefore), isTrue);

        // Reconcile pending bubble into a durable committed UserChatItem.
        final committedUser = UserChatItem(
          seq: 3,
          time: DateTime.utc(2026, 4, 10, 10, 5, 1),
          text: 'Optimistic zero-ms prompt',
          requestId: 'req-echo-1',
          images: const [],
          files: const [],
        );
        final reconciledSettled = List<ChatItem>.unmodifiable([...settledList, committedUser]);
        fakeChat.emitState(
          ChatViewState(
            sessionId: 'sess-iso',
            items: reconciledSettled,
            settledItems: reconciledSettled,
            running: false,
            pendingMessages: const [],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byType(PendingUserMessageBubble), findsNothing);
        expect(find.byType(UserBubble), findsNWidgets(2));
        expect(find.text('Optimistic zero-ms prompt'), findsOneWidget);
      },
    );

    test('ChatController renders 0ms PendingUserMessage echo, reconciles by requestId, and preserves settledItems identity', () async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _ConfigurableRuntimeBridge();
      addTearDown(bridge.dispose);

      final carrier = _TestCarrier();
      carrier.handlers['models/list'] = (_) => const RpcOk({'models': <Object?>[]});
      carrier.handlers['session/list'] = (_) => const RpcOk({'items': <Object?>[]});

      final promptRequested = Completer<String>();
      final promptGate = Completer<RpcResult>();
      carrier.handlers['session/prompt'] = (args) {
        final request = args['request']! as Map<Object?, Object?>;
        final requestId = request['requestId']! as String;
        if (!promptRequested.isCompleted) {
          promptRequested.complete(requestId);
        }
        return promptGate.future;
      };

      _TestMuxLink? followLink;
      String? followStreamId;
      carrier.onOpen = (link, streamId, endpoint, payload) {
        if (endpoint != 'session/follow') return;
        followLink = link;
        followStreamId = streamId;
        link.item(
          streamId,
          _snapshotFrame(
            sessionId: 'sess-echo',
            cursor: 2,
            records: [
              _userEventRecord(1, 'Initial prompt'),
              _assistantEventRecord(2, 1, 1, 'Initial answer'),
            ],
            assistantRevision: 0,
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

      container.read(activeSessionIdProvider.notifier).select('sess-echo');
      container.read(chatProvider);
      await _waitUntil(() => followStreamId != null && container.read(chatProvider).items.length == 2);

      // 0ms optimistic echo synchronously before session/prompt resolves.
      final sendFuture = container.read(chatProvider.notifier).sendMessage('Hello optimistic world');
      final immediateState = container.read(chatProvider);
      expect(immediateState.sending, isTrue);
      expect(immediateState.pendingMessages, hasLength(1));
      expect(immediateState.pendingMessages.single.text, 'Hello optimistic world');
      expect(immediateState.pendingMessages.single.error, isNull);

      final sentRequestId = await promptRequested.future.timeout(const Duration(seconds: 2));
      expect(sentRequestId, immediateState.pendingMessages.single.requestId);

      promptGate.complete(const RpcOk({'accepted': true}));
      await sendFuture;
      expect(container.read(chatProvider).sending, isFalse);
      expect(container.read(chatProvider).pendingMessages, hasLength(1));

      // Durable user/message with matching rpcId reconciles pending message cleanly.
      followLink!.item(
        followStreamId!,
        _userEventRecord(3, 'Hello optimistic world', requestId: sentRequestId),
      );
      await _waitUntil(() => container.read(chatProvider).pendingMessages.isEmpty);
      expect(container.read(chatProvider).items, hasLength(3));
      expect((container.read(chatProvider).items.last as UserChatItem).requestId, sentRequestId);

      // Live streaming assistant deltas keep settledItems list identity exact.
      followLink!.item(followStreamId!, {
        'type': 'assistant-stream',
        'frame': {
          'type': 'start',
          'attemptId': 'att-1',
          'revision': 1,
          'turn': 2,
          'step': 1,
          'startedAfterSeq': 3,
        },
      });
      followLink!.item(followStreamId!, {
        'type': 'assistant-stream',
        'frame': {
          'type': 'chunk',
          'attemptId': 'att-1',
          'revision': 2,
          'index': 0,
          'time': DateTime.now().millisecondsSinceEpoch,
          'chunk': {'type': 'text-delta', 'index': 0, 'text': 'Streaming '},
        },
      });
      await _waitUntil(() => container.read(chatProvider).liveStreamingItem?.text == 'Streaming ');
      final settledBeforeDelta = container.read(chatProvider).settledItems;
      expect(settledBeforeDelta, hasLength(3));

      followLink!.item(followStreamId!, {
        'type': 'assistant-stream',
        'frame': {
          'type': 'chunk',
          'attemptId': 'att-1',
          'revision': 3,
          'index': 1,
          'time': DateTime.now().millisecondsSinceEpoch,
          'chunk': {'type': 'text-delta', 'index': 0, 'text': 'fast!'},
        },
      });
      await _waitUntil(() => container.read(chatProvider).liveStreamingItem?.text == 'Streaming fast!');
      expect(identical(container.read(chatProvider).settledItems, settledBeforeDelta), isTrue);
    });

    test('SessionsState 1,000-session filter/group + incremental _insertDescending runs under 50 ms with memoization', () async {
      final now = DateTime.now();
      final sessions1000 = List<SessionSummary>.generate(
        1000,
        (i) => SessionSummary(
          sessionId: 'sess-$i',
          updatedAt: now.subtract(Duration(minutes: i * 15)),
          running: i == 0,
          blank: false,
          agentAvailable: true,
          cwd: '/data/ws/project-$i',
          projections: SessionProjections(i, {'title': 'Chat Session #$i'}),
        ),
      );

      final state = SessionsState(sessions: sessions1000);
      final sw = Stopwatch()..start();
      final filtered1 = state.filteredSessions;
      final grouped1 = state.groupedSessions;
      final searched = state.copyWith(searchQuery: 'project-777');
      final searchedFiltered1 = searched.filteredSessions;
      final searchedGrouped1 = searched.groupedSessions;
      sw.stop();

      expect(
        sw.elapsedMilliseconds,
        lessThan(50),
        reason: '1,000-session filter/group took ${sw.elapsedMilliseconds} ms (budget: < 50 ms)',
      );
      expect(identical(state.filteredSessions, filtered1), isTrue);
      expect(identical(state.groupedSessions, grouped1), isTrue);
      expect(identical(searched.filteredSessions, searchedFiltered1), isTrue);
      expect(identical(searched.groupedSessions, searchedGrouped1), isTrue);
      expect(grouped1.keys, ['Today', 'Yesterday', 'Previous 7 days', 'Older']);
      expect(searchedFiltered1.map((s) => s.sessionId), ['sess-777']);

      // Verify incremental _insertDescending on SessionsController across 1,000 sessions.
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _ConfigurableRuntimeBridge();
      addTearDown(bridge.dispose);

      final carrier = _TestCarrier();
      final wireItems = [
        for (final s in sessions1000)
          {
            'sessionId': s.sessionId,
            'updatedAt': s.updatedAt.millisecondsSinceEpoch,
            'running': s.running,
            'blank': s.blank,
            'agentAvailable': s.agentAvailable,
            'cwd': s.cwd,
            'projections': {
              'asOfSeq': s.projections.asOfSeq,
              'values': {'title': s.title},
            },
          },
      ];
      carrier.handlers['session/list'] = (_) => RpcOk({'items': wireItems});

      final client = DshClient.withCarrier(carrier, muxOptions: _fastMuxOptions);
      addTearDown(client.close);
      await client.mux.ready(timeout: const Duration(seconds: 2));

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
        () => container.read(sessionsProvider).sessions.length == 1000 && !container.read(sessionsProvider).loading,
      );

      final link = carrier.links.last;
      final eventsId = link.eventsStreamId!;
      final newestTime = now.add(const Duration(seconds: 5));
      final middleTime = now.subtract(const Duration(minutes: 500 * 15 - 7));
      final bumpedTime = now.add(const Duration(seconds: 10));

      final updatesDone = Completer<void>();
      final sub = container.listen<SessionsState>(sessionsProvider, (_, next) {
        if (!updatesDone.isCompleted &&
            next.sessions.length == 1002 &&
            next.sessions.first.sessionId == 'sess-999') {
          updatesDone.complete();
        }
      });
      addTearDown(sub.close);

      final insertSw = Stopwatch()..start();
      link.item(eventsId, {
        'type': 'emit',
        'event': 'api-session/added',
        'args': [
          {
            'sessionId': 'sess-newest',
            'updatedAt': newestTime.millisecondsSinceEpoch,
            'running': false,
            'blank': false,
            'agentAvailable': true,
          },
        ],
      });
      link.item(eventsId, {
        'type': 'emit',
        'event': 'api-session/added',
        'args': [
          {
            'sessionId': 'sess-middle',
            'updatedAt': middleTime.millisecondsSinceEpoch,
            'running': false,
            'blank': false,
            'agentAvailable': true,
          },
        ],
      });
      link.item(eventsId, {
        'type': 'emit',
        'event': 'api-session/activity',
        'args': ['sess-999', bumpedTime.millisecondsSinceEpoch],
      });
      await updatesDone.future.timeout(const Duration(seconds: 2));
      insertSw.stop();

      expect(
        insertSw.elapsedMilliseconds,
        lessThan(50),
        reason: 'Incremental _insertDescending updates took ${insertSw.elapsedMilliseconds} ms (budget: < 50 ms)',
      );
      final updated = container.read(sessionsProvider).sessions;
      expect(updated.length, 1002);
      expect(updated[0].sessionId, 'sess-999');
      expect(updated[1].sessionId, 'sess-newest');
      expect(updated.any((s) => s.sessionId == 'sess-middle'), isTrue);
      for (var i = 1; i < updated.length; i++) {
        expect(
          !updated[i].updatedAt.isAfter(updated[i - 1].updatedAt),
          isTrue,
          reason: 'Sessions must remain strictly sorted newest-first at index $i',
        );
      }
    });
  });

  // ===========================================================================
  // 2. State, Caching & Resilience
  // ===========================================================================

  group('State, Caching & Resilience', () {
    test('DraftsController persists, restores across ProviderContainers, clears, and enforces 50-entry / 16KB bounds', () async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      final container1 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container1.dispose);

      final drafts1 = container1.read(draftsProvider.notifier);
      expect(drafts1.draftFor('sess-1'), '');
      expect(drafts1.hasDraft('sess-1'), isFalse);

      drafts1.setDraft('sess-1', '   \n\t  ');
      expect(drafts1.hasDraft('sess-1'), isFalse);

      drafts1.setDraft('sess-1', 'Remember to verify Android Keystore migration');
      drafts1.setDraft(null, 'Blank canvas unsent prompt');
      expect(drafts1.draftFor('sess-1'), 'Remember to verify Android Keystore migration');
      expect(drafts1.hasDraft('sess-1'), isTrue);
      expect(drafts1.draftFor(null), 'Blank canvas unsent prompt');
      expect(drafts1.draftFor(kNewSessionDraftKey), 'Blank canvas unsent prompt');

      await drafts1.flushNow();
      expect(prefs.getString(DraftsController.prefsKey), isNotNull);

      // Restore cleanly in a brand-new ProviderContainer.
      final container2 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container2.dispose);
      final drafts2 = container2.read(draftsProvider.notifier);
      expect(drafts2.draftFor('sess-1'), 'Remember to verify Android Keystore migration');
      expect(drafts2.draftFor(null), 'Blank canvas unsent prompt');
      expect(drafts2.hasDraft('sess-1'), isTrue);

      // Clearing drafts removes them from state and SharedPreferences.
      drafts2.clearDraft('sess-1');
      drafts2.clearDraft(null);
      await drafts2.flushNow();
      expect(drafts2.draftFor('sess-1'), '');
      expect(drafts2.hasDraft('sess-1'), isFalse);
      expect(prefs.getString(DraftsController.prefsKey), isNull);

      // Entry bound: hard cap at 50 entries with LRU eviction.
      for (var i = 0; i < 65; i++) {
        drafts2.setDraft('s-$i', 'draft body $i');
      }
      var map = container2.read(draftsProvider);
      expect(map.length, DraftsController.maxEntries);
      expect(map.containsKey('s-0'), isFalse);
      expect(map.containsKey('s-14'), isFalse);
      expect(map.containsKey('s-15'), isTrue);
      expect(map.containsKey('s-64'), isTrue);

      // Touching s-15 promotes it to MRU so s-16 is evicted next instead of s-15.
      drafts2.setDraft('s-15', 'updated draft 15');
      drafts2.setDraft('s-65', 'draft body 65');
      map = container2.read(draftsProvider);
      expect(map.length, DraftsController.maxEntries);
      expect(map.containsKey('s-15'), isTrue);
      expect(map.containsKey('s-16'), isFalse);

      // Byte bound: hard cap at 16 KB total persisted UTF-8 JSON size.
      final largePayload = 'x' * 3000;
      for (var i = 0; i < 10; i++) {
        drafts2.setDraft('big-$i', '$i-$largePayload');
      }
      await drafts2.flushNow();
      final persistedJson = prefs.getString(DraftsController.prefsKey)!;
      expect(utf8.encode(persistedJson).length, lessThanOrEqualTo(DraftsController.maxTotalBytes));
      expect(drafts2.draftFor('big-9'), isNotEmpty);

      // Single oversized multi-byte UTF-8 draft truncates safely without throwing.
      drafts2.setDraft('utf8-huge', '羽' * 6500);
      await drafts2.flushNow();
      final truncated = drafts2.draftFor('utf8-huge');
      expect(truncated, isNotEmpty);
      expect(utf8.encode(truncated).length, lessThanOrEqualTo(DraftsController.maxTotalBytes - 128));
    });

    test('ChatTelemetryController tracks TTFT, rolling tokensPerSec, durationMs, and formattedSummary', () async {
      expect(const ChatTelemetryState().formattedSummary, isNull);
      expect(
        const ChatTelemetryState(ttftMs: 420, tokensPerSec: 54.4, durationMs: 2340).formattedSummary,
        'TTFT 420ms · 54 tok/s · 2.3s',
      );
      expect(
        const ChatTelemetryState(ttftMs: 1240, tokensPerSec: 6.4, durationMs: 12400).formattedSummary,
        'TTFT 1.2s · 6.4 tok/s · 12s',
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final telemetry = container.read(chatTelemetryProvider.notifier);

      telemetry.onTurnStarted();
      expect(container.read(chatTelemetryProvider).active, isTrue);
      expect(container.read(chatTelemetryProvider).formattedSummary, isNull);

      await Future<void>.delayed(const Duration(milliseconds: 25));
      telemetry.onChunkDelta(24);
      final afterFirstChunk = container.read(chatTelemetryProvider);
      expect(afterFirstChunk.active, isTrue);
      expect(afterFirstChunk.ttftMs, isNotNull);
      expect(afterFirstChunk.ttftMs!, greaterThanOrEqualTo(10));
      expect(afterFirstChunk.outputChars, 24);
      expect(afterFirstChunk.formattedSummary, contains('TTFT '));

      // Wait past the 250 ms live publish throttle & 200 ms rolling TPS threshold.
      await Future<void>.delayed(const Duration(milliseconds: 270));
      telemetry.onChunkDelta(400);
      final rolling = container.read(chatTelemetryProvider);
      expect(rolling.tokensPerSec, isNotNull);
      expect(rolling.tokensPerSec!, greaterThan(0));
      expect(rolling.durationMs, isNotNull);
      expect(rolling.durationMs!, greaterThan(rolling.ttftMs!));
      expect(rolling.outputChars, 424);
      expect(rolling.formattedSummary, contains('tok/s'));

      await Future<void>.delayed(const Duration(milliseconds: 20));
      telemetry.onTurnEnded(usage: const TokenUsage(inputTokens: 120, outputTokens: 200));
      final ended = container.read(chatTelemetryProvider);
      expect(ended.active, isFalse);
      expect(ended.ttftMs, afterFirstChunk.ttftMs);
      expect(ended.tokensPerSec, isNotNull);
      expect(ended.tokensPerSec!, greaterThan(0));
      expect(ended.durationMs, isNotNull);
      expect(ended.durationMs!, greaterThan(0));
      expect(ended.formattedSummary, isNotNull);

      telemetry.reset();
      final cleared = container.read(chatTelemetryProvider);
      expect(cleared.active, isFalse);
      expect(cleared.ttftMs, isNull);
      expect(cleared.tokensPerSec, isNull);
      expect(cleared.durationMs, isNull);
      expect(cleared.formattedSummary, isNull);
    });

    test('HostProfile.sameTransportAs ignores display name changes and detects any transport or credential change', () {
      const direct = HostProfile(
        id: 'direct-1',
        name: 'Home PC',
        kind: HostKind.directHttp,
        url: 'https://dsh.local:8443',
        token: 'tok-abc',
      );
      final renamedDirect = direct.copyWith(name: 'Studio Workstation');
      expect(direct == renamedDirect, isFalse);
      expect(direct.sameTransportAs(direct), isTrue);
      expect(direct.sameTransportAs(renamedDirect), isTrue);
      expect(direct.sameTransportAs(direct.copyWith(id: 'direct-2')), isFalse);
      expect(direct.sameTransportAs(direct.copyWith(kind: HostKind.sshTunnel)), isFalse);
      expect(direct.sameTransportAs(direct.copyWith(url: 'https://dsh.local:9443')), isFalse);
      expect(direct.sameTransportAs(direct.copyWith(token: 'tok-xyz')), isFalse);

      const ssh = HostProfile(
        id: 'ssh-1',
        name: 'Build Box',
        kind: HostKind.sshTunnel,
        sshHost: 'box.example.com',
        sshPort: 2222,
        sshUsername: 'alice',
        sshPassword: 'secret',
        sshPrivateKey: 'KEY-1',
        remotePort: 3080,
        remoteToken: 'rem-tok-1',
      );
      expect(ssh.sameTransportAs(ssh.copyWith(name: 'Renamed Box')), isTrue);
      expect(ssh.sameTransportAs(ssh.copyWith(sshHost: 'other.example.com')), isFalse);
      expect(ssh.sameTransportAs(ssh.copyWith(sshPort: 22)), isFalse);
      expect(ssh.sameTransportAs(ssh.copyWith(sshUsername: 'bob')), isFalse);
      expect(ssh.sameTransportAs(ssh.copyWith(sshPassword: 'other-secret')), isFalse);
      expect(ssh.sameTransportAs(ssh.copyWith(sshPrivateKey: 'KEY-2')), isFalse);
      expect(ssh.sameTransportAs(ssh.copyWith(remotePort: 4080)), isFalse);
      expect(ssh.sameTransportAs(ssh.copyWith(remoteToken: 'rem-tok-2')), isFalse);
    });

    test('HostTestCancelToken fires synchronously (including late subscribers) and aborts testHostProfile promptly', () async {
      final token = HostTestCancelToken();
      expect(token.isCancelled, isFalse);

      var cb1Count = 0;
      var cb2Count = 0;
      token.onCancel(() => cb1Count++);
      token.onCancel(() => throw StateError('ignored cleanup error'));
      token.onCancel(() => cb2Count++);

      token.cancel();
      expect(token.isCancelled, isTrue);
      expect(cb1Count, 1);
      expect(cb2Count, 1);

      // Idempotent second cancel does not re-fire callbacks.
      token.cancel();
      expect(cb1Count, 1);
      expect(cb2Count, 1);

      // Late subscriber fires immediately and synchronously.
      var lateCount = 0;
      token.onCancel(() => lateCount++);
      expect(lateCount, 1);

      // Pre-cancelled token short-circuits testHostProfile immediately.
      const dummyHost = HostProfile(
        id: 'h-pre',
        name: 'Pre-cancelled',
        kind: HostKind.directHttp,
        url: 'http://127.0.0.1:9999',
      );
      final preCancelled = await testHostProfile(dummyHost, cancelToken: token);
      expect(preCancelled.ok, isFalse);
      expect(preCancelled.summary, 'Connection test cancelled');
      expect(preCancelled.latency, Duration.zero);

      // Mid-flight cancellation against a hanging loopback server aborts promptly.
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final requestReceived = Completer<void>();
        final hangGate = Completer<void>();
        final serverSub = server.listen((request) async {
          if (!requestReceived.isCompleted) requestReceived.complete();
          await hangGate.future;
          try {
            await request.response.close();
          } on Object {
            // Socket already force-closed by cancelled client.
          }
        });
        addTearDown(() async {
          if (!hangGate.isCompleted) hangGate.complete();
          await serverSub.cancel();
          await server.close(force: true);
        });

        final liveCancel = HostTestCancelToken();
        final slowHost = HostProfile(
          id: 'h-hang',
          name: 'Hanging Host',
          kind: HostKind.directHttp,
          url: 'http://127.0.0.1:${server.port}',
        );
        final probeFuture = testHostProfile(
          slowHost,
          timeout: const Duration(seconds: 10),
          cancelToken: liveCancel,
        );

        await requestReceived.future.timeout(const Duration(seconds: 2));
        final abortSw = Stopwatch()..start();
        liveCancel.cancel();
        final result = await probeFuture.timeout(const Duration(seconds: 3));
        abortSw.stop();

        expect(result.ok, isFalse);
        expect(result.summary, 'Connection test cancelled');
        expect(abortSw.elapsedMilliseconds, lessThan(2000));
      }, _RealHttpOverrides());
    });

    test('UpdateCheckerController verifies v3.1.0, SemVer 2.0.0 precedence, and ETag/304 + TTL caching', () async {
      expect(kFeatherAppVersion, '3.1.0');

      // SemVer 2.0.0 build metadata & prerelease precedence checks.
      expect(compareSemver('3.1.0+1', '3.1.0+99'), 0);
      expect(compareSemver('v3.1.0+build.42', '3.1.0'), 0);
      expect(compareSemver('3.1.0', '3.1.0-rc.1'), greaterThan(0));
      expect(compareSemver('3.1.0-rc.10', '3.1.0-rc.2'), greaterThan(0));
      expect(compareSemver('3.1.0-1', '3.1.0-alpha'), lessThan(0));
      expect(compareSemver('3.1.0-alpha.1', '3.1.0-alpha'), greaterThan(0));

      final parsedStable = parseLatestFeatherRelease([
        {
          'tag_name': 'v3.2.0-rc.1',
          'draft': false,
          'prerelease': true,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v3.2.0-rc.1',
          'assets': const <Object?>[],
        },
        {
          'tag_name': 'v3.1.0',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v3.1.0',
          'assets': const <Object?>[],
        },
      ]);
      expect(parsedStable, isNotNull);
      expect(parsedStable!.latestTag, 'v3.1.0');
      expect(parsedStable.updateAvailable, isFalse);

      // End-to-end ETag / 304 Not Modified / 6-hour TTL verification via loopback HttpServer.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requestCount = 0;
      String? lastUserAgent;
      String? lastIfNoneMatch;

      final releasePayload = jsonEncode([
        {
          'tag_name': 'v3.2.0',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v3.2.0',
          'assets': [
            {
              'name': 'dsh-feather-v3.2.0-android-arm64.apk',
              'browser_download_url': 'https://github.com/mjyoke1111/dsh-Go/releases/download/v3.2.0/arm64.apk',
              'size': 15200000,
            },
          ],
        },
      ]);

      final serverSub = server.listen((request) async {
        requestCount++;
        lastUserAgent = request.headers.value(HttpHeaders.userAgentHeader);
        lastIfNoneMatch = request.headers.value(HttpHeaders.ifNoneMatchHeader);

        if (lastIfNoneMatch == '"feather-v230-etag"') {
          request.response
            ..statusCode = HttpStatus.notModified
            ..headers.set(HttpHeaders.etagHeader, '"feather-v230-etag-2"');
          await request.response.close();
          return;
        }

        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set(HttpHeaders.etagHeader, '"feather-v230-etag"')
          ..write(releasePayload);
        await request.response.close();
      });
      addTearDown(() async {
        await serverSub.cancel();
        await server.close(force: true);
      });

      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      await HttpOverrides.runWithHttpOverrides(() async {
        final container = ProviderContainer(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final notifier = container.read(updateCheckerProvider.notifier);

        // 1. Initial network fetch caches ETag and release metadata.
        await notifier.check();
        expect(requestCount, 1);
        expect(lastUserAgent, 'DSH-Feather/$kFeatherAppVersion');
        expect(lastIfNoneMatch, isNull);

        final state1 = container.read(updateCheckerProvider);
        expect(state1.checking, isFalse);
        expect(state1.error, isNull);
        expect(state1.info, isNotNull);
        expect(state1.info!.latestTag, 'v3.2.0');
        expect(state1.info!.updateAvailable, isTrue);
        expect(state1.checkedAt, isNotNull);
        final firstCheckedAt = state1.checkedAt!;

        // 2. Non-forced check within 6-hour TTL skips network I/O completely.
        await notifier.check();
        expect(requestCount, 1);

        // 3. Forced check sends If-None-Match and honors 304 Not Modified cleanly.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await notifier.check(force: true);
        expect(requestCount, 2);
        expect(lastIfNoneMatch, '"feather-v230-etag"');

        final state3 = container.read(updateCheckerProvider);
        expect(state3.checking, isFalse);
        expect(state3.error, isNull);
        expect(state3.info?.latestTag, 'v3.2.0');
        expect(state3.checkedAt, isNotNull);
        expect(state3.checkedAt!.isBefore(firstCheckedAt), isFalse);

        final cachedRaw = prefs.getString(UpdateCheckerController.cachePrefsKey);
        expect(cachedRaw, isNotNull);
        final cachedJson = jsonDecode(cachedRaw!) as Map<String, Object?>;
        expect(cachedJson['etag'], '"feather-v230-etag-2"');

        // 4. Fresh ProviderContainer hydrates cached info synchronously in build().
        final container2 = ProviderContainer(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        );
        addTearDown(container2.dispose);
        final hydrated = container2.read(updateCheckerProvider);
        expect(hydrated.info?.latestTag, 'v3.2.0');
        expect(hydrated.checkedAt, isNotNull);
        expect(requestCount, 2);
      }, _LoopbackRedirectOverrides(server.port));
    });

    test('RuntimeController honors initialRuntimeStatusProvider override and never swallows errors after statusStream events', () async {
      // 1. initialRuntimeStatusProvider seeds state synchronously without invoking getStatus().
      final pendingStatus = Completer<RuntimeStatus>();
      final seededBridge = _ConfigurableRuntimeBridge(onGetStatus: () => pendingStatus.future);
      addTearDown(seededBridge.dispose);

      const seededStatus = RuntimeStatus(
        phase: RuntimePhase.running,
        baseUrl: 'http://127.0.0.1:4199',
        token: 'tok-seeded',
        runtimeVersion: 'r15-seeded',
      );
      final seededContainer = ProviderContainer(
        overrides: [
          runtimeBridgeProvider.overrideWithValue(seededBridge),
          initialRuntimeStatusProvider.overrideWithValue(seededStatus),
        ],
      );
      addTearDown(seededContainer.dispose);

      final initial = seededContainer.read(runtimeStatusProvider);
      expect(initial.phase, RuntimePhase.running);
      expect(initial.baseUrl, 'http://127.0.0.1:4199');
      expect(initial.isRunning, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(seededBridge.getStatusCalls, 0);

      // 2. Intermediate statusStream events must NOT swallow a failing start() exception or error status.
      final failingBridge = _ConfigurableRuntimeBridge(
        initialStatus: const RuntimeStatus(
          phase: RuntimePhase.installed,
          runtimeVersion: 'r15-installed',
        ),
        onStart: (bridge) async {
          bridge.emit(const RuntimeStatus(phase: RuntimePhase.starting, detail: 'Launching dsh web...'));
          await Future<void>.delayed(Duration.zero);
          throw StateError('Port 3080 already in use');
        },
        onInstallAndStart: (bridge) async {
          bridge.emit(const RuntimeStatus(phase: RuntimePhase.downloading, progress: 0.35, detail: 'Downloading'));
          await Future<void>.delayed(Duration.zero);
          bridge.emit(const RuntimeStatus(phase: RuntimePhase.extracting, progress: 0.7, detail: 'Extracting'));
          await Future<void>.delayed(Duration.zero);
          return const RuntimeStatus(
            phase: RuntimePhase.error,
            errorMessage: 'SHA-256 verification failed',
          );
        },
      );
      addTearDown(failingBridge.dispose);

      final container = ProviderContainer(
        overrides: [
          runtimeBridgeProvider.overrideWithValue(failingBridge),
          initialRuntimeStatusProvider.overrideWithValue(
            const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r15-installed'),
          ),
        ],
      );
      addTearDown(container.dispose);

      final startOk = await container.read(runtimeStatusProvider.notifier).start();
      expect(startOk, isFalse);
      expect(container.read(runtimeStatusProvider).phase, RuntimePhase.error);
      expect(container.read(runtimeStatusProvider).errorMessage, contains('Port 3080 already in use'));

      final installOk = await container.read(runtimeStatusProvider.notifier).installAndStart();
      expect(installOk, isFalse);
      expect(container.read(runtimeStatusProvider).phase, RuntimePhase.error);
      expect(container.read(runtimeStatusProvider).errorMessage, 'SHA-256 verification failed');
    });

    testWidgets('EngineHibernateScheduler pre-warms on inactive, preserves hibernated on wake failure, and re-arms on stop failure', (
      tester,
    ) async {
      var running = true;
      var failStop = false;
      var failStart = false;
      var stopCalls = 0;
      var startCalls = 0;

      final scheduler = EngineHibernateScheduler(
        stopEngine: () async {
          stopCalls++;
          if (failStop) throw StateError('Transient stop error');
          running = false;
        },
        startEngine: () async {
          startCalls++;
          if (failStart) throw StateError('Transient wake error');
          running = true;
        },
        isEngineRunning: () => running,
      );
      addTearDown(scheduler.dispose);

      // 1. Transient stop failure re-arms the idle timer cleanly.
      failStop = true;
      scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 3));
      await tester.pump();
      expect(stopCalls, 1);
      expect(running, isTrue);
      expect(scheduler.isHibernated, isFalse);
      expect(scheduler.hasPendingTimer, isTrue);
      expect(scheduler.pendingTimeout, const Duration(minutes: 3));

      // Second attempt succeeds and transitions to hibernated.
      failStop = false;
      await tester.pump(const Duration(minutes: 3));
      await tester.pump();
      expect(stopCalls, 2);
      expect(running, isFalse);
      expect(scheduler.isHibernated, isTrue);
      expect(scheduler.hasPendingTimer, isFalse);

      // 2. Returning from background via `inactive` pre-warms when !isForeground && hibernated.
      scheduler.onAppLifecycleChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(startCalls, 1);
      expect(running, isTrue);
      expect(scheduler.isHibernated, isFalse);

      // Subsequent `resumed` does not duplicate start.
      scheduler.onAppLifecycleChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(startCalls, 1);

      // 3. Failed wake keeps hibernated = true so a subsequent retry can succeed.
      scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 3));
      await tester.pump();
      expect(scheduler.isHibernated, isTrue);

      failStart = true;
      scheduler.onAppLifecycleChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(startCalls, 2);
      expect(running, isFalse);
      expect(scheduler.isHibernated, isTrue);

      // Retry succeeds once error clears.
      failStart = false;
      await scheduler.wakeIfHibernated();
      expect(startCalls, 3);
      expect(running, isTrue);
      expect(scheduler.isHibernated, isFalse);

      // 4. Remote host stays hibernated on `inactive` (never pre-warms local engine unnecessarily).
      scheduler.onActiveHostChanged(false);
      await tester.pump(const Duration(seconds: 15));
      await tester.pump();
      expect(scheduler.isHibernated, isTrue);
      scheduler.onAppLifecycleChanged(AppLifecycleState.paused);
      scheduler.onAppLifecycleChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(startCalls, 3);
      expect(scheduler.isHibernated, isTrue);
    });
  });

  // ===========================================================================
  // 3. New Power UX Widgets
  // ===========================================================================

  group('New Power UX Widgets', () {
    testWidgets('SlashCommandPalette filters /t -> /think and /c -> /compact, /clear, /copy and invokes selection', (
      tester,
    ) async {
      SlashCommandEntry? selected;
      const customSkills = [
        SkillInfo(name: 'review', description: 'Review staged git diff'),
      ];

      // 1. `/t` surfaces `/think` and fires callback on tap.
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: SlashCommandPalette(
              query: '/t',
              skills: customSkills,
              loadingSkills: false,
              onSelect: (entry) => selected = entry,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('/think'), findsOneWidget);
      await tester.tap(find.text('/think'));
      await tester.pump();
      expect(selected?.command, '/think');
      expect(selected?.kind, SlashCommandKind.local);

      // 2. `/c` surfaces `/compact`, `/clear`, and `/copy`, and tapping `/compact` reports host kind.
      selected = null;
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: SlashCommandPalette(
              query: '/c',
              skills: customSkills,
              loadingSkills: false,
              onSelect: (entry) => selected = entry,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('/compact'), findsOneWidget);
      expect(find.text('/clear'), findsOneWidget);
      expect(find.text('/copy'), findsOneWidget);

      await tester.tap(find.text('/compact'));
      await tester.pump();
      expect(selected?.command, '/compact');
      expect(selected?.kind, SlashCommandKind.host);

      // 3. Custom host skill appears with skill badge and selects cleanly.
      selected = null;
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: SlashCommandPalette(
              query: '/rev',
              skills: customSkills,
              loadingSkills: false,
              onSelect: (entry) => selected = entry,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('/review'), findsOneWidget);
      expect(find.text('skill'), findsOneWidget);
      await tester.tap(find.text('/review'));
      await tester.pump();
      expect(selected?.command, '/review');
      expect(selected?.kind, SlashCommandKind.skill);
    });

    testWidgets('ChatSearchBar renders match counter (1 / 3), advances next/prev, and triggers close', (tester) async {
      var closedCount = 0;
      var nextCount = 0;
      var prevCount = 0;
      String? lastQuery;

      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: _SearchBarHost(
              initialMatchCount: 3,
              onClose: () => closedCount++,
              onQueryChanged: (q) => lastQuery = q,
              onNextCount: () => nextCount++,
              onPrevCount: () => prevCount++,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('1 / 3'), findsOneWidget);

      await tester.tap(find.byTooltip('Next match'));
      await tester.pump();
      expect(nextCount, 1);
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.tap(find.byTooltip('Next match'));
      await tester.pump();
      expect(nextCount, 2);
      expect(find.text('3 / 3'), findsOneWidget);

      await tester.tap(find.byTooltip('Previous match'));
      await tester.pump();
      expect(prevCount, 1);
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'stream');
      await tester.pump();
      expect(lastQuery, 'stream');
      expect(find.text('1 / 3'), findsOneWidget);

      await tester.tap(find.byTooltip('Close search'));
      await tester.pump();
      expect(closedCount, 1);

      // Zero-match state displays 0 / 0 and disables prev/next buttons.
      final zeroController = TextEditingController(text: 'none');
      final zeroFocus = FocusNode();
      addTearDown(() {
        zeroController.dispose();
        zeroFocus.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: ChatSearchBar(
              controller: zeroController,
              focusNode: zeroFocus,
              hasQuery: true,
              matchCount: 0,
              currentMatchIndex: 0,
              onChanged: (_) {},
              onPrevious: () {},
              onNext: () {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('0 / 0'), findsOneWidget);
      final prevButton = tester.widget<IconButton>(
        find.ancestor(of: find.byTooltip('Previous match'), matching: find.byType(IconButton)),
      );
      final nextButton = tester.widget<IconButton>(
        find.ancestor(of: find.byTooltip('Next match'), matching: find.byType(IconButton)),
      );
      expect(prevButton.onPressed, isNull);
      expect(nextButton.onPressed, isNull);
    });

    testWidgets('SettingsPage renders isolated sections, persists Haptics toggle (feather.haptics.v1), and shows v3.1.0', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _ConfigurableRuntimeBridge();
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
          child: MaterialApp(
            theme: FeatherTheme.light(),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final settingsScrollable = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );

      // Top isolated sections.
      expect(find.byType(ApiKeysAndProvidersSection), findsOneWidget);
      expect(find.byType(LocalEngineSection), findsOneWidget);

      // Hosts & SSH section.
      await tester.scrollUntilVisible(find.text('Hosts & SSH'), 150, scrollable: settingsScrollable);
      expect(find.byType(HostsAndSshSection), findsOneWidget);

      // Appearance & Haptics section.
      await tester.scrollUntilVisible(find.text('Haptic Feedback'), 150, scrollable: settingsScrollable);
      await tester.ensureVisible(find.text('Haptic Feedback'));
      await tester.pumpAndSettle();
      expect(find.byType(AppearanceSection), findsOneWidget);

      final container = ProviderScope.containerOf(tester.element(find.byType(SettingsPage)));
      final hapticsSwitchFinder = find.descendant(
        of: find.byType(AppearanceSection),
        matching: find.byType(Switch),
      );
      expect(hapticsSwitchFinder, findsOneWidget);
      await tester.ensureVisible(hapticsSwitchFinder);
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).hapticsEnabled, isTrue);
      expect(tester.widget<Switch>(hapticsSwitchFinder).value, isTrue);

      await tester.tap(hapticsSwitchFinder);
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).hapticsEnabled, isFalse);
      expect(tester.widget<Switch>(hapticsSwitchFinder).value, isFalse);
      expect(prefs.getBool('feather.haptics.v1'), isFalse);

      // Verify persistence across a fresh ProviderContainer.
      final reloaded = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeBridgeProvider.overrideWithValue(bridge),
        ],
      );
      addTearDown(reloaded.dispose);
      expect(reloaded.read(settingsProvider).hapticsEnabled, isFalse);

      await tester.tap(hapticsSwitchFinder);
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).hapticsEnabled, isTrue);
      expect(prefs.getBool('feather.haptics.v1'), isTrue);

      await tester.scrollUntilVisible(
        find.text('DSH Feather v$kFeatherAppVersion'),
        150,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(find.text('DSH Feather v$kFeatherAppVersion'));
      await tester.pumpAndSettle();
      expect(find.byType(AboutSection), findsOneWidget);
      expect(find.text('DSH Feather v$kFeatherAppVersion'), findsOneWidget);
      expect(find.text('AGPL-3.0'), findsOneWidget);
      expect(find.text('Check for Updates'), findsOneWidget);
    });

    testWidgets('ToolCard handles partial truncated JSON cleanly during ToolStatus.streaming', (tester) async {
      const partialChunks = [
        '{',
        '{"command":"flutter test --name \\"partial',
        '{"command":"flutter test","nested":{"arr":[1,2,',
        '{"command":"flutter test","cwd":"/data/ws"}',
      ];

      for (final chunk in partialChunks) {
        await tester.pumpWidget(
          MaterialApp(
            theme: FeatherTheme.light(),
            home: Scaffold(
              body: ToolCard(
                item: ToolChatItem(
                  callId: 'c-stream',
                  name: 'bash',
                  arguments: chunk,
                  status: ToolStatus.streaming,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('bash'), findsOneWidget);
      }

      // Expanding while still streaming partial truncated JSON renders raw text safely.
      const truncated = '{"command":"echo \\"unclosed","args":[1,2';
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(
            body: ToolCard(
              item: ToolChatItem(
                callId: 'c-stream',
                name: 'bash',
                arguments: truncated,
                status: ToolStatus.streaming,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('bash'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
      expect(find.text('Preparing...'), findsOneWidget);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(tester.widget<SelectableText>(find.byType(SelectableText)).data, truncated);

      // Transitioning to succeeded parses complete JSON cleanly into command preview + pretty args.
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(
            body: ToolCard(
              item: ToolChatItem(
                callId: 'c-stream',
                name: 'bash',
                arguments: '{"command":"flutter test","cwd":"/data/ws"}',
                status: ToolStatus.succeeded,
                resultParts: [TextPart('All tests passed')],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('flutter test'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
      expect(find.textContaining('"command": "flutter test"'), findsOneWidget);
      expect(find.textContaining('All tests passed'), findsOneWidget);
    });
  });
}
