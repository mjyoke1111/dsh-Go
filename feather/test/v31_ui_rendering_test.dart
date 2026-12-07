import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/main.dart' show registerFeatherLicenses;
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/chat_message_items.dart';
import 'package:dsh_feather/ui/chat/chat_message_list.dart';
import 'package:dsh_feather/ui/chat/chat_page.dart';
import 'package:dsh_feather/ui/chat/chat_search_bar.dart';
import 'package:dsh_feather/ui/chat/markdown_view.dart';
import 'package:dsh_feather/ui/chat/tool_card.dart';
import 'package:dsh_feather/ui/settings/settings_sections.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app({
  required Widget home,
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: FeatherTheme.light(),
    darkTheme: FeatherTheme.dark(),
    themeMode: themeMode,
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(textScaler: TextScaler.linear(textScale)),
        child: child ?? const SizedBox.shrink(),
      );
    },
    home: home,
  );
}

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();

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
  Future<List<String>> getLogs() async => const <String>[];

  @override
  Future<RuntimeStatus> uninstall() async => RuntimeStatus.initial();
}

class _MutableChatController extends ChatController {
  _MutableChatController(this._initial);

  final ChatViewState _initial;

  @override
  ChatViewState build() => _initial;

  void emit(ChatViewState next) {
    state = next;
  }

  @override
  Future<void> refreshModels() async {}
}

void main() {
  group('v3.1.0 Markdown fast-path (CJK, snake_case, short-reply cache & 256 LRU)', () {
    setUp(() {
      FeatherSyntaxCache.clear();
      FeatherMarkdownFastPath.clearCache();
    });

    test('cache capacities are bumped to 256', () {
      expect(FeatherSyntaxCache.capacity, 256);
      expect(FeatherMarkdownFastPath.cacheCapacity, 256);
    });

    testWidgets('CJK **bold** / ~~strike~~ and snake_case prose hit native fast-path', (tester) async {
      const cjkSample = '支持**中文加粗**与~~删除线~~以及*斜体*渲染。';
      const snakeSample = 'Updated feather_extract_zstd_tar and **max_scroll_extent** cleanly.';

      await tester.pumpWidget(
        _app(
          home: const Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FeatherMarkdownView(text: cjkSample),
                FeatherMarkdownView(text: snakeSample),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(GptMarkdown), findsNothing);
      expect(FeatherMarkdownFastPath.cacheLength, 2);

      final richTexts = tester.widgetList<RichText>(find.byType(RichText)).toList(growable: false);
      final cjkRich = richTexts.firstWhere((rt) => rt.text.toPlainText() == '支持中文加粗与删除线以及斜体渲染。');
      final cjkRoot = cjkRich.text as TextSpan;
      final cjkInner =
          cjkRoot.children != null &&
              cjkRoot.children!.length == 1 &&
              cjkRoot.children!.first is TextSpan &&
              (cjkRoot.children!.first as TextSpan).children != null
          ? cjkRoot.children!.first as TextSpan
          : cjkRoot;
      final cjkSpans = cjkInner.children?.whereType<TextSpan>().toList(growable: false) ?? const <TextSpan>[];
      expect(cjkSpans.any((s) => s.text == '中文加粗' && s.style?.fontWeight == FontWeight.bold), isTrue);
      expect(cjkSpans.any((s) => s.text == '删除线' && s.style?.decoration == TextDecoration.lineThrough), isTrue);
      expect(cjkSpans.any((s) => s.text == '斜体' && s.style?.fontStyle == FontStyle.italic), isTrue);

      final snakeRich = richTexts.firstWhere(
        (rt) => rt.text.toPlainText() == 'Updated feather_extract_zstd_tar and max_scroll_extent cleanly.',
      );
      final snakeRoot = snakeRich.text as TextSpan;
      final snakeInner =
          snakeRoot.children != null &&
              snakeRoot.children!.length == 1 &&
              snakeRoot.children!.first is TextSpan &&
              (snakeRoot.children!.first as TextSpan).children != null
          ? snakeRoot.children!.first as TextSpan
          : snakeRoot;
      final snakeSpans = snakeInner.children?.whereType<TextSpan>().toList(growable: false) ?? const <TextSpan>[];
      expect(
        snakeSpans.any((s) => s.text == 'max_scroll_extent' && s.style?.fontWeight == FontWeight.bold),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('non-intraword underscores and unclassified non-ASCII punctuation still fall back', (tester) async {
      const fallbacks = <String>[
        'Use _italic_ underscore emphasis safely.',
        'Double foo__bar underscore falls back.',
        'Non-ASCII punctuation foo**«bar»**baz falls back.',
      ];

      for (var i = 0; i < fallbacks.length; i++) {
        await tester.pumpWidget(
          _app(
            home: Scaffold(
              body: FeatherMarkdownView(key: ValueKey<int>(i), text: fallbacks[i]),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(GptMarkdown), findsAtLeastNWidgets(1), reason: 'Expected fallback for: ${fallbacks[i]}');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('caches settled short replies (<1600 chars) across unrelated parent rebuilds', (tester) async {
      var counter = 0;
      late StateSetter rebuildParent;
      const shortMarkdown = 'Short **settled** reply with `inlineCode` under 1600 chars.';

      await tester.pumpWidget(
        _app(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuildParent = setState;
                return Column(
                  children: [
                    Text('tick $counter'),
                    const FeatherMarkdownView(text: shortMarkdown),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      final gptBefore = tester.widget<GptMarkdown>(find.byType(GptMarkdown));
      rebuildParent(() => counter = 1);
      await tester.pump();
      final gptAfter = tester.widget<GptMarkdown>(find.byType(GptMarkdown));

      expect(identical(gptBefore, gptAfter), isTrue);
      expect(find.text('tick 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Unicode thin/narrow spaces (\\u2009 / \\u202F) & email autolink bail out of Tier-1 fast-path', (
      tester,
    ) async {
      const fallbacks = <String>[
        'Check *\u2009spaced* emphasis bailout.',
        'Check **narrow\u202F** emphasis bailout.',
        'Contact user@example.com for support.',
      ];

      for (var i = 0; i < fallbacks.length; i++) {
        await tester.pumpWidget(
          _app(
            home: Scaffold(
              body: FeatherMarkdownView(key: ValueKey<String>('u-$i'), text: fallbacks[i]),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(GptMarkdown), findsAtLeastNWidgets(1), reason: 'Expected fallback for: ${fallbacks[i]}');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('toggling FeatherMarkdownView selectable true -> false -> true never throws used-after-disposed', (
      tester,
    ) async {
      var isSelectable = true;
      late StateSetter updateSelectable;

      await tester.pumpWidget(
        _app(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                updateSelectable = setState;
                return FeatherMarkdownView(
                  text: 'Selectable **markdown** paragraph toggling cleanly.',
                  selectable: isSelectable,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      updateSelectable(() => isSelectable = false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      updateSelectable(() => isSelectable = true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      updateSelectable(() => isSelectable = false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('v3.1.0 _FlatSyntaxSpanRenderer parent-scope inheritance & chunked code blocks', () {
    setUp(FeatherSyntaxCache.clear);

    test('unmapped child scope inherits parent highlight style instead of pushing null', () {
      final span = FeatherSyntaxCache.renderScopeEventsForTesting(
        const <({String? openScope, bool close, String? text})>[
          (openScope: 'comment', close: false, text: null),
          (openScope: null, close: false, text: '// outer '),
          (openScope: 'unmapped_child_scope', close: false, text: null),
          (openScope: null, close: false, text: 'inherited '),
          (openScope: 'strong', close: false, text: null),
          (openScope: null, close: false, text: 'bold-comment'),
          (openScope: null, close: true, text: null),
          (openScope: null, close: true, text: null),
          (openScope: null, close: false, text: ' tail'),
          (openScope: null, close: true, text: null),
        ],
        brightness: Brightness.dark,
      );

      expect(span, isNotNull);
      expect(span!.toPlainText(), '// outer inherited bold-comment tail');
      final children = span.children?.whereType<TextSpan>().toList(growable: false) ?? const <TextSpan>[];
      expect(children.length, 3);

      // Adjacent runs '// outer ' and 'inherited ' share the exact parent comment style and coalesce!
      expect(children[0].text, '// outer inherited ');
      expect(children[0].style?.color, const Color(0xFF7B879B));
      expect(children[0].style?.fontStyle, FontStyle.italic);

      // Modifier-only child ('strong') merges onto parent comment style, preserving color + italic + bold.
      expect(children[1].text, 'bold-comment');
      expect(children[1].style?.color, const Color(0xFF7B879B));
      expect(children[1].style?.fontStyle, FontStyle.italic);
      expect(children[1].style?.fontWeight, FontWeight.w600);

      // Restores parent comment style after closing nested scopes.
      expect(children[2].text, ' tail');
      expect(children[2].style?.color, const Color(0xFF7B879B));
      expect(children[2].style?.fontStyle, FontStyle.italic);
    });

    testWidgets('expands >80-line inline code block into 40-line chunks and collapses cleanly', (tester) async {
      final code120 = List<String>.generate(120, (i) => 'final int line$i = $i;').join('\n');
      final fenced = '```dart\n$code120\n```';

      await tester.pumpWidget(
        _app(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(text: fenced),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Show all 120 lines'), findsOneWidget);
      final scrollFinder = find.descendant(
        of: find.byType(FeatherMarkdownView),
        matching: find.byWidgetPredicate(
          (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
        ),
      );
      expect(scrollFinder, findsOneWidget);

      // Folded preview renders a single Text.rich widget (lines 0..39).
      final foldedRich = find.descendant(
        of: scrollFinder,
        matching: find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
      );
      expect(foldedRich, findsOneWidget);

      // Expand -> 120 lines split into exactly 3 chunks of 40 lines each.
      await tester.ensureVisible(find.text('Show all 120 lines'));
      await tester.pump();
      await tester.tap(find.text('Show all 120 lines'));
      await tester.pump();

      expect(find.text('Collapse to 40 lines'), findsOneWidget);
      final expandedRich = tester.widgetList<Text>(
        find.descendant(
          of: scrollFinder,
          matching: find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
        ),
      ).toList(growable: false);
      expect(expandedRich.length, 3);
      final reconstructed = expandedRich.map((t) => t.textSpan!.toPlainText()).join('\n');
      expect(reconstructed, code120);

      // Collapse back to 40-line preview -> returns to 1 Text.rich widget.
      await tester.ensureVisible(find.text('Collapse to 40 lines'));
      await tester.pump();
      await tester.tap(find.text('Collapse to 40 lines'));
      await tester.pump();
      expect(find.text('Show all 120 lines'), findsOneWidget);
      expect(
        find.descendant(
          of: scrollFinder,
          matching: find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('v3.1.0 ToolCard 100 KB minified single-line diff non-freeze & itemExtent', () {
    testWidgets('expands 100 KB minified single-line diff without freeze and sets fixed itemExtent', (tester) async {
      final hugeMinified = 'var x=${'a1b2c3d4e5' * 10500};';
      expect(hugeMinified.length, greaterThan(100 * 1024));
      final diffText =
          '--- a/bundle.min.js\n'
          '+++ b/bundle.min.js\n'
          '@@ -1,2 +1,2 @@\n'
          '-$hugeMinified\n'
          '+$hugeMinified\n';

      final item = ToolChatItem(
        callId: 'minified-diff-1',
        name: 'edit_file',
        arguments: '{"path":"dist/bundle.min.js"}',
        status: ToolStatus.succeeded,
        resultParts: <Part>[TextPart(diffText)],
      );

      final sw = Stopwatch()..start();
      await tester.pumpWidget(
        _app(
          themeMode: ThemeMode.dark,
          textScale: 1.3,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(8),
              child: ToolCard(item: item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('edit_file'));
      await tester.pumpAndSettle();
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(4000));
      expect(find.text('+1 / -1', findRichText: true), findsOneWidget);

      final diffListView = tester.widget<ListView>(
        find.descendant(of: find.byType(ToolCard), matching: find.byType(ListView)),
      );
      expect(diffListView.itemExtent, isNotNull);
      expect(diffListView.itemExtent!, greaterThan(20.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('v3.1.0 ChatMessageList user drag vs auto-scroll & UserBubble LayoutBuilder removal', () {
    testWidgets('active user drag prevents streaming auto-scroll from snapping back to bottom', (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();

      final settled = List<ChatItem>.unmodifiable(<ChatItem>[
        for (var i = 0; i < 30; i++)
          UserChatItem(
            seq: i + 1,
            time: DateTime.utc(2026, 12, 7, 10, i),
            text: 'Settled message #$i with enough height to create a tall scrollable transcript.',
            images: const <ImageAttachment>[],
            files: const <FileAttachment>[],
          ),
      ]);
      const live0 = AssistantChatItem(
        id: 'live-drag-1',
        rowKey: 'live-drag-1',
        text: 'Streaming chunk 0',
        reasoning: '',
        streaming: true,
      );
      final chat = _MutableChatController(
        ChatViewState(
          sessionId: 'sess-drag',
          items: List<ChatItem>.unmodifiable(<ChatItem>[...settled, live0]),
          settledItems: settled,
          liveDraftItems: const <ChatItem>[live0],
          running: true,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            chatProvider.overrideWith(() => chat),
          ],
          child: _app(
            home: Scaffold(
              body: ChatMessageList(
                onViewLogs: () async {},
                onConnectRemote: () async {},
                onOpenSettings: () {},
                onEditUserMessage: (_) {},
                onRegenerate: () {},
                onBranchFromItem: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Confirm UserBubble renders without a per-row LayoutBuilder.
      expect(
        find.descendant(of: find.byType(UserBubble).first, matching: find.byType(LayoutBuilder)),
        findsNothing,
      );

      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
      final initialMax = scrollable.position.maxScrollExtent;
      expect(initialMax, greaterThan(300));
      expect(scrollable.position.pixels, closeTo(initialMax, 2.0));

      // User starts dragging upward (downward finger motion moves viewport up) by 90px
      // — STILL within the 180px near-bottom threshold, while keeping finger pressed!
      final center = tester.getCenter(find.byType(ChatMessageList));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 70));
      await tester.pump();

      final draggedPixels = scrollable.position.pixels;
      expect(draggedPixels, lessThan(initialMax - 40));

      // Emit new streaming tokens while user is still actively dragging.
      final live1 = AssistantChatItem(
        id: 'live-drag-1',
        rowKey: 'live-drag-1',
        text: List<String>.generate(12, (i) => 'Streaming delta line $i arriving during drag.').join('\n'),
        reasoning: '',
        streaming: true,
      );
      chat.emit(
        ChatViewState(
          sessionId: 'sess-drag',
          items: List<ChatItem>.unmodifiable(<ChatItem>[...settled, live1]),
          settledItems: settled,
          liveDraftItems: <ChatItem>[live1],
          running: true,
        ),
      );
      await tester.pump();
      await tester.pump();

      // Viewport MUST NOT snap to maxScrollExtent while user is holding the drag!
      expect(scrollable.position.pixels, closeTo(draggedPixels, 2.0));
      expect(scrollable.position.pixels, lessThan(scrollable.position.maxScrollExtent - 80));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('mouse-wheel upward scroll disables streaming auto-follow until scrolled back near bottom', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();

      final settled = List<ChatItem>.unmodifiable(<ChatItem>[
        for (var i = 0; i < 30; i++)
          UserChatItem(
            seq: i + 1,
            time: DateTime.utc(2026, 12, 7, 10, i),
            text: 'Wheel scroll settled message #$i with height for scrollable viewport.',
            images: const <ImageAttachment>[],
            files: const <FileAttachment>[],
          ),
      ]);
      const live0 = AssistantChatItem(
        id: 'live-wheel-1',
        rowKey: 'live-wheel-1',
        text: 'Initial streaming chunk',
        reasoning: '',
        streaming: true,
      );
      final chat = _MutableChatController(
        ChatViewState(
          sessionId: 'sess-wheel',
          items: List<ChatItem>.unmodifiable(<ChatItem>[...settled, live0]),
          settledItems: settled,
          liveDraftItems: const <ChatItem>[live0],
          running: true,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            chatProvider.overrideWith(() => chat),
          ],
          child: _app(
            home: Scaffold(
              body: ChatMessageList(
                onViewLogs: () async {},
                onConnectRemote: () async {},
                onOpenSettings: () {},
                onEditUserMessage: (_) {},
                onRegenerate: () {},
                onBranchFromItem: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
      final initialMax = scrollable.position.maxScrollExtent;
      expect(scrollable.position.pixels, closeTo(initialMax, 2.0));

      // Upward mouse-wheel scroll (negative scrollDelta.dy) by 80px (still within 180px!).
      final center = tester.getCenter(find.byType(ChatMessageList));
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      mouse.hover(center);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -80)));
      await tester.pump();

      final scrolledUpPixels = scrollable.position.pixels;
      expect(scrolledUpPixels, lessThan(initialMax - 40));

      // Emit streaming tokens -> auto-follow MUST remain disabled!
      final live1 = AssistantChatItem(
        id: 'live-wheel-1',
        rowKey: 'live-wheel-1',
        text: List<String>.generate(10, (i) => 'Wheel delta line $i while reading upward.').join('\n'),
        reasoning: '',
        streaming: true,
      );
      chat.emit(
        ChatViewState(
          sessionId: 'sess-wheel',
          items: List<ChatItem>.unmodifiable(<ChatItem>[...settled, live1]),
          settledItems: settled,
          liveDraftItems: <ChatItem>[live1],
          running: true,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(scrollable.position.pixels, closeTo(scrolledUpPixels, 2.0));
      expect(scrollable.position.pixels, lessThan(scrollable.position.maxScrollExtent - 80));

      // Scrolling back down to within <= 24px of bottom re-engages auto-follow.
      final downDelta = scrollable.position.maxScrollExtent - scrollable.position.pixels;
      await tester.sendEventToBinding(mouse.scroll(Offset(0, downDelta)));
      await tester.pump();

      final live2 = AssistantChatItem(
        id: 'live-wheel-1',
        rowKey: 'live-wheel-1',
        text: List<String>.generate(18, (i) => 'Wheel delta line $i after returning to bottom.').join('\n'),
        reasoning: '',
        streaming: true,
      );
      chat.emit(
        ChatViewState(
          sessionId: 'sess-wheel',
          items: List<ChatItem>.unmodifiable(<ChatItem>[...settled, live2]),
          settledItems: settled,
          liveDraftItems: <ChatItem>[live2],
          running: true,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(scrollable.position.pixels, closeTo(scrollable.position.maxScrollExtent, 2.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('v3.1.0 Settled-vs-live search memoization & 120ms debounce', () {
    test('ChatSearchCache scans settledItems once and scans only liveTailItems on streaming deltas', () {
      final cache = ChatSearchCache();
      final settled = List<ChatItem>.unmodifiable(<ChatItem>[
        for (var i = 0; i < 40; i++)
          UserChatItem(
            seq: i + 1,
            time: DateTime.utc(2026, 12, 7, 11, i % 60),
            text: i % 10 == 0 ? 'Settled needle #$i' : 'Ordinary turn #$i',
            images: const <ImageAttachment>[],
            files: const <FileAttachment>[],
          ),
      ]);

      final live1 = List<ChatItem>.unmodifiable(const <ChatItem>[
        AssistantChatItem(
          id: 'live-1',
          rowKey: 'live-1',
          text: 'Streaming chunk without match yet',
          reasoning: '',
          streaming: true,
        ),
      ]);
      cache.sync(settledItems: settled, liveTailItems: live1, normalizedQuery: 'needle');
      expect(cache.settledScanCount, 1);
      expect(cache.liveScanCount, 1);
      expect(cache.matches.length, 4);

      // Streaming delta arrives in liveTailItems while settledItems keeps identical ref.
      final live2 = List<ChatItem>.unmodifiable(const <ChatItem>[
        AssistantChatItem(
          id: 'live-1',
          rowKey: 'live-1',
          text: 'Streaming chunk now contains needle!',
          reasoning: '',
          streaming: true,
        ),
      ]);
      cache.sync(settledItems: settled, liveTailItems: live2, normalizedQuery: 'needle');
      expect(cache.settledScanCount, 1);
      expect(cache.liveScanCount, 2);
      expect(cache.matches.length, 5);
      expect(cache.matches.last.itemIndex, 40);
      expect(cache.matchKeys.contains(live2.first.key), isTrue);

      // Identical inputs again -> zero scans!
      cache.sync(settledItems: settled, liveTailItems: live2, normalizedQuery: 'needle');
      expect(cache.settledScanCount, 1);
      expect(cache.liveScanCount, 2);
    });

    testWidgets('ChatPage debounces rapid search query edits over 120ms window', (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge();
      addTearDown(bridge.dispose);

      final items = List<ChatItem>.unmodifiable(<ChatItem>[
        UserChatItem(
          seq: 1,
          time: DateTime.utc(2026, 12, 7, 12, 0),
          text: 'alpha beta',
          images: const <ImageAttachment>[],
          files: const <FileAttachment>[],
        ),
        UserChatItem(
          seq: 2,
          time: DateTime.utc(2026, 12, 7, 12, 1),
          text: 'alpha gamma',
          images: const <ImageAttachment>[],
          files: const <FileAttachment>[],
        ),
      ]);
      final chat = _MutableChatController(
        ChatViewState(sessionId: 'sess-debounce', items: items, settledItems: items),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
            chatProvider.overrideWith(() => chat),
          ],
          child: _app(home: const ChatPage()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Search chat'));
      await tester.pumpAndSettle();
      final searchField = find.descendant(of: find.byType(ChatSearchBar), matching: find.byType(TextField));

      // First edit applies immediately ('alpha' -> 2 matches), arming 120ms debounce window.
      await tester.enterText(searchField, 'alpha');
      await tester.pump();
      expect(find.text('1 / 2'), findsOneWidget);

      // Rapid follow-up edit within 120ms is debounced (still showing 1 / 2 at +50ms).
      await tester.enterText(searchField, 'beta');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('1 / 2'), findsOneWidget);

      // After 120ms debounce expires, 'beta' applies (1 / 1).
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('1 / 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('v3.1.0 Settings About Website & Open Source Licenses', () {
    testWidgets('AboutSection shows Website and Open Source Licenses rows and opens LicensePage', (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge();
      addTearDown(bridge.dispose);

      // Guarded registration must never throw in headless tests lacking assets/fonts/OFL.txt.
      registerFeatherLicenses();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
          child: _app(
            home: const Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: AboutSection(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Website'), findsOneWidget);
      expect(find.text('mjyoke1111.github.io/dsh-Go'), findsOneWidget);
      expect(find.text('Open Source Licenses'), findsOneWidget);

      await tester.ensureVisible(find.text('Open Source Licenses'));
      await tester.tap(find.text('Open Source Licenses'));
      await tester.pumpAndSettle();

      expect(find.byType(LicensePage), findsOneWidget);
      expect(find.text('DSH Feather'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
