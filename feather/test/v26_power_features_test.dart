import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/diagnostics_state.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/recent_models_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/conversation_outline_sheet.dart';
import 'package:dsh_feather/ui/chat/engine_host_sheet.dart';
import 'package:dsh_feather/ui/chat/model_picker_sheet.dart';
import 'package:dsh_feather/ui/chat/session_export_sheet.dart';
import 'package:dsh_feather/ui/chat/slash_command_palette.dart';
import 'package:dsh_feather/ui/chat/tool_card.dart';
import 'package:dsh_feather/ui/drawer/sessions_drawer.dart';
import 'package:dsh_feather/ui/settings/diagnostics_page.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// -----------------------------------------------------------------------------
// Shared v2.6.0 test doubles & 320px / 1.3x dark-mode harness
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
        _onFrame(<String, Object?>{
          'type': 'item',
          'streamId': streamId,
          'value': <String, Object?>{
            'type': 'ready',
            'clientId': 'test-client-v26',
            'host': <String, Object?>{'home': '/home/test'},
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

DshClient _createDummyClient() => DshClient.withCarrier(
      _DummyCarrier(),
      backgroundSessionLists: false,
      backgroundLists: false,
    );

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  _FakeRuntimeBridge([RuntimeStatus? initial]) : _status = initial ?? RuntimeStatus.initial();

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _status;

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
  Future<RuntimeStatus> uninstall() async {
    _status = RuntimeStatus.initial();
    return _status;
  }
}

class _FakeDiagnosticsBridge extends FeatherDiagnosticsBridge {
  const _FakeDiagnosticsBridge({this.payload});

  final Map<String, Object?>? payload;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async => payload;

  @override
  Future<int?> clearCompileCache() async => 0;
}

class _PingableConnectionController extends ConnectionController {
  _PingableConnectionController(this._initial, {this.nextLatencyMs = 17});

  final FeatherConnectionState _initial;
  int? nextLatencyMs;
  int measureLatencyCalls = 0;

  @override
  FeatherConnectionState build() => _initial;

  @override
  Future<int?> measureLatency() async {
    measureLatencyCalls++;
    final measured = nextLatencyMs;
    if (measured != null) {
      state = FeatherConnectionState(
        phase: state.phase,
        host: state.host,
        client: state.client,
        errorMessage: state.errorMessage,
        muxState: state.muxState,
        lastLatencyMs: measured,
      );
    }
    return measured;
  }

  @override
  Future<void> reconnect() async {}
}

class _RecordingChatController extends ChatController {
  _RecordingChatController(this._initial);

  final ChatViewState _initial;
  final List<({String provider, String model, String? reasoningEffort})> selections =
      <({String provider, String model, String? reasoningEffort})>[];

  @override
  ChatViewState build() => _initial;

  @override
  Future<void> selectModel({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    selections.add((provider: provider, model: model, reasoningEffort: reasoningEffort));
    state = state.copyWith(
      currentProvider: provider,
      currentModel: model,
      currentReasoningEffort: reasoningEffort,
      clearReasoningEffort: reasoningEffort == null,
    );
  }

  @override
  Future<void> refreshModels() async {}
}

class _StatefulSessionsController extends SessionsController {
  _StatefulSessionsController(this._initial);

  final SessionsState _initial;

  @override
  SessionsState build() => _initial;

  @override
  void setFilter(SessionFilter filter) {
    state = state.copyWith(filter: filter);
  }

  @override
  Future<void> togglePin(String sessionId) async {
    final next = Set<String>.of(state.pinnedIds);
    if (!next.add(sessionId)) {
      next.remove(sessionId);
    }
    state = state.copyWith(
      pinnedIds: next.isEmpty ? const <String>{} : Set<String>.unmodifiable(next),
    );
  }
}

class _RecordedSaveCall {
  const _RecordedSaveCall({
    required this.fileName,
    required this.bytes,
    required this.mimeType,
    this.dialogTitle,
  });

  final String fileName;
  final Uint8List bytes;
  final String mimeType;
  final String? dialogTitle;
}

final class _FakeSaveFilePickerPlatform extends FilePickerPlatform {
  _FakeSaveFilePickerPlatform({this.returnUri});

  Uri? returnUri;
  Object? throwError;
  final List<_RecordedSaveCall> calls = <_RecordedSaveCall>[];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    calls.add(
      _RecordedSaveCall(
        fileName: fileName,
        bytes: Uint8List.fromList(bytes),
        mimeType: mimeType,
        dialogTitle: dialogTitle,
      ),
    );
    if (throwError != null) {
      throw throwError!;
    }
    return returnUri;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v2.6.0 Unified Diff ToolCard (320x568 @ 1.3x dark)', () {
    test('ParsedUnifiedDiff detects unified diffs and ignores plain tool outputs', () {
      const unified =
          '--- a/feather/lib/app.dart\n'
          '+++ b/feather/lib/app.dart\n'
          '@@ -10,4 +10,5 @@ class FeatherApp {\n'
          '   final String version;\n'
          '-  static const label = "v2.5.0";\n'
          '+  static const label = "v2.6.0";\n'
          '+  static const schema = 2;\n';

      final parsed = ParsedUnifiedDiff.tryParse(unified, toolName: 'edit_file');
      expect(parsed, isNotNull);
      expect(parsed!.addedCount, 2);
      expect(parsed.removedCount, 1);
      expect(parsed.lines.where((l) => l.kind == DiffLineKind.hunk), hasLength(1));
      expect(parsed.lines.where((l) => l.kind == DiffLineKind.added), hasLength(2));
      expect(parsed.lines.where((l) => l.kind == DiffLineKind.removed), hasLength(1));

      expect(ParsedUnifiedDiff.tryParse('All 42 tests passed!', toolName: 'bash'), isNull);
      expect(ParsedUnifiedDiff.tryParse('{"status":"ok"}', toolName: 'bash'), isNull);
    });

    testWidgets('renders colored +/- lines, @@ hunk header, +N / -M badge, Raw/Diff toggle, and non-diff output without overflow', (
      tester,
    ) async {
      _configureSmallScreen(tester);

      const diffText =
          '--- a/lib/main.dart\n'
          '+++ b/lib/main.dart\n'
          '@@ -10,4 +10,5 @@ void main() {\n'
          '   runApp(app);\n'
          '-  const version = "2.5.0";\n'
          '+  const version = "2.6.0";\n'
          '+  const layered = true;\n';

      const diffItem = ToolChatItem(
        callId: 'diff-1',
        name: 'edit_file',
        arguments: '{"path":"lib/main.dart"}',
        status: ToolStatus.succeeded,
        resultParts: <Part>[TextPart(diffText)],
      );

      const plainItem = ToolChatItem(
        callId: 'plain-1',
        name: 'bash',
        arguments: '{"command":"flutter test"}',
        status: ToolStatus.failed,
        resultParts: <Part>[TextPart('1 test failed')],
        failure: ToolFailure('ExitError', '1', 'Process exited with status 1'),
      );

      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(8),
              children: const <Widget>[
                ToolCard(item: diffItem),
                ToolCard(item: plainItem),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Expand diff ToolCard.
      await tester.tap(find.text('edit_file'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('+2 / -1', findRichText: true), findsOneWidget);
      expect(find.text('Diff'), findsOneWidget);
      expect(find.text('Raw'), findsOneWidget);
      expect(find.textContaining('@@ -10,4 +10,5 @@', findRichText: true), findsOneWidget);

      // Verify green '+' and red '-' tinted containers exist in dark theme.
      final darkColors = FeatherTheme.dark().extension<FeatherColors>()!;
      final addedBg = darkColors.success.withValues(alpha: 0.12);
      final removedBg = darkColors.danger.withValues(alpha: 0.12);
      final containers = tester.widgetList<Container>(find.byType(Container));
      expect(containers.where((box) => box.color == addedBg).length, 2);
      expect(containers.where((box) => box.color == removedBg).length, 1);

      // Toggle Raw view and back to Diff view cleanly.
      await tester.tap(find.text('Raw'));
      await tester.pumpAndSettle();
      expect(find.text('Output'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Diff'));
      await tester.pumpAndSettle();
      expect(find.text('Raw'), findsOneWidget);

      // Expand plain non-diff ToolCard with dual result + failure -> renders normally without diff badge.
      await tester.ensureVisible(find.text('bash'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('bash'));
      await tester.pumpAndSettle();
      expect(find.text('1 test failed'), findsOneWidget);
      await tester.ensureVisible(find.text('ExitError: Process exited with status 1'));
      await tester.pumpAndSettle();
      expect(find.text('ExitError: Process exited with status 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('v2.6.0 ConversationOutlineSheet & /outline (320x568 @ 1.3x dark)', () {
    testWidgets('lists user turns with tool/reasoning/error counts, jumps on tap, and renders empty state without overflow', (
      tester,
    ) async {
      _configureSmallScreen(tester);

      final items = <ChatItem>[
        UserChatItem(
          seq: 1,
          time: DateTime.utc(2026, 6, 1, 9, 0),
          text: 'Inspect the native SHA-256 extractor and run ASan tests.',
          images: const <ImageAttachment>[],
          files: const <FileAttachment>[],
        ),
        const ToolChatItem(
          callId: 't1',
          name: 'read_file',
          arguments: '{"path":"feather_extract.c"}',
          status: ToolStatus.succeeded,
        ),
        const ToolChatItem(
          callId: 't2',
          name: 'bash',
          arguments: '{"command":"./extract_test"}',
          status: ToolStatus.succeeded,
        ),
        const AssistantChatItem(
          id: 'a1',
          seq: 2,
          reasoning: 'Checking FIPS 180-4 test vectors and LSan leak report.',
          text: 'All 19 C tests passed.',
        ),
        UserChatItem(
          seq: 3,
          time: DateTime.utc(2026, 6, 1, 9, 5),
          text: 'Verify corrupt archive failure handling.',
          images: const <ImageAttachment>[],
          files: const <FileAttachment>[],
        ),
        const ToolChatItem(
          callId: 't3',
          name: 'bash',
          arguments: '{"command":"verify_bad"}',
          status: ToolStatus.failed,
          failure: ToolFailure('ChecksumError', 'CHECKSUM', 'SHA-256 mismatch'),
        ),
        const AssistantChatItem(
          id: 'a2',
          seq: 4,
          reasoning: '',
          text: 'Corrupt archive rejected as expected.',
        ),
      ];

      String? jumpedKey;
      int? jumpedIndex;

      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: ConversationOutlineSheet(
              items: items,
              onJumpToItem: (itemKey, itemIndex) {
                jumpedKey = itemKey;
                jumpedIndex = itemIndex;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Conversation Outline'), findsOneWidget);
      expect(find.text('2 turns'), findsOneWidget);
      expect(find.text('Turn #1'), findsOneWidget);
      expect(find.text('2 tools'), findsOneWidget);
      expect(find.text('Reasoning'), findsOneWidget);
      expect(find.text('Turn #2'), findsOneWidget);
      expect(find.text('1 tool'), findsOneWidget);
      expect(find.text('1 failed'), findsOneWidget);

      await tester.ensureVisible(find.text('Verify corrupt archive failure handling.'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verify corrupt archive failure handling.'));
      await tester.pump();
      expect(jumpedIndex, 4);
      expect(jumpedKey, items[4].key);

      // Empty state renders cleanly with zero overflow.
      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: ConversationOutlineSheet(
              items: const <ChatItem>[],
              onJumpToItem: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0 turns'), findsOneWidget);
      expect(find.text('No turns yet'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // /outline appears in SlashCommandPalette.
      SlashCommandEntry? picked;
      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: SlashCommandPalette(
              query: '/ou',
              skills: const <SkillInfo>[],
              loadingSkills: false,
              onSelect: (entry) => picked = entry,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('/outline'), findsOneWidget);
      await tester.tap(find.text('/outline'));
      await tester.pump();
      expect(picked?.command, '/outline');
      expect(picked?.kind, SlashCommandKind.local);
      expect(tester.takeException(), isNull);
    });
  });

  group('v2.6.0 SessionExportSheet (320x568 @ 1.3x dark)', () {
    testWidgets('shows accurate stats, copies Markdown/Code/JSON with Copied state, and saves .md/.json via FilePicker', (
      tester,
    ) async {
      _configureSmallScreen(tester);

      final copiedTexts = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<Object?, Object?>?;
            final text = args?['text'];
            if (text is String) copiedTexts.add(text);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final previousPicker = FilePickerPlatform.instance;
      final fakePicker = _FakeSaveFilePickerPlatform(
        returnUri: Uri.parse('content://com.android.externalstorage/documents/export'),
      );
      FilePickerPlatform.instance = fakePicker;
      addTearDown(() => FilePickerPlatform.instance = previousPicker);

      final items = <ChatItem>[
        UserChatItem(
          seq: 1,
          time: DateTime.utc(2026, 6, 1, 10, 0),
          text: 'Generate Dart and shell snippets.',
          images: const <ImageAttachment>[],
          files: const <FileAttachment>[],
        ),
        const ToolChatItem(
          callId: 'exp-1',
          name: 'read_file',
          arguments: '{"path":"pubspec.yaml"}',
          status: ToolStatus.succeeded,
        ),
        const ToolChatItem(
          callId: 'exp-2',
          name: 'bash',
          arguments: '{"command":"false"}',
          status: ToolStatus.failed,
        ),
        const AssistantChatItem(
          id: 'a-exp-1',
          seq: 2,
          reasoning: 'Checking formatting rules before writing snippets.',
          text:
              'Here are two snippets:\n\n'
              '```dart\nfinal version = "2.6.0";\n```\n\n'
              '```bash\nflutter analyze\n```',
          usage: TokenUsage(
            inputTokens: 1200,
            outputTokens: 450,
            cacheReadTokens: 350,
            cacheWriteTokens: 0,
          ),
        ),
      ];

      await tester.pumpWidget(
        _smallDarkApp(
          home: Scaffold(
            body: SessionExportSheet(
              items: items,
              title: 'Release Checklist',
              sessionId: 'sess-export-26',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Verify exact SessionTranscriptStats rendering.
      expect(find.text('Export & Stats'), findsOneWidget);
      expect(find.text('1u · 1a'), findsOneWidget);
      expect(find.text('2 (1 failed)'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2.0k total'), findsOneWidget);
      expect(find.text('In: 1.2k', findRichText: true), findsOneWidget);
      expect(find.text('Out: 450', findRichText: true), findsOneWidget);
      expect(find.text('Cached: 350', findRichText: true), findsOneWidget);

      // Copy Markdown -> exact text + inline 'Copied' indicator.
      await tester.ensureVisible(find.text('Copy Markdown'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy Markdown'));
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      expect(
        copiedTexts.last,
        formatTranscriptMarkdown(title: 'Release Checklist', items: items),
      );

      // Copy Code Blocks -> exact extracted code blocks + inline 'Copied'.
      await tester.ensureVisible(find.text('Copy Code Blocks'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy Code Blocks'));
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      expect(copiedTexts.last, formatTranscriptCodeBlocks(items));
      expect(copiedTexts.last, contains('final version = "2.6.0";'));
      expect(copiedTexts.last, contains('flutter analyze'));

      // Copy JSON -> valid structured JSON matching stats & metadata + inline 'Copied'.
      await tester.ensureVisible(find.text('Copy JSON'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy JSON'));
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      final copiedJson = jsonDecode(copiedTexts.last) as Map<String, Object?>;
      expect(copiedJson['sessionId'], 'sess-export-26');
      expect(copiedJson['title'], 'Release Checklist');
      expect((copiedJson['stats']! as Map<String, Object?>)['codeBlocks'], 2);

      // Save Markdown (.md) invokes FilePicker.saveFile cleanly without throwing.
      await tester.ensureVisible(find.text('Save Markdown (.md)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Markdown (.md)'));
      await tester.pumpAndSettle();
      expect(fakePicker.calls, hasLength(1));
      expect(fakePicker.calls.last.fileName, 'release-checklist.md');
      expect(fakePicker.calls.last.mimeType, 'text/markdown');
      expect(
        utf8.decode(fakePicker.calls.last.bytes),
        formatTranscriptMarkdown(title: 'Release Checklist', items: items),
      );
      expect(find.text('Saved release-checklist.md'), findsWidgets);
      expect(tester.takeException(), isNull);

      // Save JSON (.json) invokes FilePicker.saveFile cleanly.
      await tester.ensureVisible(find.text('Save JSON (.json)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save JSON (.json)'));
      await tester.pumpAndSettle();
      expect(fakePicker.calls, hasLength(2));
      expect(fakePicker.calls.last.fileName, 'release-checklist.json');
      expect(fakePicker.calls.last.mimeType, 'application/json');
      final savedJson = jsonDecode(utf8.decode(fakePicker.calls.last.bytes)) as Map<String, Object?>;
      expect(savedJson['sessionId'], 'sess-export-26');
      expect(tester.takeException(), isNull);

      // Cancelled save falls back gracefully to clipboard without throwing.
      fakePicker.returnUri = null;
      await tester.ensureVisible(find.text('Save Markdown (.md)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Markdown (.md)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Save cancelled'), findsWidgets);
      expect(tester.takeException(), isNull);

      // Let inline Copied reset timer settle cleanly.
      await tester.pump(const Duration(milliseconds: 1500));
    });
  });

  group('v2.6.0 SessionsDrawer Pinning & Filter Chips (320x568 @ 1.3x dark)', () {
    testWidgets('pins/unpins to top and filters All / Pinned / Running without overflow', (tester) async {
      _configureSmallScreen(tester);

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();

      final sOlder = SessionSummary(
        sessionId: 'sess-old',
        updatedAt: now.subtract(const Duration(minutes: 30)),
        running: false,
        blank: false,
        agentAvailable: true,
        projections: const SessionProjections(0, <String, Object?>{'title': 'Alpha Older Chat'}),
      );
      final sRunning = SessionSummary(
        sessionId: 'sess-run',
        updatedAt: now.subtract(const Duration(minutes: 10)),
        running: true,
        blank: false,
        agentAvailable: true,
        projections: const SessionProjections(0, <String, Object?>{'title': 'Beta Running Build'}),
      );
      final sNewest = SessionSummary(
        sessionId: 'sess-new',
        updatedAt: now,
        running: false,
        blank: false,
        agentAvailable: true,
        projections: const SessionProjections(0, <String, Object?>{'title': 'Gamma Newest Chat'}),
      );

      final sessionsCtrl = _StatefulSessionsController(
        SessionsState(sessions: <SessionSummary>[sNewest, sRunning, sOlder]),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            sessionsProvider.overrideWith(() => sessionsCtrl),
            connectionProvider.overrideWith(
              () => _PingableConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.disconnected,
                  host: HostProfile.local,
                ),
              ),
            ),
          ],
          child: _smallDarkApp(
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
      expect(tester.takeException(), isNull);

      expect(find.byKey(const ValueKey<String>('sessions_filter_all')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sessions_filter_pinned')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sessions_filter_running')), findsOneWidget);

      // Initially Gamma Newest Chat sits above Alpha Older Chat.
      expect(
        tester.getTopLeft(find.text('Gamma Newest Chat')).dy,
        lessThan(tester.getTopLeft(find.text('Alpha Older Chat')).dy),
      );

      // Open options for Alpha Older Chat (3rd row -> index 2) and tap Pin.
      final optionButtons = find.byTooltip('Chat options');
      expect(optionButtons, findsNWidgets(3));
      await tester.tap(optionButtons.at(2));
      await tester.pumpAndSettle();
      expect(find.text('Pin'), findsOneWidget);
      await tester.tap(find.text('Pin'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Pinned Alpha Older Chat now renders ABOVE Gamma Newest Chat with pin icon.
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Alpha Older Chat')).dy,
        lessThan(tester.getTopLeft(find.text('Gamma Newest Chat')).dy),
      );

      // Pinned chip shows only Alpha Older Chat.
      await tester.tap(find.byKey(const ValueKey<String>('sessions_filter_pinned')));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Older Chat'), findsOneWidget);
      expect(find.text('Beta Running Build'), findsNothing);
      expect(find.text('Gamma Newest Chat'), findsNothing);

      // Running chip shows only Beta Running Build.
      await tester.tap(find.byKey(const ValueKey<String>('sessions_filter_running')));
      await tester.pumpAndSettle();
      expect(find.text('Beta Running Build'), findsOneWidget);
      expect(find.text('Alpha Older Chat'), findsNothing);
      expect(find.text('Gamma Newest Chat'), findsNothing);

      // All chip restores all 3 chats; unpin moves Alpha back below Gamma.
      await tester.tap(find.byKey(const ValueKey<String>('sessions_filter_all')));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Older Chat'), findsOneWidget);
      expect(find.text('Beta Running Build'), findsOneWidget);
      expect(find.text('Gamma Newest Chat'), findsOneWidget);

      await tester.tap(find.byTooltip('Chat options').first);
      await tester.pumpAndSettle();
      expect(find.text('Unpin'), findsOneWidget);
      await tester.tap(find.text('Unpin'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.push_pin_rounded), findsNothing);
      expect(
        tester.getTopLeft(find.text('Gamma Newest Chat')).dy,
        lessThan(tester.getTopLeft(find.text('Alpha Older Chat')).dy),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('v2.6.0 ModelPickerSheet Recent Models Strip (320x568 @ 1.3x dark)', () {
    testWidgets('renders Recent chips for active host and selects model in 1 tap without overflow', (tester) async {
      _configureSmallScreen(tester);

      SharedPreferences.setMockInitialValues(<String, Object>{
        RecentModelsController.prefsKeyForHost(HostProfile.localId): jsonEncode(<Map<String, Object?>>[
          const RecentModelEntry(
            provider: 'deepseek-official',
            model: 'deepseek-chat',
          ).toJson(),
          const RecentModelEntry(
            provider: 'deepseek-official',
            model: 'deepseek-reasoner',
            reasoningEffort: 'high',
          ).toJson(),
        ]),
      });
      final prefs = await SharedPreferences.getInstance();

      const catalog = ModelCatalog(
        defaultSelection: ModelSelection(provider: 'deepseek-official', model: 'deepseek-reasoner'),
        routableProviders: <String>['deepseek-official'],
        groups: <ProviderGroup>[
          ProviderGroup(
            'deepseek-official',
            'DeepSeek',
            <ModelInfo>[
              ModelInfo(
                provider: 'deepseek-official',
                id: 'deepseek-chat',
                name: 'DeepSeek Chat',
              ),
              ModelInfo(
                provider: 'deepseek-official',
                id: 'deepseek-reasoner',
                name: 'DeepSeek Reasoner',
                efforts: <ReasoningEffort>[
                  ReasoningEffort('low', 'Low', null),
                  ReasoningEffort('high', 'High', null),
                ],
                defaultEffort: 'low',
              ),
            ],
          ),
        ],
        failures: [],
      );

      final chatCtrl = _RecordingChatController(
        const ChatViewState(
          catalog: catalog,
          currentProvider: 'deepseek-official',
          currentModel: 'deepseek-reasoner',
          currentReasoningEffort: 'low',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            chatProvider.overrideWith(() => chatCtrl),
            connectionProvider.overrideWith(
              () => _PingableConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.disconnected,
                  host: HostProfile.local,
                ),
              ),
            ),
          ],
          child: _smallDarkApp(
            home: Scaffold(
              body: ModelPickerSheet(onOpenSettings: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Recent'), findsOneWidget);
      final chatChip = find.byKey(const ValueKey<String>('recent_model_deepseek-official::deepseek-chat'));
      final reasonerChip = find.byKey(const ValueKey<String>('recent_model_deepseek-official::deepseek-reasoner'));
      expect(chatChip, findsOneWidget);
      expect(reasonerChip, findsOneWidget);

      // 1-tap recent chip switches model immediately.
      await tester.ensureVisible(chatChip);
      await tester.pumpAndSettle();
      await tester.tap(chatChip);
      await tester.pumpAndSettle();
      expect(chatCtrl.selections, hasLength(1));
      expect(chatCtrl.selections.single.provider, 'deepseek-official');
      expect(chatCtrl.selections.single.model, 'deepseek-chat');
      expect(tester.takeException(), isNull);
    });
  });

  group('v2.6.0 DiagnosticsPage & EngineHostControlSheet Telemetry (320x568 @ 1.3x dark)', () {
    testWidgets('DiagnosticsPage displays lastExtractMiBPerSec, Schema 2, Base layer cached, RTT & nativeLoadError', (
      tester,
    ) async {
      _configureSmallScreen(tester);

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final client = _createDummyClient();
      addTearDown(client.close);

      final diagBridge = _FakeDiagnosticsBridge(
        payload: <String, Object?>{
          'nativeExtractorAvailable': true,
          'launchMethod': 'direct',
          'runtimeVersion': FeatherRuntimeRelease.runtimeVersion,
          'runtimeSchemaVersion': 2,
          'baseLayerCached': true,
          'lastExtractMs': 2000,
          'lastExtractBytes': 100 * 1024 * 1024,
          'lastExtractEntries': 25319,
          'v8HeapCapMb': 512,
          'rootfsBytes': 400 * 1024 * 1024,
          'compileCacheBytes': 3 * 1024 * 1024,
          'compileCacheFiles': 8,
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            diagnosticsBridgeProvider.overrideWithValue(diagBridge),
            connectionProvider.overrideWith(
              () => _PingableConnectionController(
                FeatherConnectionState(
                  phase: ConnectionPhase.connected,
                  host: HostProfile.local,
                  client: client,
                  lastLatencyMs: 24,
                ),
              ),
            ),
          ],
          child: _smallDarkApp(home: const DiagnosticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Instantiate connectionProvider so DiagnosticsController reads its RTT.
      final container = ProviderScope.containerOf(tester.element(find.byType(DiagnosticsPage)));
      container.read(connectionProvider);
      await container.read(diagnosticsProvider.notifier).refresh();
      await tester.pumpAndSettle();

      expect(find.text('Schema 2 · Layered'), findsOneWidget);
      expect(find.text('Base layer cached'), findsOneWidget);
      expect(find.text('50.0 MiB/s'), findsOneWidget);
      expect(find.text('25319 entries · 2000 ms'), findsOneWidget);
      expect(find.text('24 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Verify nativeLoadError warning box renders cleanly when native extractor fails to load.
      final errorBridge = _FakeDiagnosticsBridge(
        payload: <String, Object?>{
          'nativeExtractorAvailable': false,
          'nativeLoadError': 'dlopen failed: libfeather_extract.so',
          'runtimeSchemaVersion': 2,
          'baseLayerCached': false,
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('diag-error-scope'),
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            diagnosticsBridgeProvider.overrideWithValue(errorBridge),
          ],
          child: _smallDarkApp(home: const DiagnosticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Fallback'), findsOneWidget);
      await tester.ensureVisible(find.text('dlopen failed: libfeather_extract.so'));
      await tester.pumpAndSettle();
      expect(find.text('dlopen failed: libfeather_extract.so'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('EngineHostControlSheet shows live RTT pill, refreshes on Ping, and shows ~163 MB install button', (
      tester,
    ) async {
      _configureSmallScreen(tester);

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final client = _createDummyClient();
      addTearDown(client.close);
      final runtimeBridge = _FakeRuntimeBridge(RuntimeStatus.initial());
      addTearDown(runtimeBridge.dispose);

      final connCtrl = _PingableConnectionController(
        FeatherConnectionState(
          phase: ConnectionPhase.connected,
          host: HostProfile.local,
          client: client,
          lastLatencyMs: 24,
        ),
        nextLatencyMs: 17,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(runtimeBridge),
            connectionProvider.overrideWith(() => connCtrl),
          ],
          child: _smallDarkApp(
            home: Scaffold(
              body: EngineHostControlSheet(
                onOpenSettings: () {},
                onAddHost: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('24 ms'), findsOneWidget);
      expect(find.byTooltip('Ping'), findsOneWidget);
      expect(find.text('Install (~163 MB)'), findsOneWidget);

      await tester.tap(find.byTooltip('Ping'));
      await tester.pumpAndSettle();
      expect(connCtrl.measureLatencyCalls, 1);
      expect(find.text('17 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
