import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/feather_platform.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/chat_page.dart';
import 'package:dsh_feather/ui/chat/empty_chat_canvas.dart';
import 'package:dsh_feather/ui/chat/markdown_view.dart';
import 'package:dsh_feather/ui/chat/quick_switcher_dialog.dart';
import 'package:dsh_feather/ui/drawer/sessions_drawer.dart';
import 'package:dsh_feather/ui/settings/diagnostics_page.dart';
import 'package:dsh_feather/ui/settings/settings_page.dart';
import 'package:dsh_feather/ui/settings/settings_sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _configureViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Widget _scaledApp({
  required Widget home,
  double textScale = 1.0,
  ThemeMode themeMode = ThemeMode.light,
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
  _FakeRuntimeBridge([RuntimeStatus? initial]) : _status = initial ?? RuntimeStatus.initial();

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
  Future<RuntimeStatus> uninstall() async => _status;
}

class _FakeDiagnosticsBridge extends FeatherDiagnosticsBridge {
  const _FakeDiagnosticsBridge({this.payload});

  final Map<String, Object?>? payload;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async => payload;

  @override
  Future<int?> clearCompileCache() async => 0;
}

class _FixedConnectionController extends ConnectionController {
  _FixedConnectionController(this._initial);

  final FeatherConnectionState _initial;

  @override
  FeatherConnectionState build() => _initial;

  @override
  Future<void> reconnect() async {}
}

class _FixedSessionsController extends SessionsController {
  _FixedSessionsController(this._initial);

  final SessionsState _initial;

  @override
  SessionsState build() => _initial;

  @override
  Future<void> refresh() async {}

  @override
  void setSearchQuery(String query) {
    state = state.copyWith(searchQuery: query);
  }
}

class _FixedChatController extends ChatController {
  _FixedChatController(this._initial);

  final ChatViewState _initial;

  @override
  ChatViewState build() => _initial;

  @override
  Future<void> refreshModels() async {}
}

void main() {
  group('2-tier Markdown fast-path & invariant SelectionArea', () {
    setUp(() {
      FeatherSyntaxCache.clear();
      FeatherMarkdownFastPath.clearCache();
    });

    testWidgets('renders plain prose via native Text without mounting GptMarkdown', (tester) async {
      await tester.pumpWidget(
        _scaledApp(
          home: const Scaffold(
            body: FeatherMarkdownView(
              text: 'First plain prose paragraph with numbers 42 and punctuation.\n\n'
                  'Second plain prose paragraph rendered natively.',
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(GptMarkdown), findsNothing);
      expect(
        find.text('First plain prose paragraph with numbers 42 and punctuation.'),
        findsOneWidget,
      );
      expect(
        find.text('Second plain prose paragraph rendered natively.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders simple inline emphasis as flat Text.rich with LRU caching', (tester) async {
      const sample = 'Check **bold**, *italic*, ***both***, and ~~strike~~ text.';

      await tester.pumpWidget(
        _scaledApp(
          home: const Scaffold(
            body: FeatherMarkdownView(text: sample),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(GptMarkdown), findsNothing);
      expect(FeatherMarkdownFastPath.cacheLength, 1);

      final richTexts = tester.widgetList<RichText>(find.byType(RichText));
      final matched = richTexts.firstWhere(
        (rt) => rt.text.toPlainText() == 'Check bold, italic, both, and strike text.',
      );
      final root = matched.text as TextSpan;
      final inner =
          root.children != null &&
              root.children!.length == 1 &&
              root.children!.first is TextSpan &&
              (root.children!.first as TextSpan).children != null
          ? root.children!.first as TextSpan
          : root;
      final children = inner.children?.whereType<TextSpan>().toList(growable: false) ?? const <TextSpan>[];
      expect(children, isNotEmpty);
      for (final child in children) {
        expect(child.children, isNull);
      }
      expect(
        children.any((s) => s.text == 'bold' && s.style?.fontWeight == FontWeight.bold),
        isTrue,
      );
      expect(
        children.any((s) => s.text == 'italic' && s.style?.fontStyle == FontStyle.italic),
        isTrue,
      );
      expect(
        children.any(
          (s) =>
              s.text == 'both' &&
              s.style?.fontWeight == FontWeight.bold &&
              s.style?.fontStyle == FontStyle.italic,
        ),
        isTrue,
      );
      expect(
        children.any((s) => s.text == 'strike' && s.style?.decoration == TextDecoration.lineThrough),
        isTrue,
      );

      // Re-rendering the identical paragraph hits the bounded Tier-1 LRU cache.
      await tester.pumpWidget(
        _scaledApp(
          home: const Scaffold(
            body: FeatherMarkdownView(key: ValueKey<String>('rebuilt'), text: sample),
          ),
        ),
      );
      await tester.pump();
      expect(FeatherMarkdownFastPath.cacheLength, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('falls back to GptMarkdown for LaTeX, inline code, tables, underscores & nested delimiters', (
      tester,
    ) async {
      const fallbackSamples = <String>[
        r'Inline math $x^2 + y^2 = z^2$ stays in GptMarkdown.',
        'Use `flutter test` to verify.',
        '| Col A | Col B |\n| --- | --- |\n| 1 | 2 |',
        'Identifier foo_bar_baz keeps underscore fallback.',
        'Nested **bold *and italic* inner** falls back.',
        'Unclosed **bold delimiter falls back safely.',
        '- Item 1\n\n  Indented loose list continuation',
        r'\begin{equation}' '\n\nx + y = 3\n\n' r'\end{equation}',
        'Non-ASCII punctuation foo**«bar»**baz falls back.',
      ];

      for (var i = 0; i < fallbackSamples.length; i++) {
        await tester.pumpWidget(
          _scaledApp(
            home: Scaffold(
              body: FeatherMarkdownView(
                key: ValueKey<int>(i),
                text: fallbackSamples[i],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byType(GptMarkdown),
          findsAtLeastNWidgets(1),
          reason: 'Expected GptMarkdown fallback for sample #$i: ${fallbackSamples[i]}',
        );
        expect(tester.takeException(), isNull);
      }

      // Mixed multi-paragraph block: plain paragraph uses native Text while
      // inline-code paragraph delegates only itself to GptMarkdown.
      await tester.pumpWidget(
        _scaledApp(
          home: const Scaffold(
            body: FeatherMarkdownView(
              text: 'Pure prose paragraph stays native.\n\nRun `dsh serve` to start.',
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Pure prose paragraph stays native.'), findsOneWidget);
      expect(find.byType(GptMarkdown), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('preserves SelectionArea and settled block Element identity across streaming true -> false', (
      tester,
    ) async {
      final prevThreshold = FeatherMarkdownView.blockThreshold;
      FeatherMarkdownView.blockThreshold = 200;
      addTearDown(() => FeatherMarkdownView.blockThreshold = prevThreshold);

      final introParagraphs = List<String>.generate(
        6,
        (i) => 'Settled paragraph $i with enough prose to cross the block threshold cleanly.',
      ).join('\n\n');
      final streamingMarkdown = '$introParagraphs\n\n```dart\nfinal value = 42;';
      final settledMarkdown = '$introParagraphs\n\n```dart\nfinal value = 42;\n```';

      var streaming = true;
      var selectable = false;
      var markdown = streamingMarkdown;
      late StateSetter updateHost;

      await tester.pumpWidget(
        _scaledApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (context, setState) {
                  updateHost = setState;
                  return FeatherMarkdownView(
                    text: markdown,
                    streaming: streaming,
                    selectable: selectable,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final targetTextFinder = find.text(
        'Settled paragraph 0 with enough prose to cross the block threshold cleanly.',
      );
      expect(targetTextFinder, findsOneWidget);
      final beforeTextElement = tester.element(targetTextFinder);
      final beforeSelectionElement = tester.element(find.byType(SelectionArea).first);

      updateHost(() {
        streaming = false;
        selectable = true;
        markdown = settledMarkdown;
      });
      await tester.pump();

      final afterTextElement = tester.element(targetTextFinder);
      final afterSelectionElement = tester.element(find.byType(SelectionArea).first);

      expect(identical(afterSelectionElement, beforeSelectionElement), isTrue);
      expect(identical(afterTextElement, beforeTextElement), isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('Flat syntax renderer & settled folded code block caching', () {
    setUp(() {
      FeatherSyntaxCache.clear();
    });

    test('FeatherSyntaxCache emits depth-1 coalesced TextSpans with exact plain text', () {
      const code = "import 'dart:math';\n// comment line\nint add(int a, int b) => a + b;\n";
      const baseStyle = TextStyle(fontSize: 12.5);

      final span = FeatherSyntaxCache.highlight(
        lang: 'dart',
        brightness: Brightness.dark,
        code: code,
        baseStyle: baseStyle,
      );

      expect(span.toPlainText(), code);
      final children = span.children?.whereType<TextSpan>().toList(growable: false) ?? const <TextSpan>[];
      expect(children, isNotEmpty);

      var hasColoredToken = false;
      for (var i = 0; i < children.length; i++) {
        expect(children[i].children, isNull, reason: 'Child $i must be depth-1 flat');
        if (children[i].style?.color != null) {
          hasColoredToken = true;
        }
        if (i + 1 < children.length) {
          expect(
            children[i].style != children[i + 1].style,
            isTrue,
            reason: 'Adjacent tokens with identical styles should be coalesced',
          );
        }
      }
      expect(hasColoredToken, isTrue);
    });

    testWidgets('caches settled >80-line folded code previews while skipping unclosed streaming fences', (
      tester,
    ) async {
      final longCode = List<String>.generate(120, (i) => 'final int item$i = $i;').join('\n');
      final fenced = '```dart\n$longCode\n```';

      await tester.pumpWidget(
        _scaledApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(text: fenced),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Show all 120 lines'), findsOneWidget);
      expect(FeatherSyntaxCache.misses, 1);
      expect(FeatherSyntaxCache.length, 1);

      // Remounting an identical settled folded block must hit FeatherSyntaxCache.
      await tester.pumpWidget(_scaledApp(home: const Scaffold(body: SizedBox.shrink())));
      await tester.pump();

      await tester.pumpWidget(
        _scaledApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(text: fenced),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(FeatherSyntaxCache.hits, greaterThanOrEqualTo(1));
      expect(FeatherSyntaxCache.misses, 1);

      // Unclosed streaming fence must not pollute FeatherSyntaxCache misses.
      final missesBeforeStreaming = FeatherSyntaxCache.misses;
      await tester.pumpWidget(
        _scaledApp(
          home: const Scaffold(
            body: FeatherMarkdownView(
              text: '```dart\nfinal streamingOnly = 1;',
              streaming: true,
              selectable: false,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(FeatherSyntaxCache.misses, missesBeforeStreaming);
      expect(tester.takeException(), isNull);
    });
  });

  group('Adaptive desktop split-pane (>= 900px), mobile fallback & shortcuts', () {
    testWidgets(
      '1280x800 Linux desktop shows persistent sidebar, switches sessions without Navigator.pop, '
      'toggles with Ctrl+B, and opens QuickSwitcherDialog with Ctrl+K',
      (tester) async {
        _configureViewport(tester, const Size(1280, 800));
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final runtimeBridge = _FakeRuntimeBridge();
        addTearDown(runtimeBridge.dispose);

        final now = DateTime.now();
        final sessionAlpha = SessionSummary(
          sessionId: 'sess-alpha',
          updatedAt: now,
          running: false,
          blank: false,
          agentAvailable: true,
          projections: const SessionProjections(0, <String, Object?>{'title': 'Alpha Architecture'}),
        );
        final sessionBeta = SessionSummary(
          sessionId: 'sess-beta',
          updatedAt: now.subtract(const Duration(minutes: 5)),
          running: false,
          blank: false,
          agentAvailable: true,
          projections: const SessionProjections(0, <String, Object?>{'title': 'Beta Refactor'}),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.linux)),
              sharedPreferencesProvider.overrideWithValue(prefs),
              runtimeBridgeProvider.overrideWithValue(runtimeBridge),
              diagnosticsBridgeProvider.overrideWithValue(const _FakeDiagnosticsBridge()),
              connectionProvider.overrideWith(
                () => _FixedConnectionController(
                  const FeatherConnectionState(
                    phase: ConnectionPhase.disconnected,
                    host: HostProfile.local,
                  ),
                ),
              ),
              sessionsProvider.overrideWith(
                () => _FixedSessionsController(
                  SessionsState(sessions: <SessionSummary>[sessionAlpha, sessionBeta]),
                ),
              ),
              chatProvider.overrideWith(
                () => _FixedChatController(const ChatViewState()),
              ),
            ],
            child: _scaledApp(home: const ChatPage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(SessionsDrawer), findsNothing);
        expect(find.byType(SessionsSidebarBody), findsOneWidget);
        expect(
          tester.widget<SessionsSidebarBody>(find.byType(SessionsSidebarBody)).embedded,
          isTrue,
        );
        expect(find.text('Alpha Architecture'), findsOneWidget);
        expect(find.text('Beta Refactor'), findsOneWidget);

        // Selecting a session in embedded mode updates activeSessionId without popping ChatPage.
        await tester.tap(find.text('Beta Refactor'));
        await tester.pumpAndSettle();
        expect(find.byType(ChatPage), findsOneWidget);
        final container = ProviderScope.containerOf(tester.element(find.byType(ChatPage)));
        expect(container.read(activeSessionIdProvider), 'sess-beta');

        // Ctrl+B collapses and restores the persistent sidebar.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byType(SessionsSidebarBody), findsNothing);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byType(SessionsSidebarBody), findsOneWidget);

        // Ctrl+K opens QuickSwitcherDialog, filters results, and closes cleanly on Escape.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byType(QuickSwitcherDialog), findsOneWidget);

        await tester.enterText(
          find.descendant(of: find.byType(QuickSwitcherDialog), matching: find.byType(TextField)),
          'Alpha',
        );
        await tester.pump();
        expect(
          find.descendant(of: find.byType(QuickSwitcherDialog), matching: find.text('Alpha Architecture')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(QuickSwitcherDialog), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('320x568 @ 1.3x Android mobile keeps slide-over SessionsDrawer with zero overflow', (
      tester,
    ) async {
      _configureViewport(tester, const Size(320, 568));
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final runtimeBridge = _FakeRuntimeBridge();
      addTearDown(runtimeBridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.android)),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(const _FakeDiagnosticsBridge()),
            connectionProvider.overrideWith(
              () => _FixedConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.disconnected,
                  host: HostProfile.local,
                ),
              ),
            ),
            sessionsProvider.overrideWith(() => _FixedSessionsController(SessionsState())),
            chatProvider.overrideWith(() => _FixedChatController(const ChatViewState())),
          ],
          child: _scaledApp(home: const ChatPage(), textScale: 1.3, themeMode: ThemeMode.dark),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SessionsSidebarBody), findsNothing);
      await tester.tap(find.byTooltip('Chats'));
      await tester.pumpAndSettle();

      expect(find.byType(SessionsDrawer), findsOneWidget);
      expect(
        tester.widget<SessionsSidebarBody>(find.byType(SessionsSidebarBody)).embedded,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Platform-aware EmptyChatCanvas, DiagnosticsPage & SettingsPage', () {
    testWidgets('Android renders ~163 MB runtime CTA, Native Zstd Extractor, and Haptic Feedback', (
      tester,
    ) async {
      _configureViewport(tester, const Size(320, 568));
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final runtimeBridge = _FakeRuntimeBridge();
      addTearDown(runtimeBridge.dispose);

      const androidPlatform = FeatherPlatform(os: FeatherHostOs.android);
      const diagBridge = _FakeDiagnosticsBridge(
        payload: <String, Object?>{
          'nativeExtractorAvailable': true,
          'launchMethod': 'direct',
          'runtimeVersion': 'r17',
          'runtimeSchemaVersion': 2,
          'baseLayerCached': true,
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            featherPlatformProvider.overrideWithValue(androidPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(diagBridge),
            connectionProvider.overrideWith(
              () => _FixedConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.disconnected,
                  host: HostProfile.local,
                ),
              ),
            ),
          ],
          child: _scaledApp(
            textScale: 1.3,
            home: Scaffold(
              body: EmptyChatCanvas(
                onViewLogs: () async {},
                onConnectRemote: () async {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Install Local Engine (${FeatherRuntimeRelease.approxInstallLabel})'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('android-diag'),
          overrides: [
            featherPlatformProvider.overrideWithValue(androidPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(diagBridge),
          ],
          child: _scaledApp(textScale: 1.3, home: const DiagnosticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Native Zstd Extractor'), findsOneWidget);
      expect(find.text('Native Crypto'), findsOneWidget);
      expect(find.text('Purge Compile Cache'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('android-settings'),
          overrides: [
            featherPlatformProvider.overrideWithValue(androidPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
          ],
          child: _scaledApp(home: const SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LocalEngineSection), findsOneWidget);
      expect(find.text('On-Device Runtime'), findsOneWidget);
      final scroll = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      await tester.scrollUntilVisible(find.text('Haptic Feedback'), 150, scrollable: scroll);
      expect(find.text('Haptic Feedback'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Linux Desktop renders Local DSH Engine, Local Host Engine diagnostics, and hides Haptics', (
      tester,
    ) async {
      _configureViewport(tester, const Size(1280, 800));
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final runtimeBridge = _FakeRuntimeBridge();
      addTearDown(runtimeBridge.dispose);

      const linuxPlatform = FeatherPlatform(os: FeatherHostOs.linux);
      const diagBridge = _FakeDiagnosticsBridge(
        payload: <String, Object?>{
          'nativeExtractorAvailable': false,
          'platformName': 'Linux',
          'binaryPath': '/usr/local/bin/dsh',
          'processPid': 4242,
          'launchMethod': 'desktop_process',
          'runtimeVersion': '3.0.0',
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            featherPlatformProvider.overrideWithValue(linuxPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(diagBridge),
            connectionProvider.overrideWith(
              () => _FixedConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.disconnected,
                  host: HostProfile.local,
                ),
              ),
            ),
          ],
          child: _scaledApp(
            home: Scaffold(
              body: EmptyChatCanvas(
                onViewLogs: () async {},
                onConnectRemote: () async {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Local DSH Engine'), findsOneWidget);
      expect(find.text('Start Local dsh'), findsOneWidget);
      expect(find.textContaining('~163 MB'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('linux-diag'),
          overrides: [
            featherPlatformProvider.overrideWithValue(linuxPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(diagBridge),
          ],
          child: _scaledApp(home: const DiagnosticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Local Host Engine'), findsOneWidget);
      expect(find.text('Desktop DSH Process'), findsOneWidget);
      expect(find.text('Native Crypto'), findsOneWidget);
      expect(find.text('/usr/local/bin/dsh'), findsOneWidget);
      expect(find.text('4242'), findsOneWidget);
      expect(find.text('Native Zstd Extractor'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('linux-settings'),
          overrides: [
            featherPlatformProvider.overrideWithValue(linuxPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
          ],
          child: _scaledApp(home: const SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LocalEngineSection), findsOneWidget);
      expect(find.text('Local DSH Engine'), findsOneWidget);
      expect(find.text('Start Local dsh'), findsOneWidget);
      expect(find.textContaining('~163 MB'), findsNothing);
      final scroll = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      await tester.scrollUntilVisible(find.text('This Computer'), 150, scrollable: scroll);
      expect(find.text('This Computer'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Appearance'), 150, scrollable: scroll);
      expect(find.text('Haptic Feedback'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('iOS renders remote-only onboarding, Platform & Crypto diagnostics, and hides LocalEngineSection', (
      tester,
    ) async {
      _configureViewport(tester, const Size(320, 568));
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final runtimeBridge = _FakeRuntimeBridge();
      addTearDown(runtimeBridge.dispose);

      const iosPlatform = FeatherPlatform(os: FeatherHostOs.ios);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            featherPlatformProvider.overrideWithValue(iosPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(const _FakeDiagnosticsBridge()),
            connectionProvider.overrideWith(
              () => _FixedConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.disconnected,
                  host: HostProfile.local,
                ),
              ),
            ),
          ],
          child: _scaledApp(
            textScale: 1.3,
            home: Scaffold(
              body: EmptyChatCanvas(
                onViewLogs: () async {},
                onConnectRemote: () async {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Connect a Remote or SSH Host'), findsOneWidget);
      expect(find.textContaining('~163 MB'), findsNothing);
      expect(find.text('Start Local dsh'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('ios-diag'),
          overrides: [
            featherPlatformProvider.overrideWithValue(iosPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(const _FakeDiagnosticsBridge()),
          ],
          child: _scaledApp(textScale: 1.3, home: const DiagnosticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Platform & Crypto'), findsOneWidget);
      expect(find.text('Native Crypto'), findsOneWidget);
      expect(find.text('Native Zstd Extractor'), findsNothing);
      expect(find.text('Purge Compile Cache'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('ios-settings'),
          overrides: [
            featherPlatformProvider.overrideWithValue(iosPlatform),
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
          ],
          child: _scaledApp(home: const SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LocalEngineSection), findsNothing);
      expect(find.text('This Device'), findsNothing);
      expect(find.text('This Computer'), findsNothing);
      final scroll = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      await tester.scrollUntilVisible(find.text('Haptic Feedback'), 150, scrollable: scroll);
      expect(find.text('Haptic Feedback'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
