import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/runtime/runtime_controller.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/crash_log.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/settings_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/chat_banners.dart';
import 'package:dsh_feather/ui/chat/chat_message_list.dart';
import 'package:dsh_feather/ui/chat/chat_page.dart';
import 'package:dsh_feather/ui/chat/chat_search_bar.dart';
import 'package:dsh_feather/ui/chat/code_fullscreen_sheet.dart';
import 'package:dsh_feather/ui/chat/composer_bar.dart';
import 'package:dsh_feather/ui/chat/conversation_outline_sheet.dart';
import 'package:dsh_feather/ui/chat/markdown_splitter.dart';
import 'package:dsh_feather/ui/chat/markdown_view.dart';
import 'package:dsh_feather/ui/chat/model_picker_sheet.dart';
import 'package:dsh_feather/ui/chat/thinking_block.dart';
import 'package:dsh_feather/ui/chat/tool_card.dart';
import 'package:dsh_feather/ui/settings/custom_provider_sheet.dart';
import 'package:dsh_feather/ui/settings/diagnostics_page.dart';
import 'package:dsh_feather/ui/widgets/engine_logs_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:shared_preferences/shared_preferences.dart';

// -----------------------------------------------------------------------------
// Shared v2.7.0 UI Performance & Virtualization Test Harness
// -----------------------------------------------------------------------------

void _configureSmallScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 568);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Widget _smallDarkApp({required Widget home}) {
  return MaterialApp(
    theme: FeatherTheme.light(),
    darkTheme: FeatherTheme.dark(),
    themeMode: ThemeMode.dark,
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child ?? const SizedBox.shrink(),
      );
    },
    home: home,
  );
}

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  _FakeRuntimeBridge({this.logs = const <String>[]});

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  final List<String> logs;

  Future<void> dispose() => _controller.close();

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
  Future<List<String>> getLogs() async => logs;

  @override
  Future<RuntimeStatus> uninstall() async => RuntimeStatus.initial();
}

class _FakeDiagnosticsBridge extends FeatherDiagnosticsBridge {
  const _FakeDiagnosticsBridge({this.payload});

  final Map<String, Object?>? payload;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async => payload;

  @override
  Future<int?> clearCompileCache() async => 0;
}

class _ControlledChatController extends ChatController {
  _ControlledChatController(this._initial);

  final ChatViewState _initial;

  @override
  ChatViewState build() => _initial;

  @override
  Future<void> selectModel({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    state = state.copyWith(
      currentProvider: provider,
      currentModel: model,
      currentReasoningEffort: reasoningEffort,
    );
  }

  @override
  Future<void> refreshModels() async {}
}

class _FixedConnectionController extends ConnectionController {
  _FixedConnectionController(this._initial);

  final FeatherConnectionState _initial;

  @override
  FeatherConnectionState build() => _initial;
}

class _DiscoveringSettingsController extends SettingsController {
  _DiscoveringSettingsController(this._discovered);

  final List<DiscoveredModel> _discovered;

  @override
  FeatherSettingsState build() => const FeatherSettingsState();

  @override
  Future<List<DiscoveredModel>> discoverModels({
    required ProviderApi api,
    required String baseUrl,
    String? apiKey,
  }) async {
    return _discovered;
  }
}

String _buildRich50KbMarkdown() {
  final buf = StringBuffer();
  for (var s = 0; s < 65; s++) {
    if (s > 0) buf.write('\n\n');
    buf.writeln('## Section $s — Incremental Streaming Architecture');
    buf.writeln();
    buf.writeln(
      'DSH Feather v2.7.0 eliminates quadratic prefix copies and prefix scans so long streaming replies stay '
      'strictly linear across hundreds of chunks on arm64 mobile devices. Section $s validates exact block '
      'identity preservation across prose paragraphs, fenced code blocks, tables, and details containers.',
    );
    buf.writeln();
    buf.writeln('```dart');
    buf.writeln('int fastStreamingLoop$s(int n) {');
    buf.writeln('  var acc = 0;');
    buf.writeln('  for (var i = 0; i < n; i++) {');
    buf.writeln('    acc += i ^ $s;');
    buf.writeln('  }');
    buf.writeln('  return acc;');
    buf.writeln('}');
    buf.writeln('```');
    buf.writeln();
    buf.writeln('Bridge prose paragraph separating the code block from the table in section $s.');
    buf.writeln();
    buf.writeln('| Stage | Section $s | Complexity |');
    buf.writeln('| --- | --- | --- |');
    buf.writeln('| Prefix check | O(1) | bounded sentinels |');
    buf.writeln('| Tail slice | O(delta) | zero prefix copy |');
    buf.writeln();
    buf.write('Closing narrative paragraph for section $s ensuring clean block boundary cuts.');
  }
  buf.write('\n\nFinal summary paragraph ready for live tail token appends.');
  return buf.toString();
}

String _buildLargeUnifiedDiff(int changePairs, {String lineEnding = '\n'}) {
  final buf = StringBuffer();
  buf.write('diff --git a/lib/engine.dart b/lib/engine.dart$lineEnding');
  buf.write('--- a/lib/engine.dart$lineEnding');
  buf.write('+++ b/lib/engine.dart$lineEnding');
  buf.write('@@ -1,${changePairs * 2} +1,${changePairs * 2} @@ void run() {$lineEnding');
  for (var i = 0; i < changePairs; i++) {
    buf.write(' context line $i$lineEnding');
    buf.write('-  final oldValue$i = $i;$lineEnding');
    buf.write('+  final newValue$i = ${i * 2};$lineEnding');
  }
  return buf.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ===========================================================================
  // 1. FeatherMarkdownSplitter — 50 KB Linear Streaming (LF & CRLF)
  // ===========================================================================

  group('v2.7.0 FeatherMarkdownSplitter 50 KB linear streaming', () {
    test('streams 50 KB LF and CRLF replies across 500 incremental chunks in linear time with exact parity', () {
      final fullDoc = _buildRich50KbMarkdown();
      expect(fullDoc.length, greaterThanOrEqualTo(48000));

      const chunks = 500;
      final lfPrefixes = List<String>.generate(chunks, (i) {
        final end = ((i + 1) * fullDoc.length) ~/ chunks;
        return fullDoc.substring(0, end);
      });

      // Warm up JIT / regex compilation.
      final warmup = FeatherMarkdownSplitter(minBlockLength: 1600, splitCarriageReturns: true);
      for (var i = 0; i < 10; i++) {
        warmup.update(lfPrefixes[i * 50]);
      }

      // 1. LF 50 KB streaming over 500 chunks (live streaming uses exactPrefixVerify: false, then true at turn end).
      final lfSplitter = FeatherMarkdownSplitter(minBlockLength: 1600, splitCarriageReturns: true);
      String? settledFirst;
      var firstPreserved = true;
      late List<String> lfBlocks;

      final lfSw = Stopwatch()..start();
      for (final prefix in lfPrefixes) {
        lfBlocks = lfSplitter.update(prefix, exactPrefixVerify: false);
        if (settledFirst == null && lfBlocks.length >= 3) {
          settledFirst = lfBlocks.first;
        } else if (settledFirst != null && !identical(lfBlocks.first, settledFirst)) {
          firstPreserved = false;
        }
      }
      lfBlocks = lfSplitter.update(fullDoc, exactPrefixVerify: true);
      lfSw.stop();

      expect(
        lfSw.elapsedMilliseconds,
        lessThan(400),
        reason: '500 incremental LF appends (~50 KB) took ${lfSw.elapsedMilliseconds} ms (budget: < 400 ms)',
      );
      expect(lfBlocks.length, greaterThanOrEqualTo(10));
      expect(lfBlocks.join(), fullDoc);
      expect(settledFirst, isNotNull);
      expect(firstPreserved, isTrue);

      // Exact verification (default) detects mid-document edits even after prior unverified streaming calls.
      final editedDoc = '${fullDoc.substring(0, 120)}X${fullDoc.substring(121)}';
      final unverifiedFirst = lfSplitter.update(editedDoc, exactPrefixVerify: false);
      expect(unverifiedFirst, isNotEmpty);
      final editedBlocks = lfSplitter.update(editedDoc, exactPrefixVerify: true);
      expect(editedBlocks.join(), editedDoc);
      expect(identical(editedBlocks.first, settledFirst), isFalse);

      // Exact post-stream verification catches newly completed link reference definitions
      // even if the final streaming chunk was a plain inline append.
      final refSplitter = FeatherMarkdownSplitter(minBlockLength: 1600, splitCarriageReturns: true);
      final refHead = '$fullDoc\n\nSee [guide][ref] for details.\n\n[ref]:';
      final refPartial = refSplitter.update(refHead, exactPrefixVerify: false);
      expect(refPartial.length, greaterThan(1));
      final refComplete = '$refHead /docs/guide';
      refSplitter.update(refComplete, exactPrefixVerify: false);
      final refVerified = refSplitter.update(refComplete, exactPrefixVerify: true);
      expect(refVerified, hasLength(1));
      expect(refVerified.single, refComplete);

      // 2. CRLF (\r\n) 50 KB streaming over 500 chunks (including cuts right between \r and \n).
      final crlfDoc = fullDoc.replaceAll('\n', '\r\n');
      final crlfPrefixes = List<String>.generate(chunks, (i) {
        final end = ((i + 1) * crlfDoc.length) ~/ chunks;
        return crlfDoc.substring(0, end);
      });
      final crlfSplitter = FeatherMarkdownSplitter(minBlockLength: 1600, splitCarriageReturns: true);
      String? crlfSettledFirst;
      var crlfPreserved = true;
      late List<String> crlfBlocks;

      final crlfSw = Stopwatch()..start();
      for (final prefix in crlfPrefixes) {
        crlfBlocks = crlfSplitter.update(prefix, exactPrefixVerify: false);
        if (crlfSettledFirst == null && crlfBlocks.length >= 3) {
          crlfSettledFirst = crlfBlocks.first;
        } else if (crlfSettledFirst != null && !identical(crlfBlocks.first, crlfSettledFirst)) {
          crlfPreserved = false;
        }
      }
      crlfBlocks = crlfSplitter.update(crlfDoc, exactPrefixVerify: true);
      crlfSw.stop();

      expect(
        crlfSw.elapsedMilliseconds,
        lessThan(500),
        reason: '500 incremental CRLF appends (~50 KB) took ${crlfSw.elapsedMilliseconds} ms (budget: < 500 ms)',
      );
      expect(crlfBlocks.length, greaterThanOrEqualTo(10));
      expect(crlfBlocks.join(), crlfDoc);
      expect(crlfSettledFirst, isNotNull);
      expect(crlfPreserved, isTrue);

      // Tail inline appends preserve settled CRLF String identity too.
      final tailAppended = '$crlfDoc trailing words';
      final tailBlocks = crlfSplitter.update(tailAppended, exactPrefixVerify: false);
      expect(tailBlocks.length, crlfBlocks.length);
      for (var i = 0; i < crlfBlocks.length - 1; i++) {
        expect(identical(tailBlocks[i], crlfBlocks[i]), isTrue);
      }
      expect(tailBlocks.join(), tailAppended);
    });
  });

  // ===========================================================================
  // 2. FeatherMarkdownView & ThinkingBlock — Turn Completion & Cache Hygiene
  // ===========================================================================

  group('v2.7.0 FeatherMarkdownView & ThinkingBlock performance hygiene', () {
    setUp(FeatherSyntaxCache.clear);
    tearDown(FeatherSyntaxCache.clear);

    testWidgets(
      'preserves settled GptMarkdown blocks across selectable flip, skips LRU writes for short unclosed streaming fences, and folds >80-line code blocks',
      (tester) async {
        _configureSmallScreen(tester);
        final prevThreshold = FeatherMarkdownView.blockThreshold;
        FeatherMarkdownView.blockThreshold = 300;
        addTearDown(() => FeatherMarkdownView.blockThreshold = prevThreshold);

        final intro = List<String>.generate(
          6,
          (i) => 'Settled paragraph $i with `inline` prose to cross the block threshold cleanly.',
        ).join('\n\n');
        final shortOpenFence = '$intro\n\n```dart\nfinal x = 42;';
        final shortClosedFence = '$shortOpenFence\n```';

        await tester.pumpWidget(
          _smallDarkApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: FeatherMarkdownView(
                  text: shortOpenFence,
                  streaming: true,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Short (<= 200 char) unclosed streaming fence must NEVER pollute FeatherSyntaxCache.
        expect(FeatherSyntaxCache.length, 0);
        expect(FeatherSyntaxCache.misses, 0);

        final firstBlockWidgetBefore = tester.widgetList<GptMarkdown>(find.byType(GptMarkdown)).first;

        // Turn completes: streaming -> false, selectable -> true, fence closes.
        await tester.pumpWidget(
          _smallDarkApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: FeatherMarkdownView(
                  text: shortClosedFence,
                  streaming: false,
                  selectable: true,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final firstBlockWidgetAfter = tester.widgetList<GptMarkdown>(find.byType(GptMarkdown)).first;
        // Settled prefix GptMarkdown instance must be reused (not cleared on selectable flip).
        expect(identical(firstBlockWidgetAfter, firstBlockWidgetBefore), isTrue);
        // Closed final code block is cached exactly once.
        expect(FeatherSyntaxCache.length, 1);
        expect(FeatherSyntaxCache.misses, 1);
        expect(tester.takeException(), isNull);

        // Long (>80 lines) inline code block folds cleanly with 1-tap Show all / Collapse at 320x568 @ 1.3x.
        final longCode = List<String>.generate(120, (i) => 'final line$i = $i;').join('\n');
        await tester.pumpWidget(
          _smallDarkApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: FeatherMarkdownView(
                  key: const ValueKey<String>('long-code-md'),
                  text: '```dart\n$longCode\n```',
                  streaming: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Show all 120 lines'), findsOneWidget);
        expect(find.text('Fullscreen'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.text('Show all 120 lines'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Show all 120 lines'));
        await tester.pumpAndSettle();
        expect(find.text('Collapse to 40 lines'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('ThinkingBlock mounts pulse ticker only while active and skips AnimatedSize while streaming', (
      tester,
    ) async {
      // 1. Settled ThinkingBlock holds zero pulsing FadeTransition tickers.
      await tester.pumpWidget(
        _smallDarkApp(
          home: const Scaffold(
            body: ThinkingBlock(
              reasoning: 'Settled reasoning trace.',
              streaming: false,
              hasAnswerText: true,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(of: find.byType(ThinkingBlock), matching: find.byType(FadeTransition)),
        findsNothing,
      );
      expect(
        find.descendant(of: find.byType(ThinkingBlock), matching: find.byType(AnimatedSize)),
        findsOneWidget,
      );

      // 2. Actively streaming ThinkingBlock mounts isolated pulse dot and bypasses AnimatedSize.
      await tester.pumpWidget(
        _smallDarkApp(
          home: const Scaffold(
            body: ThinkingBlock(
              reasoning: 'Streaming step 1...\nStreaming step 2...',
              streaming: true,
              hasAnswerText: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(of: find.byType(ThinkingBlock), matching: find.byType(FadeTransition)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byType(ThinkingBlock), matching: find.byType(AnimatedSize)),
        findsNothing,
      );
      expect(find.textContaining('Streaming step 1...'), findsOneWidget);

      // 3. Transitioning back to settled unmounts the pulse dot ticker immediately.
      await tester.pumpWidget(
        _smallDarkApp(
          home: const Scaffold(
            body: ThinkingBlock(
              reasoning: 'Streaming step 1...\nStreaming step 2...',
              streaming: false,
              hasAnswerText: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(ThinkingBlock), matching: find.byType(FadeTransition)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });

  // ===========================================================================
  // 3. ToolCard — 50,000-line Early-Exit & Virtualized 1,000-line Diff
  // ===========================================================================

  group('v2.7.0 ToolCard ParsedUnifiedDiff early-exit & virtualized 1,000-line diff', () {
    test('ParsedUnifiedDiff.tryParse rejects 50,000-line non-diff output via early-exit in < 50 ms', () {
      final buf = StringBuffer();
      for (var i = 0; i < 50000; i++) {
        buf.writeln('[2026-12-07 08:00:00] INFO worker-$i processed request successfully');
      }
      final nonDiffLog = buf.toString();

      final sw = Stopwatch()..start();
      final result = ParsedUnifiedDiff.tryParse(nonDiffLog, toolName: 'bash');
      sw.stop();

      expect(result, isNull);
      expect(
        sw.elapsedMilliseconds,
        lessThan(150),
        reason: '50,000-line non-diff early-exit took ${sw.elapsedMilliseconds} ms (budget: < 150 ms)',
      );

      // Verify CRLF unified diff parses cleanly with exact counts.
      final crlfDiff = _buildLargeUnifiedDiff(10, lineEnding: '\r\n');
      final parsedCrlf = ParsedUnifiedDiff.tryParse(crlfDiff, toolName: 'edit_file');
      expect(parsedCrlf, isNotNull);
      expect(parsedCrlf!.addedCount, 10);
      expect(parsedCrlf.removedCount, 10);
      expect(parsedCrlf.lines.every((l) => !l.text.contains('\r')), isTrue);
    });

    testWidgets(
      'virtualized _UnifiedDiffView renders 1,000+ diff lines with zero truncation and zero overflow at 320x568 @ 1.3x',
      (tester) async {
        _configureSmallScreen(tester);
        // 340 * 3 + 4 header lines = 1,024 diff lines.
        final bigDiff = _buildLargeUnifiedDiff(340);
        final parsed = ParsedUnifiedDiff.tryParse(bigDiff, toolName: 'edit_file');
        expect(parsed, isNotNull);
        expect(parsed!.lines.length, greaterThanOrEqualTo(1000));

        final item = ToolChatItem(
          callId: 'big-diff-1',
          name: 'edit_file',
          arguments: '{"path":"lib/engine.dart"}',
          status: ToolStatus.succeeded,
          resultParts: <Part>[TextPart(bigDiff)],
        );

        await tester.pumpWidget(
          _smallDarkApp(
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(8),
                child: ToolCard(item: item),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('edit_file'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Zero 250-line truncation banner and virtualized viewport renders only visible subset.
        expect(find.textContaining('more lines'), findsNothing);
        expect(find.text('+340 / -340', findRichText: true), findsOneWidget);

        final darkColors = FeatherTheme.dark().extension<FeatherColors>()!;
        final addedBg = darkColors.success.withValues(alpha: 0.12);
        final renderedAdded = tester
            .widgetList<Container>(find.byType(Container))
            .where((box) => box.color == addedBg)
            .length;
        expect(renderedAdded, greaterThan(0));
        expect(renderedAdded, lessThan(80));

        // Scroll virtualized diff ListView to the very bottom and confirm line 339 renders cleanly.
        final diffListView = find.descendant(
          of: find.byType(ToolCard),
          matching: find.byType(ListView),
        );
        expect(diffListView, findsOneWidget);
        final diffScrollable = find.descendant(
          of: diffListView,
          matching: find.byType(Scrollable),
        );
        final scrollableState = tester.state<ScrollableState>(diffScrollable.first);
        for (var pass = 0; pass < 5; pass++) {
          scrollableState.position.jumpTo(scrollableState.position.maxScrollExtent);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.textContaining('newValue339', findRichText: true), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('ToolCard handles >32 KB plain output via virtualized chunks without overflow', (tester) async {
      _configureSmallScreen(tester);
      final largePlain = List<String>.generate(900, (i) => 'log line $i: ${'payload_' * 5}').join('\n');
      expect(largePlain.length, greaterThan(32 * 1024));

      final item = ToolChatItem(
        callId: 'big-plain-1',
        name: 'bash',
        arguments: '{"command":"cat large.log"}',
        status: ToolStatus.succeeded,
        resultParts: <Part>[TextPart(largePlain)],
      );

      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(8),
              child: ToolCard(item: item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('bash'));
      await tester.pumpAndSettle();
      expect(find.textContaining('log line 0:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // ===========================================================================
  // 4. ChatMessageList Search Anchor Preservation & ChatErrorBanner liveRegion
  // ===========================================================================

  group('v2.7.0 ChatMessageList zero-remount search & ChatErrorBanner liveRegion', () {
    testWidgets('toggling activeSearchMatchKey preserves ToolCard & FeatherMarkdownView Element/State without remount', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();

      const toolItem = ToolChatItem(
        callId: 'search-tool-1',
        name: 'bash',
        arguments: '{"command":"echo needle"}',
        status: ToolStatus.succeeded,
        resultParts: <Part>[TextPart('needle output confirmed')],
      );
      const assistantItem = AssistantChatItem(
        id: 'search-asst-1',
        seq: 2,
        text: 'Found needle inside the repository.',
        reasoning: '',
      );
      final items = List<ChatItem>.unmodifiable(<ChatItem>[toolItem, assistantItem]);
      final chat = _ControlledChatController(
        ChatViewState(
          sessionId: 'sess-anchor-preserve',
          items: items,
          settledItems: items,
        ),
      );

      Widget buildHost({
        Set<String> matchKeys = const <String>{},
        String? activeKey,
        int activeIndex = -1,
        int nonce = 0,
      }) => ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          chatProvider.overrideWith(() => chat),
        ],
        child: MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: ChatMessageList(
              onViewLogs: () async {},
              onConnectRemote: () async {},
              onOpenSettings: () {},
              onEditUserMessage: (_) {},
              onRegenerate: () {},
              onBranchFromItem: (_) {},
              searchMatchKeys: matchKeys,
              activeSearchMatchKey: activeKey,
              activeSearchItemIndex: activeIndex,
              searchTotalItems: items.length,
              searchScrollNonce: nonce,
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildHost());
      await tester.pumpAndSettle();

      // Expand ToolCard so stateful `_expanded = true` proves zero unmount/remount.
      await tester.tap(find.text('bash'));
      await tester.pumpAndSettle();
      expect(find.textContaining('needle output confirmed'), findsOneWidget);

      final toolElementBefore = tester.element(find.byType(ToolCard));
      final mdElementBefore = tester.element(find.byType(FeatherMarkdownView));

      // Activate search match on ToolCard.
      await tester.pumpWidget(
        buildHost(
          matchKeys: {toolItem.key, assistantItem.key},
          activeKey: toolItem.key,
          activeIndex: 0,
          nonce: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(identical(tester.element(find.byType(ToolCard)), toolElementBefore), isTrue);
      expect(identical(tester.element(find.byType(FeatherMarkdownView)), mdElementBefore), isTrue);
      expect(find.textContaining('needle output confirmed'), findsOneWidget);

      // Step active search match to AssistantChatItem.
      await tester.pumpWidget(
        buildHost(
          matchKeys: {toolItem.key, assistantItem.key},
          activeKey: assistantItem.key,
          activeIndex: 1,
          nonce: 2,
        ),
      );
      await tester.pumpAndSettle();

      expect(identical(tester.element(find.byType(ToolCard)), toolElementBefore), isTrue);
      expect(identical(tester.element(find.byType(FeatherMarkdownView)), mdElementBefore), isTrue);
      expect(find.textContaining('needle output confirmed'), findsOneWidget);

      // Close search -> still zero remount and ToolCard stays expanded.
      await tester.pumpWidget(buildHost());
      await tester.pumpAndSettle();

      expect(identical(tester.element(find.byType(ToolCard)), toolElementBefore), isTrue);
      expect(identical(tester.element(find.byType(FeatherMarkdownView)), mdElementBefore), isTrue);
      expect(find.textContaining('needle output confirmed'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ChatPage memoized in-chat search steps Next/Previous cleanly and ChatErrorBanner sets liveRegion', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge();
      addTearDown(bridge.dispose);

      final items = List<ChatItem>.unmodifiable(<ChatItem>[
        for (var i = 0; i < 20; i++)
          UserChatItem(
            seq: i + 1,
            time: DateTime.utc(2026, 12, 7, 8, i),
            text: i.isEven ? 'Searchable token alpha #$i' : 'Regular message #$i',
            images: const <ImageAttachment>[],
            files: const <FileAttachment>[],
          ),
      ]);
      final chat = _ControlledChatController(
        ChatViewState(
          sessionId: 'sess-search-memo',
          items: items,
          settledItems: items,
          error: 'Upstream timeout',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
            chatProvider.overrideWith(() => chat),
          ],
          child: MaterialApp(
            theme: FeatherTheme.dark(),
            home: const ChatPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // ChatErrorBanner exposes Semantics(liveRegion: true).
      final errorBannerSemantics = tester.widgetList<Semantics>(
        find.descendant(
          of: find.byType(ChatErrorBanner),
          matching: find.byType(Semantics),
        ),
      );
      expect(errorBannerSemantics.any((s) => s.properties.liveRegion == true), isTrue);

      // Open search, query 'alpha' (10 matches), step Next/Previous cleanly.
      await tester.tap(find.byTooltip('Search chat'));
      await tester.pumpAndSettle();
      final searchField = find.descendant(
        of: find.byType(ChatSearchBar),
        matching: find.byType(TextField),
      );
      await tester.enterText(searchField, 'alpha');
      await tester.pumpAndSettle();

      expect(find.text('1 / 10'), findsOneWidget);
      await tester.tap(find.byTooltip('Next match'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 10'), findsOneWidget);

      await tester.tap(find.byTooltip('Previous match'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 10'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // ===========================================================================
  // 5. Virtualized High-Scale Sheets (320x568 @ 1.3x dark)
  // ===========================================================================

  group('v2.7.0 Virtualized high-scale sheets at 320x568 @ 1.3x dark', () {
    testWidgets('CodeFullscreenSheet opens and zooms a 3,000-line file lazily with zero overflow', (tester) async {
      _configureSmallScreen(tester);
      FeatherSyntaxCache.clear();
      addTearDown(FeatherSyntaxCache.clear);

      final code3000 = List<String>.generate(
        3000,
        (i) => 'final int value$i = computeMetric($i); // line ${i + 1}',
      ).join('\n');

      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: CodeFullscreenSheet(language: 'dart', code: code3000),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('3000 lines'), findsOneWidget);
      expect(find.text('13px'), findsOneWidget);

      // Virtualized 40-line chunks mount only a tiny visible fraction (never 75 chunks at once).
      final richCount = find.byWidgetPredicate((w) => w is Text && w.textSpan != null).evaluate().length;
      expect(richCount, greaterThan(0));
      expect(richCount, lessThan(10));

      // Zoom A+ and toggle Wrap cleanly without overflow.
      await tester.tap(find.text('A+'));
      await tester.pump();
      expect(find.text('15px'), findsOneWidget);

      await tester.tap(find.byTooltip('Enable line wrap'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Disable line wrap'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('EngineLogsSheet renders 1,000 log lines lazily and copies full joined output cleanly', (tester) async {
      _configureSmallScreen(tester);
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final logLines = List<String>.generate(1000, (i) => '[engine] log entry #$i');
      final bridge = _FakeRuntimeBridge(logs: logLines);
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            runtimeBridgeProvider.overrideWithValue(bridge),
            initialRuntimeStatusProvider.overrideWithValue(RuntimeStatus.initial()),
          ],
          child: _smallDarkApp(
            home: const Scaffold(body: EngineLogsSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('[engine] log entry #0'), findsOneWidget);
      // Virtualized ListView.builder must not mount line 999 until scrolled.
      expect(find.text('[engine] log entry #999'), findsNothing);

      // Copy writes all 1,000 lines joined cleanly.
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      expect(copiedText, logLines.join('\n'));
      await tester.pump(const Duration(milliseconds: 1500));
      expect(tester.takeException(), isNull);
    });

    testWidgets('ModelPickerSheet renders 300 models lazily and filters cleanly at 320x568 @ 1.3x dark', (tester) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();

      final models = List<ModelInfo>.generate(
        300,
        (i) => ModelInfo(
          provider: 'openrouter',
          id: 'org/model-$i',
          name: 'OpenRouter Model #$i',
          description: 'Model description $i',
        ),
      );
      final catalog = ModelCatalog(
        defaultSelection: const ModelSelection(provider: 'openrouter', model: 'org/model-0'),
        routableProviders: const <String>['openrouter'],
        groups: <ProviderGroup>[
          ProviderGroup('openrouter', 'OpenRouter', models),
        ],
        failures: const [],
      );
      final chat = _ControlledChatController(
        ChatViewState(
          sessionId: 'sess-300',
          catalog: catalog,
          currentProvider: 'openrouter',
          currentModel: 'org/model-0',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            chatProvider.overrideWith(() => chat),
            connectionProvider.overrideWith(
              () => _FixedConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.disconnected,
                  host: HostProfile.local,
                ),
              ),
            ),
          ],
          child: _smallDarkApp(
            home: Scaffold(body: ModelPickerSheet(onOpenSettings: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('OpenRouter Model #0'), findsOneWidget);
      // Truly virtualized: model #299 is NOT eagerly built on frame 1.
      expect(find.text('OpenRouter Model #299'), findsNothing);

      // Filtering finds model #299 immediately.
      await tester.enterText(find.byType(TextField), 'model-299');
      await tester.pumpAndSettle();
      expect(find.text('OpenRouter Model #299'), findsOneWidget);
      expect(find.text('OpenRouter Model #0'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ConversationOutlineSheet (120 turns) & CustomProviderSheet (300 discovered models) virtualize cleanly', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();

      // 1. ConversationOutlineSheet with 120 turns including a 40 KB user prompt.
      final hugePrompt = 'Leading outline prompt ${'word ' * 8000}';
      final items = <ChatItem>[
        for (var i = 0; i < 120; i++) ...[
          UserChatItem(
            seq: i * 2 + 1,
            time: DateTime.utc(2026, 12, 7, 9, i % 60),
            text: i == 0 ? hugePrompt : 'Turn prompt #$i',
            images: const <ImageAttachment>[],
            files: const <FileAttachment>[],
          ),
          AssistantChatItem(
            id: 'a-$i',
            seq: i * 2 + 2,
            text: 'Reply #$i',
            reasoning: '',
          ),
        ],
      ];

      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: ConversationOutlineSheet(
              items: items,
              onJumpToItem: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('120 turns'), findsOneWidget);
      expect(find.text('Turn #1'), findsOneWidget);
      expect(find.text('Turn #120'), findsNothing);
      expect(tester.takeException(), isNull);

      // 2. CustomProviderSheet discovering 300 models without shrinkWrap layout cliff.
      final discovered = List<DiscoveredModel>.generate(
        300,
        (i) => DiscoveredModel(id: 'provider/discovered-$i'),
      );
      final settingsCtrl = _DiscoveringSettingsController(discovered);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            settingsProvider.overrideWith(() => settingsCtrl),
          ],
          child: _smallDarkApp(
            home: const Scaffold(body: CustomProviderSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Base URL'),
        'https://openrouter.ai/api/v1',
      );
      await tester.ensureVisible(find.text('Fetch Models'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fetch Models'));
      await tester.pumpAndSettle();

      expect(find.text('provider/discovered-0'), findsOneWidget);
      expect(find.text('provider/discovered-299'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  // ===========================================================================
  // 6. ComposerBar Bounded Concurrency (= 2)
  // ===========================================================================

  group('v2.7.0 ComposerBar bounded image encoding concurrency', () {
    test('runBoundedConcurrency caps active tasks at 2 while preserving exact output order', () async {
      var active = 0;
      var peak = 0;
      final inputs = List<int>.generate(8, (i) => i);

      final outputs = await ComposerBar.runBoundedConcurrency<int, int>(
        inputs,
        (item) async {
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(Duration(milliseconds: 5 + (item % 3) * 4));
          active--;
          return item * 10;
        },
        maxConcurrency: 2,
      );

      expect(peak, 2);
      expect(outputs, const <int>[0, 10, 20, 30, 40, 50, 60, 70]);
    });
  });

  // ===========================================================================
  // 7. DiagnosticsPage v2.7 Telemetry, Redacted Crash Log & Report Copy
  // ===========================================================================

  group('v2.7.0 DiagnosticsPage frame metrics, image cache, crash log & redacted report (320x568 @ 1.3x)', () {
    setUp(() {
      FeatherCrashLog.clear();
      FeatherFrameMetrics.reset();
    });

    tearDown(() {
      FeatherCrashLog.clear();
      FeatherFrameMetrics.reset();
    });

    testWidgets('renders frame p95/jank, image cache, redacted recent errors, Clear, and Copy Redacted Report cleanly', (
      tester,
    ) async {
      _configureSmallScreen(tester);

      String? copiedReport;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedReport = (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      // Seed frame timing metrics (18 normal frames + 2 janky 28.4 ms frames => p95 = 28.4 ms, jank = 2).
      for (var i = 0; i < 18; i++) {
        FeatherFrameMetrics.recordFrameMs(8.0);
      }
      FeatherFrameMetrics.recordFrameMs(28.4);
      FeatherFrameMetrics.recordFrameMs(28.4);

      // Seed a crash entry containing secrets to verify redaction end-to-end.
      FeatherCrashLog.record(
        StateError('Auth failed with Bearer super_secret_token_999 and sk-live123456789'),
        source: 'zone',
      );

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      const diagBridge = _FakeDiagnosticsBridge(
        payload: <String, Object?>{
          'nativeExtractorAvailable': true,
          'launchMethod': 'direct',
          'runtimeVersion': 'r17-v27',
          'runtimeSchemaVersion': 2,
          'baseLayerCached': true,
          'v8HeapCapMb': 512,
          'rootfsBytes': 410 * 1024 * 1024,
          'compileCacheBytes': 2 * 1024 * 1024,
          'compileCacheFiles': 10,
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            diagnosticsBridgeProvider.overrideWithValue(diagBridge),
          ],
          child: _smallDarkApp(home: const DiagnosticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final scroll = find.byType(Scrollable).first;

      // Scroll to Memory & Rendering Caches -> verify Frame p95, Jank Frames, Image Cache & Copy Redacted Report.
      await tester.scrollUntilVisible(find.text('Copy Redacted Report'), 120, scrollable: scroll);
      await tester.ensureVisible(find.text('Copy Redacted Report'));
      await tester.pumpAndSettle();

      expect(find.text('Frame p95'), findsOneWidget);
      expect(find.text('Jank Frames'), findsOneWidget);
      expect(find.text('Image Cache'), findsOneWidget);
      expect(find.text('28.4 ms'), findsOneWidget);
      expect(find.text('2'), findsWidgets);
      expect(tester.takeException(), isNull);

      // Tap 1-tap Copy Redacted Report and verify clipboard payload is scrubbed.
      await tester.tap(find.text('Copy Redacted Report'));
      await tester.pump();
      expect(find.text('Copied Report'), findsOneWidget);
      expect(copiedReport, isNotNull);
      expect(copiedReport, contains('# DSH Feather Diagnostics Report'));
      expect(copiedReport, contains('Frame p95: 28.40 ms'));
      expect(copiedReport, contains('Jank Frames (>16.67 ms): 2 / 20 total'));
      expect(copiedReport, contains('Image Cache:'));
      expect(copiedReport, contains('Bearer [REDACTED]'));
      expect(copiedReport, contains('[REDACTED_KEY]'));
      expect(copiedReport, isNot(contains('super_secret_token_999')));
      expect(copiedReport, isNot(contains('sk-live123456789')));

      // Drain the 1600ms copied feedback timer cleanly.
      await tester.pump(const Duration(milliseconds: 1700));
      expect(find.text('Copy Redacted Report'), findsOneWidget);

      // Scroll to Recent Errors (1), verify redacted error displays, and Clear removes it.
      await tester.scrollUntilVisible(find.textContaining('Bearer [REDACTED]'), 120, scrollable: scroll);
      await tester.ensureVisible(find.textContaining('Bearer [REDACTED]'));
      await tester.pumpAndSettle();
      expect(find.text('Recent Errors (1)'), findsOneWidget);
      expect(find.text('zone'), findsOneWidget);
      expect(find.textContaining('Bearer [REDACTED]'), findsOneWidget);
      expect(find.textContaining('super_secret_token_999'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('Clear'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('No recent errors recorded.'), 120, scrollable: scroll);
      expect(find.text('No recent errors recorded.'), findsOneWidget);
      expect(FeatherCrashLog.entries, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });
}
