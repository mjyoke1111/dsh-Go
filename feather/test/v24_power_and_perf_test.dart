import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/runtime/runtime_controller.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/diagnostics_state.dart';
import 'package:dsh_feather/state/drafts_state.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/ssh_tunnel.dart';
import 'package:dsh_feather/state/templates_state.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/code_fullscreen_sheet.dart';
import 'package:dsh_feather/ui/chat/composer_bar.dart';
import 'package:dsh_feather/ui/chat/empty_chat_canvas.dart';
import 'package:dsh_feather/ui/chat/markdown_view.dart';
import 'package:dsh_feather/ui/chat/slash_command_palette.dart';
import 'package:dsh_feather/ui/drawer/sessions_drawer.dart';
import 'package:dsh_feather/ui/settings/diagnostics_page.dart';
import 'package:dsh_feather/ui/settings/settings_page.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// -----------------------------------------------------------------------------
// Shared v2.4.0 test doubles
// -----------------------------------------------------------------------------

/// Valid 1x1 transparent PNG bytes so both magic-byte sniffing and Image.memory succeed.
final Uint8List _kValidPngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0xDA, 0x63, 0x64, 0xF8, 0xCF, 0x50,
  0x0F, 0x00, 0x03, 0x86, 0x01, 0x80, 0x5A, 0x34, 0x7D, 0x6B, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
  0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  _FakeRuntimeBridge({RuntimeStatus? initialStatus})
    : _currentStatus = initialStatus ?? RuntimeStatus.initial();

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _currentStatus;

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => _currentStatus;

  @override
  Future<RuntimeStatus> installAndStart() async => _currentStatus;

  @override
  Future<RuntimeStatus> start() async => _currentStatus;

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

class _FakeDiagnosticsBridge extends FeatherDiagnosticsBridge {
  _FakeDiagnosticsBridge({
    this.diagnosticsPayload,
    this.freedCompileCacheBytes = 0,
  });

  Map<String, Object?>? diagnosticsPayload;
  int? freedCompileCacheBytes;
  int fetchCalls = 0;
  int clearCompileCacheCalls = 0;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async {
    fetchCalls++;
    return diagnosticsPayload;
  }

  @override
  Future<int?> clearCompileCache() async {
    clearCompileCacheCalls++;
    final freed = freedCompileCacheBytes;
    if (freed != null && diagnosticsPayload != null) {
      diagnosticsPayload = {
        ...diagnosticsPayload!,
        'compileCacheBytes': 0,
        'compileCacheFiles': 0,
      };
    }
    return freed;
  }
}

class _DummyMuxLink implements DshMuxLink {
  late DshMuxFrameHandler _onFrame;

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    _onFrame = onFrame;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == r'$events') {
      scheduleMicrotask(() {
        _onFrame({
          'type': 'item',
          'streamId': streamId,
          'value': {
            'type': 'ready',
            'clientId': 'test-client-v24',
            'host': {'home': '/home/test'},
          },
        });
      });
    }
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

class _DummyCarrier extends DshCarrier {
  @override
  String get kind => 'test';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    return const RpcError(DshRemoteException('gateway/not-found', 'unhandled test endpoint'));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async => _DummyMuxLink();

  @override
  Future<void> close() async {}
}

class _FixedConnectionController extends ConnectionController {
  _FixedConnectionController(this._initial);

  final FeatherConnectionState _initial;

  @override
  FeatherConnectionState build() => _initial;
}

class _StubChatController extends ChatController {
  _StubChatController({int initialMemoryCacheCount = 0})
    : _stubMemoryCacheCount = initialMemoryCacheCount;

  int _stubMemoryCacheCount;
  int clearMemoryCacheCalls = 0;

  @override
  ChatViewState build() => const ChatViewState();

  @override
  int get memoryCacheCount => _stubMemoryCacheCount;

  @override
  void clearMemoryCache() {
    clearMemoryCacheCalls++;
    _stubMemoryCacheCount = 0;
  }
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    required this.name,
    required Uint8List bytes,
    int? reportedLength,
  }) : _bytes = bytes,
       _reportedLength = reportedLength ?? bytes.length;

  @override
  final String name;

  final Uint8List _bytes;
  final int? _reportedLength;

  @override
  Uri get uri => Uri.file('/tmp/$name');

  @override
  Never get xFile => throw UnimplementedError('xFile is not used by ComposerBar');

  @override
  int? lengthSync() => _reportedLength;

  @override
  Future<int?> length() async => _reportedLength ?? _bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream<Uint8List>.value(_bytes);
}

final class _FakeFilePickerPlatform extends FilePickerPlatform {
  _FakeFilePickerPlatform({this.nextFiles = const []});

  List<PlatformFile> nextFiles;
  int pickFilesCalls = 0;
  int pickFileCalls = 0;
  FileType? lastType;
  int? lastCompressionQuality;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    pickFilesCalls++;
    lastType = type;
    lastCompressionQuality = compressionQuality;
    return nextFiles;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    pickFileCalls++;
    lastType = type;
    lastCompressionQuality = compressionQuality;
    return nextFiles.isEmpty ? null : nextFiles.first;
  }
}

SessionSummary _session(String id, String title, {String? cwd, DateTime? updatedAt}) {
  return SessionSummary(
    sessionId: id,
    updatedAt: updatedAt ?? DateTime.now(),
    running: false,
    blank: false,
    agentAvailable: true,
    cwd: cwd,
    projections: SessionProjections(0, {'title': title}),
  );
}

void main() {
  group('FeatherSyntaxCache telemetry & zoom style reuse', () {
    setUp(FeatherSyntaxCache.clear);
    tearDown(FeatherSyntaxCache.clear);

    test('tracks hits, misses, length, O(1) highlightWithStyle reuse, and clear() reset', () {
      expect(FeatherSyntaxCache.length, 0);
      expect(FeatherSyntaxCache.hits, 0);
      expect(FeatherSyntaxCache.misses, 0);

      final style13 = FeatherStyle.mono(fontSize: 13.0, color: Colors.black);
      final style17 = FeatherStyle.mono(fontSize: 17.0, color: Colors.black);
      const code = 'void main() { final x = 42; print(x); }';

      final first = FeatherSyntaxCache.highlightWithStyle(
        lang: 'dart',
        brightness: Brightness.light,
        code: code,
        baseStyle: style13,
      );
      expect(FeatherSyntaxCache.length, 1);
      expect(FeatherSyntaxCache.misses, 1);
      expect(FeatherSyntaxCache.hits, 0);
      expect(first.style?.fontSize, 13.0);

      // Zooming font size reuses cached tokens in O(1) without incrementing misses.
      final zoomed = FeatherSyntaxCache.highlightWithStyle(
        lang: 'dart',
        brightness: Brightness.light,
        code: code,
        baseStyle: style17,
      );
      expect(FeatherSyntaxCache.length, 1);
      expect(FeatherSyntaxCache.misses, 1);
      expect(FeatherSyntaxCache.hits, 1);
      expect(zoomed.style?.fontSize, 17.0);
      expect(identical(zoomed.children, first.children), isTrue);

      // Shared monospace font points to gpt_markdown's bundled JetBrainsMono.
      expect(FeatherStyle.monoFamily, 'JetBrainsMono');
      expect(FeatherStyle.monoPackage, 'gpt_markdown');
      expect(style13.fontFamily, 'packages/gpt_markdown/JetBrainsMono');

      FeatherSyntaxCache.clear();
      expect(FeatherSyntaxCache.length, 0);
      expect(FeatherSyntaxCache.hits, 0);
      expect(FeatherSyntaxCache.misses, 0);
    });
  });

  group('CodeFullscreenSheet', () {
    setUp(FeatherSyntaxCache.clear);
    tearDown(FeatherSyntaxCache.clear);

    testWidgets('supports A+/A- zoom with clamping, line numbers, and clipboard copy', (tester) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<Object?, Object?>?;
            copiedText = args?['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      const sampleCode = 'int add(int a, int b) {\n  return a + b;\n}\n';
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(
            body: CodeFullscreenSheet(
              language: 'dart',
              code: sampleCode,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Language pill, trimmed line count, line-number gutter, and default zoom.
      expect(find.text('dart'), findsOneWidget);
      expect(find.text('3 lines'), findsOneWidget);
      expect(find.text('1\n2\n3'), findsOneWidget);
      expect(find.text('13px'), findsOneWidget);

      // Zoom in: 13 -> 15 -> 17.
      await tester.tap(find.text('A+'));
      await tester.pump();
      expect(find.text('15px'), findsOneWidget);

      await tester.tap(find.text('A+'));
      await tester.pump();
      expect(find.text('17px'), findsOneWidget);

      // Zoom out past default and down to minFontSize (9px) clamp.
      for (var i = 0; i < 6; i++) {
        await tester.tap(find.text('A-'));
        await tester.pump();
      }
      expect(find.text('9px'), findsOneWidget);

      // Zoom up to maxFontSize (23px) clamp.
      for (var i = 0; i < 10; i++) {
        await tester.tap(find.text('A+'));
        await tester.pump();
      }
      expect(find.text('23px'), findsOneWidget);

      // Copy writes trimmed code to clipboard and toggles Copy -> Copied -> Copy.
      expect(find.text('Copy'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copiedText, 'int add(int a, int b) {\n  return a + b;\n}');
      expect(find.text('Copied'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.text('Copy'), findsOneWidget);
    });

    testWidgets('opens from FeatherMarkdownView fenced code block Expand code button', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(
                text: '```python\ndef hello():\n    return "feather"\n```',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final expandFinder = find.byTooltip('Expand code');
      expect(expandFinder, findsOneWidget);

      await tester.tap(expandFinder);
      await tester.pumpAndSettle();

      expect(find.byType(CodeFullscreenSheet), findsOneWidget);
      expect(find.text('2 lines'), findsOneWidget);
      expect(find.text('1\n2'), findsOneWidget);
    });
  });

  group('TemplatesController & PromptTemplatesSheet', () {
    test('exposes 5 built-ins, persists custom templates across ProviderContainer, removes, and resets', () async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      final container1 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container1.dispose);

      final initial = container1.read(templatesProvider);
      expect(initial.length, kBuiltInPromptTemplates.length);
      expect(initial.length, 5);
      expect(initial.every((t) => t.builtIn), isTrue);

      final notifier1 = container1.read(templatesProvider.notifier);

      // Blank input is rejected cleanly.
      expect(await notifier1.addTemplate('   ', 'Prompt'), isNull);
      expect(await notifier1.addTemplate('Title', '   '), isNull);

      final created = await notifier1.addTemplate(
        '  PR Summary  ',
        '  Summarize this pull request with risks and test plan.  ',
      );
      expect(created, isNotNull);
      expect(created!.title, 'PR Summary');
      expect(created.prompt, 'Summarize this pull request with risks and test plan.');
      expect(created.builtIn, isFalse);
      expect(container1.read(templatesProvider).length, 6);
      expect(prefs.getString(kTemplatesPrefsKey), isNotNull);

      // Persistence across a fresh ProviderContainer.
      final container2 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container2.dispose);
      final reloaded = container2.read(templatesProvider);
      expect(reloaded.length, 6);
      expect(reloaded.last.id, created.id);
      expect(reloaded.last.title, 'PR Summary');

      // Built-in templates cannot be removed via removeTemplate.
      final notifier2 = container2.read(templatesProvider.notifier);
      await notifier2.removeTemplate(kBuiltInPromptTemplates.first.id);
      expect(container2.read(templatesProvider).length, 6);

      // Custom template removes cleanly and persists removal.
      await notifier2.removeTemplate(created.id);
      expect(container2.read(templatesProvider).length, 5);
      expect(prefs.getString(kTemplatesPrefsKey), isNull);

      // Add two custom templates then resetDefaults().
      await notifier2.addTemplate('Release Notes', 'Draft release notes.');
      await notifier2.addTemplate('SQL Audit', 'Audit SQL queries.');
      expect(container2.read(templatesProvider).length, 7);

      await notifier2.resetDefaults();
      expect(container2.read(templatesProvider), kBuiltInPromptTemplates);
      expect(prefs.getString(kTemplatesPrefsKey), isNull);
    });
  });

  group('SessionsState global preview-snippet search & SessionsDrawer', () {
    test('loads cached snippets, matches preview content in filteredSessions, and centers snippetFor', () async {
      SharedPreferences.setMockInitialValues({
        'feather.cache.chat_snippets.v1.local': jsonEncode({
          's1': 'Investigated Zstandard decompression latency on Android arm64 devices.',
          's2': '${'prefix ' * 25}uniqueNeedleToken for global content search ${'suffix ' * 20}',
        }),
        'feather.cache.chat_preview.v1.local': jsonEncode({
          'sessionId': 's3',
          'items': [
            {'kind': 'user', 'text': 'Check baseline profile rules'},
            {'kind': 'assistant', 'text': 'ART baseline profile verified cleanly.'},
          ],
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final snippets = loadCachedPreviewSnippets(prefs, HostProfile.localId);

      expect(snippets['s1'], contains('Zstandard decompression'));
      expect(snippets['s2'], contains('uniqueNeedleToken'));
      expect(snippets['s3'], contains('ART baseline profile verified cleanly.'));

      final state = SessionsState(
        sessions: [
          _session('s1', 'Performance Tuning'),
          _session('s2', 'Long Thread'),
          _session('s3', 'Startup Notes'),
        ],
        previewSnippets: snippets,
      );

      // Matches cached snippet content even when title does not contain the term.
      final zstdMatches = state.copyWith(searchQuery: 'zstandard');
      expect(zstdMatches.filteredSessions.map((s) => s.sessionId).toList(), ['s1']);
      expect(zstdMatches.snippetFor('s1'), contains('Zstandard decompression'));

      // Centers excerpt window around a deep match in a long snippet.
      final needleMatches = state.copyWith(searchQuery: 'uniqueNeedleToken');
      expect(needleMatches.filteredSessions.map((s) => s.sessionId).toList(), ['s2']);
      final excerpt = needleMatches.snippetFor('s2');
      expect(excerpt, isNotNull);
      expect(excerpt, contains('uniqueNeedleToken'));
      expect(excerpt!.startsWith('…'), isTrue);
      expect(excerpt.endsWith('…'), isTrue);

      // Missing snippet returns null cleanly.
      expect(state.snippetFor('unknown-session'), isNull);
    });

    testWidgets('SessionsDrawer shows preview snippet excerpt only when search query is active', (tester) async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'feather.cache.sessions.v1.local': jsonEncode({
          'v': 1,
          'sessions': [
            {'sessionId': 'sess-a', 'title': 'Kernel Build', 'updatedAt': nowMs},
            {'sessionId': 'sess-b', 'title': 'Design Notes', 'updatedAt': nowMs - 1000},
          ],
        }),
        'feather.cache.chat_snippets.v1.local': jsonEncode({
          'sess-a': 'Cross-compiled libfeather_extract.so with NDK clang.',
          'sess-b': 'Matte charcoal palette and 1px hairlines.',
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final runtimeBridge = _FakeRuntimeBridge();
      addTearDown(runtimeBridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
          ],
          child: MaterialApp(
            theme: FeatherTheme.light(),
            home: Scaffold(
              body: SessionsDrawer(
                onOpenSettings: () {},
                onAddHost: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Both sessions appear, without snippet sublines before searching.
      expect(find.text('Kernel Build'), findsOneWidget);
      expect(find.text('Design Notes'), findsOneWidget);
      expect(find.textContaining('libfeather_extract.so'), findsNothing);

      // Searching by cached preview content filters to sess-a and displays the excerpt.
      await tester.enterText(find.byType(TextField), 'libfeather_extract');
      await tester.pumpAndSettle();

      expect(find.text('Kernel Build'), findsOneWidget);
      expect(find.text('Design Notes'), findsNothing);
      expect(find.textContaining('libfeather_extract.so'), findsOneWidget);
    });
  });

  group('DiagnosticsController, SSH Known-Hosts & DiagnosticsPage', () {
    setUp(FeatherSyntaxCache.clear);
    tearDown(FeatherSyntaxCache.clear);

    test('computes hit rate, purges memory/compile caches, and manages SSH known hosts', () async {
      SharedPreferences.setMockInitialValues({
        FeatherSshKnownHosts.prefsKey: jsonEncode({
          'alpha.example:22': 'ssh-ed25519 SHA256:AAAA1111',
          'beta.example:2222': 'ssh-ed25519 SHA256:BBBB2222',
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final fakeDiagBridge = _FakeDiagnosticsBridge(
        diagnosticsPayload: {
          'nativeExtractorAvailable': true,
          'launchMethod': 'direct',
          'runtimeVersion': 'r16-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-abcdef123456',
          'v8HeapCapMb': 512,
          'rootfsBytes': 620 * 1024 * 1024,
          'compileCacheBytes': 12 * 1024 * 1024,
          'compileCacheFiles': 48,
        },
        freedCompileCacheBytes: 12 * 1024 * 1024,
      );
      final stubChat = _StubChatController(initialMemoryCacheCount: 3);

      // Seed syntax cache: 1 miss + 3 hits => 75% hit rate.
      final style = FeatherStyle.mono(fontSize: 12.5, color: Colors.black);
      for (var i = 0; i < 4; i++) {
        FeatherSyntaxCache.highlight(
          lang: 'dart',
          brightness: Brightness.light,
          code: 'final v = 1;',
          baseStyle: style,
        );
      }
      expect(FeatherSyntaxCache.misses, 1);
      expect(FeatherSyntaxCache.hits, 3);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          diagnosticsBridgeProvider.overrideWithValue(fakeDiagBridge),
          chatProvider.overrideWith(() => stubChat),
        ],
      );
      addTearDown(container.dispose);

      // Seed one saved draft.
      container.read(draftsProvider.notifier).setDraft('sess-1', 'Unsent draft');

      final controller = container.read(diagnosticsProvider.notifier);
      await controller.refresh();

      final s1 = container.read(diagnosticsProvider);
      expect(s1.loading, isFalse);
      expect(s1.native?.nativeExtractorAvailable, isTrue);
      expect(s1.native?.launchMethod, 'direct');
      expect(s1.native?.v8HeapCapMb, 512);
      expect(s1.native?.compileCacheFiles, 48);
      expect(s1.memoryTranscriptCount, 3);
      expect(s1.syntaxCacheEntries, 1);
      expect(s1.syntaxCacheHits, 3);
      expect(s1.syntaxCacheMisses, 1);
      expect(s1.syntaxCacheHitRate, closeTo(0.75, 0.0001));
      expect(s1.draftCount, 1);
      expect(s1.knownSshHostCount, 2);
      expect(s1.knownSshHosts.map((h) => h.hostPort).toList(), ['alpha.example:22', 'beta.example:2222']);

      // Byte formatter sanity checks.
      expect(formatDiagnosticsBytes(0), '0 B');
      expect(formatDiagnosticsBytes(512), '512 B');
      expect(formatDiagnosticsBytes(2048), '2.0 KB');
      expect(formatDiagnosticsBytes(12 * 1024 * 1024), '12.0 MB');

      // Purge in-memory caches resets LRU transcript count and FeatherSyntaxCache telemetry.
      await controller.purgeInMemoryCaches();
      final s2 = container.read(diagnosticsProvider);
      expect(stubChat.clearMemoryCacheCalls, 1);
      expect(s2.memoryTranscriptCount, 0);
      expect(s2.syntaxCacheEntries, 0);
      expect(s2.syntaxCacheHits, 0);
      expect(s2.syntaxCacheMisses, 0);
      expect(s2.syntaxCacheHitRate, 0.0);
      expect(s2.lastActionMessage, contains('Cleared in-memory'));

      // Purge Node 24 compile cache zeros out bytes/files and reports freed bytes.
      await controller.purgeCompileCache();
      final s3 = container.read(diagnosticsProvider);
      expect(fakeDiagBridge.clearCompileCacheCalls, 1);
      expect(s3.native?.compileCacheBytes, 0);
      expect(s3.native?.compileCacheFiles, 0);
      expect(s3.lastActionMessage, contains('12.0 MB freed'));

      // Remove one SSH known host, then clear all.
      await controller.removeKnownHost('alpha.example:22');
      final s4 = container.read(diagnosticsProvider);
      expect(s4.knownSshHostCount, 1);
      expect(listKnownSshHosts(prefs).map((h) => h.hostPort).toList(), ['beta.example:2222']);

      await controller.clearAllKnownHosts();
      final s5 = container.read(diagnosticsProvider);
      expect(s5.knownSshHostCount, 0);
      expect(listKnownSshHosts(prefs), isEmpty);
    });

    testWidgets('DiagnosticsPage renders cards, purges caches, removes SSH hosts, and opens from SettingsPage', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        FeatherSshKnownHosts.prefsKey: jsonEncode({
          'devbox.internal:22': 'ssh-ed25519 SHA256:DEVBOX999',
          'gpu.internal:2222': 'ssh-ed25519 SHA256:GPU888',
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final runtimeBridge = _FakeRuntimeBridge();
      addTearDown(runtimeBridge.dispose);
      final fakeDiagBridge = _FakeDiagnosticsBridge(
        diagnosticsPayload: {
          'nativeExtractorAvailable': true,
          'launchMethod': 'direct',
          'runtimeVersion': 'r16-test',
          'v8HeapCapMb': 384,
          'rootfsBytes': 500 * 1024 * 1024,
          'compileCacheBytes': 4 * 1024 * 1024,
          'compileCacheFiles': 19,
        },
        freedCompileCacheBytes: 4 * 1024 * 1024,
      );
      final stubChat = _StubChatController(initialMemoryCacheCount: 2);

      // Seed 1 syntax cache entry with 1 miss + 1 hit => 50% (1/2).
      final style = FeatherStyle.mono(fontSize: 12.5, color: Colors.black);
      FeatherSyntaxCache.highlight(lang: 'json', brightness: Brightness.light, code: '{"a":1}', baseStyle: style);
      FeatherSyntaxCache.highlight(lang: 'json', brightness: Brightness.light, code: '{"a":1}', baseStyle: style);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            diagnosticsBridgeProvider.overrideWithValue(fakeDiagBridge),
            chatProvider.overrideWith(() => stubChat),
          ],
          child: MaterialApp(
            theme: FeatherTheme.light(),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open DiagnosticsPage from SettingsPage About section.
      final settingsScroll = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      await tester.scrollUntilVisible(find.text('Performance & Diagnostics'), 150, scrollable: settingsScroll);
      await tester.ensureVisible(find.text('Performance & Diagnostics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Performance & Diagnostics'));
      await tester.pumpAndSettle();

      expect(find.byType(DiagnosticsPage), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('direct'), findsOneWidget);
      expect(find.text('r16-test'), findsOneWidget);
      expect(find.text('384 MB'), findsOneWidget);
      expect(find.text('4.0 MB · 19 files'), findsOneWidget);

      // Purge Compile Cache button.
      await tester.tap(find.text('Purge Compile Cache'));
      await tester.pumpAndSettle();
      expect(find.text('0 B · 0 files'), findsOneWidget);
      expect(find.textContaining('4.0 MB freed'), findsOneWidget);

      // Memory & Rendering Caches card + Clear Memory Caches button.
      final diagScroll = find.descendant(
        of: find.byType(DiagnosticsPage),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      await tester.scrollUntilVisible(find.text('Clear Memory Caches'), 150, scrollable: diagScroll);
      await tester.ensureVisible(find.text('Clear Memory Caches'));
      await tester.pumpAndSettle();
      expect(find.text('50% (1/2)'), findsOneWidget);

      await tester.tap(find.text('Clear Memory Caches'));
      await tester.pumpAndSettle();
      expect(find.text('0% (0/0)'), findsOneWidget);

      // SSH Known-Hosts card: remove single host then Clear All.
      await tester.scrollUntilVisible(find.text('devbox.internal:22'), 150, scrollable: diagScroll);
      await tester.ensureVisible(find.text('devbox.internal:22'));
      await tester.pumpAndSettle();
      expect(find.text('devbox.internal:22'), findsOneWidget);
      expect(find.text('gpu.internal:2222'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove devbox.internal:22'));
      await tester.pumpAndSettle();
      expect(find.text('devbox.internal:22'), findsNothing);
      expect(find.text('gpu.internal:2222'), findsOneWidget);

      await tester.ensureVisible(find.text('Clear All'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear All'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear All').last);
      await tester.pumpAndSettle();
      expect(find.text('gpu.internal:2222'), findsNothing);
      expect(find.textContaining('No pinned SSH host fingerprints yet'), findsOneWidget);
    });
  });

  group('SlashCommandPalette v2.4.0 commands', () {
    testWidgets('includes /templates, /perf, /export, and /logs as local slash commands', (tester) async {
      final cases = <(String query, String expectedCmd)>[
        ('/te', '/templates'),
        ('/pe', '/perf'),
        ('/ex', '/export'),
        ('/lo', '/logs'),
      ];

      for (final (query, expectedCmd) in cases) {
        SlashCommandEntry? selected;
        await tester.pumpWidget(
          MaterialApp(
            theme: FeatherTheme.light(),
            home: Scaffold(
              body: SlashCommandPalette(
                query: query,
                skills: const [],
                loadingSkills: false,
                onSelect: (entry) => selected = entry,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text(expectedCmd), findsOneWidget);
        await tester.tap(find.text(expectedCmd));
        await tester.pump();
        expect(selected?.command, expectedCmd);
        expect(selected?.kind, SlashCommandKind.local);
      }
    });
  });

  group('EmptyChatCanvas starter chips & ComposerBar file_picker image selection', () {
    testWidgets('tapping starter chip populates ComposerBar and Attach image uses file_picker without image_picker', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final runtimeBridge = _FakeRuntimeBridge(
        initialStatus: const RuntimeStatus(
          phase: RuntimePhase.running,
          baseUrl: 'http://127.0.0.1:4199',
          token: 'tok-v24',
          runtimeVersion: 'r16-local',
        ),
      );
      addTearDown(runtimeBridge.dispose);

      final carrier = _DummyCarrier();
      final client = DshClient.withCarrier(
        carrier,
        muxOptions: const MuxOptions(
          readyTimeout: Duration(seconds: 2),
          autoReconnect: false,
        ),
      );
      addTearDown(client.close);

      final previousPicker = FilePickerPlatform.instance;
      final fakePicker = _FakeFilePickerPlatform(
        nextFiles: [
          _FakePlatformFile(name: 'diagram.png', bytes: _kValidPngBytes),
        ],
      );
      FilePickerPlatform.instance = fakePicker;
      addTearDown(() => FilePickerPlatform.instance = previousPicker);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            initialRuntimeStatusProvider.overrideWithValue(
              const RuntimeStatus(
                phase: RuntimePhase.running,
                baseUrl: 'http://127.0.0.1:4199',
                token: 'tok-v24',
                runtimeVersion: 'r16-local',
              ),
            ),
            connectionProvider.overrideWith(
              () => _FixedConnectionController(
                FeatherConnectionState(
                  phase: ConnectionPhase.connected,
                  host: HostProfile.local,
                  client: client,
                ),
              ),
            ),
          ],
          child: MaterialApp(
            theme: FeatherTheme.light(),
            home: Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: EmptyChatCanvas(
                      onViewLogs: () async {},
                      onConnectRemote: () async {},
                      onOpenSettings: () {},
                    ),
                  ),
                  ComposerBar(onOpenSettings: () {}),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // EmptyChatCanvas preserves branding and displays built-in starter prompt chips when connected.
      expect(find.text("Hi, I'm DSH Feather."), findsOneWidget);
      expect(find.text('Inspired by DeepSeek Harness'), findsOneWidget);
      expect(find.text('Code Review'), findsOneWidget);
      expect(find.text('Debug & Root Cause'), findsOneWidget);

      // Tapping a starter chip inserts its template prompt into ComposerBar via composerPromptInsertionProvider.
      await tester.tap(find.text('Code Review'));
      await tester.pumpAndSettle();

      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller?.text, contains('Review the following code'));

      // Tapping 'Attach image' calls FilePickerPlatform (FileType.image, compressionQuality: 88) and queues image chip.
      await tester.tap(find.byTooltip('Attach image'));
      await tester.pumpAndSettle();

      expect(fakePicker.pickFilesCalls, 1);
      expect(fakePicker.lastType, FileType.image);
      expect(fakePicker.lastCompressionQuality, 88);
      expect(find.text('diagram.png'), findsOneWidget);

      // Oversized (> 20 MB) or unsupported non-image files are rejected gracefully.
      fakePicker.nextFiles = [
        _FakePlatformFile(
          name: 'huge.png',
          bytes: _kValidPngBytes,
          reportedLength: 21 * 1024 * 1024,
        ),
        _FakePlatformFile(
          name: 'notes.txt',
          bytes: Uint8List.fromList(utf8.encode('plain text not an image')),
        ),
      ];
      await tester.tap(find.byTooltip('Attach image'));
      await tester.pumpAndSettle();

      expect(find.text('huge.png'), findsNothing);
      expect(find.text('notes.txt'), findsNothing);
      expect(find.text('diagram.png'), findsOneWidget);

      await client.close();
      await tester.pump();
    });
  });
}
