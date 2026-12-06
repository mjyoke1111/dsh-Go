import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/markdown_splitter.dart';
import 'package:dsh_feather/ui/chat/markdown_view.dart';
import 'package:dsh_feather/ui/chat/thinking_block.dart';
import 'package:dsh_feather/ui/chat/tool_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FeatherTheme caching', () {
    test('returns identical cached ThemeData instances without reallocating', () {
      expect(identical(FeatherTheme.light(), FeatherTheme.light()), isTrue);
      expect(identical(FeatherTheme.dark(), FeatherTheme.dark()), isTrue);
      expect(identical(FeatherTheme.light(), FeatherTheme.lightTheme), isTrue);
      expect(identical(FeatherTheme.dark(), FeatherTheme.darkTheme), isTrue);
    });
  });

  group('FeatherMarkdownSplitter', () {
    test('keeps short responses as a single block', () {
      final splitter = FeatherMarkdownSplitter(minBlockLength: 1600);
      const shortText = 'Hello **DSH Feather**!\n\nShort reply.';
      final blocks = splitter.update(shortText);
      expect(blocks, hasLength(1));
      expect(identical(blocks.first, shortText), isTrue);
    });

    test('splits long streaming replies incrementally and preserves settled prefix String identity', () {
      final splitter = FeatherMarkdownSplitter(minBlockLength: 400);
      final buf = StringBuffer();
      for (var i = 0; i < 6; i++) {
        if (i > 0) buf.write('\n\n');
        buf.write('Paragraph $i: ${'DSH Feather streams smoothly at 120fps. ' * 6}');
      }
      final firstSnapshot = buf.toString();
      final firstBlocks = splitter.update(firstSnapshot);
      expect(firstBlocks.length, greaterThanOrEqualTo(2));

      // 1. Streaming tokens appended inside the live tail paragraph keep block count
      //    and preserve exact String identity for every settled prefix block.
      final secondSnapshot = '$firstSnapshot Streaming tail token chunk 1 and more words.';
      final secondBlocks = splitter.update(secondSnapshot);
      expect(secondBlocks.length, firstBlocks.length);
      for (var i = 0; i < firstBlocks.length - 1; i++) {
        expect(
          identical(secondBlocks[i], firstBlocks[i]),
          isTrue,
          reason: 'Settled prefix block $i must keep exact String identity',
        );
      }
      expect(secondBlocks.join(), secondSnapshot);
      expect(secondBlocks.last, contains('Streaming tail token chunk 1'));

      // 2. Starting a new paragraph past minBlockLength opens a new tail block
      //    while keeping earlier settled prefix blocks identical.
      final thirdSnapshot = '$secondSnapshot\n\nNext paragraph opening a fresh tail block.';
      final thirdBlocks = splitter.update(thirdSnapshot);
      expect(thirdBlocks.length, greaterThanOrEqualTo(secondBlocks.length));
      for (var i = 0; i < secondBlocks.length - 1; i++) {
        expect(
          identical(thirdBlocks[i], secondBlocks[i]),
          isTrue,
          reason: 'Settled prefix block $i must stay identical across new block cuts',
        );
      }
      expect(thirdBlocks.join(), thirdSnapshot);

      // 3. Identical source returns cached result list in O(1).
      expect(identical(splitter.update(thirdSnapshot), thirdBlocks), isTrue);
    });

    test('never splits inside unclosed code fence, display math, or reference-definition documents', () {
      final splitter = FeatherMarkdownSplitter(minBlockLength: 200);

      final openFence = 'Intro paragraph.\n\n```dart\n${'final x = 42;\n' * 40}';
      expect(splitter.update(openFence), hasLength(1));

      final openMath = 'Intro paragraph.\n\n\$\$\n${'a + b = c\n' * 40}';
      expect(splitter.update(openMath), hasLength(1));

      final withRefDef =
          '${'A long paragraph referencing [docs][1].\n\n' * 15}[1]: https://github.com/mjyoke1111/dsh-Go\n';
      expect(splitter.update(withRefDef), hasLength(1));
    });
  });

  group('FeatherSyntaxCache & FeatherMarkdownView', () {
    setUp(() {
      FeatherSyntaxCache.clear();
    });

    tearDown(() {
      FeatherSyntaxCache.clear();
    });

    test('caches highlighted spans and enforces bounded LRU capacity', () {
      const baseStyle = TextStyle(fontSize: 12.5);
      final first = FeatherSyntaxCache.highlight(
        lang: 'dart',
        brightness: Brightness.dark,
        code: 'void main() => print("fast");',
        baseStyle: baseStyle,
      );
      expect(FeatherSyntaxCache.misses, 1);
      expect(FeatherSyntaxCache.hits, 0);

      final second = FeatherSyntaxCache.highlight(
        lang: 'dart',
        brightness: Brightness.dark,
        code: 'void main() => print("fast");',
        baseStyle: baseStyle,
      );
      expect(identical(first, second), isTrue);
      expect(FeatherSyntaxCache.hits, 1);
      expect(FeatherSyntaxCache.misses, 1);

      // Fill past capacity (96) and confirm bounded eviction.
      for (var i = 0; i < FeatherSyntaxCache.capacity + 20; i++) {
        FeatherSyntaxCache.highlight(
          lang: 'dart',
          brightness: Brightness.light,
          code: 'final v$i = $i;',
          baseStyle: baseStyle,
        );
      }
      expect(FeatherSyntaxCache.length, FeatherSyntaxCache.capacity);
    });

    testWidgets('defers highlighting on large unclosed streaming code block and highlights once closed', (
      tester,
    ) async {
      final largeCode = List.generate(12, (i) => 'final value$i = computeFastResult($i);').join('\n');
      final openMd = 'Streaming code:\n\n```dart\n$largeCode';
      final closedMd = '$openMd\n```';

      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(text: openMd, streaming: true),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(FeatherSyntaxCache.misses, 0);

      // Closing the fence triggers syntax highlighting and caches the result.
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(text: closedMd, streaming: false),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(FeatherSyntaxCache.misses, 1);

      // Tapping Copy must not re-run syntax highlighting.
      final missesBeforeCopy = FeatherSyntaxCache.misses;
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      expect(FeatherSyntaxCache.misses, missesBeforeCopy);
      // Drain the 1400ms copy-feedback timer cleanly before test teardown.
      await tester.pump(const Duration(milliseconds: 1500));
    });
  });

  group('Zero-work collapsed ToolCard & ThinkingBlock', () {
    testWidgets('ToolCard lazily mounts expanded JSON & output only when tapped', (tester) async {
      const item = ToolChatItem(
        callId: 'c1',
        name: 'bash',
        arguments: '{"command":"echo hello","cwd":"/data/ws"}',
        status: ToolStatus.succeeded,
        resultParts: [TextPart('hello world output')],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(
            body: ToolCard(item: item),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('bash'), findsOneWidget);
      expect(find.text('echo hello'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);

      await tester.tap(find.text('bash'));
      await tester.pumpAndSettle();

      expect(find.byType(SelectableText), findsNWidgets(2));
      expect(find.textContaining('hello world output'), findsOneWidget);
    });

    testWidgets('ThinkingBlock unmounts SelectableText while collapsed and mounts on expand', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.dark(),
          home: const Scaffold(
            body: ThinkingBlock(
              reasoning: 'Step 1: analyze bottleneck.\nStep 2: optimize hot path.',
              streaming: false,
              hasAnswerText: true,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Thought process'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);

      await tester.tap(find.text('Thought process'));
      await tester.pumpAndSettle();

      expect(find.byType(SelectableText), findsOneWidget);
      expect(find.textContaining('Step 1: analyze bottleneck.'), findsOneWidget);
    });
  });

  group('SessionsState memoization', () {
    test('caches filteredSessions and groupedSessions across repeated reads', () {
      final now = DateTime.now();
      final list = List<SessionSummary>.generate(
        250,
        (i) => SessionSummary(
          sessionId: 'sess-$i',
          updatedAt: now.subtract(Duration(hours: i * 3)),
          running: i == 0,
          blank: false,
          agentAvailable: true,
          cwd: '/data/ws/project-$i',
        ),
      );

      final state = SessionsState(sessions: list);
      final filtered1 = state.filteredSessions;
      final filtered2 = state.filteredSessions;
      expect(identical(filtered1, filtered2), isTrue);

      final grouped1 = state.groupedSessions;
      final grouped2 = state.groupedSessions;
      expect(identical(grouped1, grouped2), isTrue);
      expect(grouped1.keys, containsAll(['Today', 'Older']));

      final searched = state.copyWith(searchQuery: 'project-42');
      expect(searched.filteredSessions.map((s) => s.sessionId), ['sess-42']);
      expect(identical(searched.filteredSessions, searched.filteredSessions), isTrue);
    });
  });
}
