import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/app.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/runtime/runtime_controller.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/drafts_state.dart';
import 'package:dsh_feather/state/host_tester.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/settings_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/ssh_tunnel.dart';
import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:dsh_feather/ui/chat/approval_and_question.dart';
import 'package:dsh_feather/ui/chat/chat_banners.dart';
import 'package:dsh_feather/ui/chat/chat_message_list.dart';
import 'package:dsh_feather/ui/chat/chat_page.dart';
import 'package:dsh_feather/ui/chat/chat_search_bar.dart';
import 'package:dsh_feather/ui/chat/code_fullscreen_sheet.dart';
import 'package:dsh_feather/ui/chat/composer_bar.dart';
import 'package:dsh_feather/ui/chat/engine_host_sheet.dart';
import 'package:dsh_feather/ui/chat/markdown_view.dart';
import 'package:dsh_feather/ui/chat/model_picker_sheet.dart';
import 'package:dsh_feather/ui/chat/slash_command_palette.dart';
import 'package:dsh_feather/ui/chat/thinking_block.dart';
import 'package:dsh_feather/ui/chat/tool_card.dart';
import 'package:dsh_feather/ui/drawer/sessions_drawer.dart';
import 'package:dsh_feather/ui/settings/custom_provider_sheet.dart';
import 'package:dsh_feather/ui/settings/diagnostics_page.dart';
import 'package:dsh_feather/ui/settings/host_editor_dialog.dart';
import 'package:dsh_feather/ui/widgets/engine_logs_sheet.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// -----------------------------------------------------------------------------
// Shared v2.5.0 test doubles & helpers
// -----------------------------------------------------------------------------

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  _FakeRuntimeBridge({
    RuntimeStatus? initialStatus,
    this.onGetLogs,
  }) : _currentStatus = initialStatus ?? RuntimeStatus.initial();

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _currentStatus;
  Future<List<String>> Function()? onGetLogs;
  int getLogsCalls = 0;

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
  Future<List<String>> getLogs() async {
    getLogsCalls++;
    if (onGetLogs != null) return onGetLogs!();
    return const <String>[];
  }

  @override
  Future<RuntimeStatus> uninstall() async {
    _currentStatus = RuntimeStatus.initial();
    return _currentStatus;
  }
}

class _FakeDiagnosticsBridge extends FeatherDiagnosticsBridge {
  _FakeDiagnosticsBridge({this.payload});

  final Map<String, Object?>? payload;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() async => payload;

  @override
  Future<int?> clearCompileCache() async => 0;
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
            'clientId': 'test-client-v25',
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

class _ControlledChatController extends ChatController {
  _ControlledChatController(
    this._initial, {
    this.editResult = true,
  });

  final ChatViewState _initial;
  bool editResult;

  int dismissErrorCalls = 0;
  int retryLastFailedPromptCalls = 0;
  int editAndResendCalls = 0;
  String? lastEditedText;
  final List<String> sentMessages = <String>[];

  @override
  ChatViewState build() => _initial;

  void emitState(ChatViewState next) => state = next;

  @override
  void dismissError() {
    dismissErrorCalls++;
    state = state.copyWith(clearError: true, clearLastFailedPrompt: true);
  }

  @override
  Future<void> retryLastFailedPrompt() async {
    retryLastFailedPromptCalls++;
  }

  @override
  Future<bool> editAndResend(
    UserChatItem item,
    String newText, {
    List<PromptImage> images = const [],
    List<({String name, Uint8List bytes})> files = const [],
  }) async {
    editAndResendCalls++;
    lastEditedText = newText;
    return editResult;
  }

  @override
  Future<void> sendMessage(
    String text, {
    List<PromptImage> images = const [],
    List<({String name, Uint8List bytes})> files = const [],
    String? retryRequestId,
  }) async {
    sentMessages.add(text);
  }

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

  @override
  void clearError() {
    state = FeatherConnectionState(
      phase: state.phase == ConnectionPhase.error ? ConnectionPhase.disconnected : state.phase,
      host: state.host,
      client: state.client,
    );
  }

  @override
  Future<void> reconnect() async {}
}

class _ControlledSessionsController extends SessionsController {
  _ControlledSessionsController(this._initial);

  final SessionsState _initial;
  int clearErrorCalls = 0;

  @override
  SessionsState build() => _initial;

  void emitState(SessionsState next) => state = next;

  @override
  void clearError() {
    clearErrorCalls++;
    state = state.copyWith(clearError: true);
  }
}

class _FixedHostsController extends HostsController {
  _FixedHostsController(this._initial);

  final HostsState _initial;

  @override
  HostsState build() => _initial;

  void setActiveHost(String hostId) {
    state = HostsState(hosts: state.hosts, activeHostId: hostId);
  }
}

class _ControlledSettingsController extends SettingsController {
  _ControlledSettingsController(this._initial);

  final FeatherSettingsState _initial;
  ProviderProfile? lastSavedProfile;
  String? lastSavedApiKey;

  @override
  FeatherSettingsState build() => _initial;

  @override
  Future<void> saveCustomProvider({
    required ProviderProfile profile,
    String? apiKey,
  }) async {
    lastSavedProfile = profile;
    lastSavedApiKey = apiKey;
    final next = [
      for (final existing in state.customProviders)
        if (existing.route != profile.route) existing,
      profile,
    ];
    state = state.copyWith(customProviders: next);
  }
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    required this.name,
    required this.bytes,
  });

  @override
  final String name;
  final Uint8List bytes;

  @override
  Uri get uri => Uri.file('/tmp/$name');

  @override
  Never get xFile => throw UnimplementedError('xFile is unused');

  @override
  int? lengthSync() => bytes.length;

  @override
  Future<int?> length() async => bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream<Uint8List>.value(bytes);
}

final class _FakeFilePickerPlatform extends FilePickerPlatform {
  _FakeFilePickerPlatform({required this.nextFiles});

  final List<PlatformFile> nextFiles;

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
  }) async => nextFiles;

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
  }) async => nextFiles.isEmpty ? null : nextFiles.first;
}

void _configureSmallScreen(WidgetTester tester, {double keyboardInset = 0}) {
  tester.view.physicalSize = const Size(320, 568);
  tester.view.devicePixelRatio = 1.0;
  if (keyboardInset > 0) {
    tester.view.viewInsets = FakeViewPadding(bottom: keyboardInset);
  }
  addTearDown(tester.view.reset);
}

Widget _constrainedMaterialApp({
  required Widget home,
  double keyboardInset = 0,
}) {
  return MaterialApp(
    theme: FeatherTheme.dark(),
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(
          textScaler: const TextScaler.linear(1.3),
          viewInsets: EdgeInsets.only(bottom: keyboardInset),
        ),
        child: child ?? const SizedBox.shrink(),
      );
    },
    home: home,
  );
}

DshClient _createConnectedClient() {
  final client = DshClient.withCarrier(
    _DummyCarrier(),
    muxOptions: const MuxOptions(
      readyTimeout: Duration(seconds: 2),
      autoReconnect: false,
    ),
  );
  addTearDown(client.close);
  return client;
}

ModelCatalog _sampleDeepThinkCatalog() {
  const deepSeekChat = ModelInfo(
    provider: 'deepseek-official',
    id: 'deepseek-chat',
    name: 'DeepSeek V3.2 Chat Ultra Long Display Label',
    description: 'General purpose model',
    efforts: [
      ReasoningEffort('off', 'Off', null),
      ReasoningEffort('high', 'High', null),
    ],
    defaultEffort: 'off',
  );
  const deepSeekReasoner = ModelInfo(
    provider: 'deepseek-official',
    id: 'deepseek-reasoner',
    name: 'DeepSeek Reasoner R1',
    description: 'Deep reasoning model',
    efforts: [
      ReasoningEffort('low', 'Low', null),
      ReasoningEffort('high', 'High', null),
    ],
    defaultEffort: 'high',
  );
  const customModel = ModelInfo(
    provider: 'openrouter',
    id: 'anthropic/claude-sonnet-4-thinking',
    name: 'Claude Sonnet 4',
    description: 'OpenRouter hosted model',
  );
  return const ModelCatalog(
    defaultSelection: ModelSelection(
      provider: 'deepseek-official',
      model: 'deepseek-chat',
      reasoningEffort: 'off',
    ),
    routableProviders: ['deepseek-official', 'openrouter'],
    groups: [
      ProviderGroup('deepseek-official', 'DeepSeek', [deepSeekChat, deepSeekReasoner]),
      ProviderGroup('openrouter', 'OpenRouter', [customModel]),
    ],
    failures: [],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ===========================================================================
  // 1. Small-Screen (320x568), Soft-Keyboard (300px), 1.3x Scale, Dark Mode
  //    Zero-Overflow & Accessibility Matrix
  // ===========================================================================

  group('Small-screen (320x568), keyboard, 1.3x text scale & dark-mode matrix', () {
    testWidgets('FeatherApp renders cleanly with zero overflow under 320x568, 1.3x scale, dark mode & keyboard', (
      tester,
    ) async {
      _configureSmallScreen(tester, keyboardInset: 300);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      SharedPreferences.setMockInitialValues(const {'feather.theme_mode.v1': 'dark'});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge();
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
          child: const FeatherApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ChatPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ComposerBar with DeepThink, long model name, and SlashCommandPalette has zero overflow', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final client = _createConnectedClient();
      final catalog = _sampleDeepThinkCatalog();
      final chat = _ControlledChatController(
        ChatViewState(
          sessionId: 'sess-narrow',
          catalog: catalog,
          currentProvider: 'deepseek-official',
          currentModel: 'deepseek-chat',
          currentReasoningEffort: 'off',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            chatProvider.overrideWith(() => chat),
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
          child: _constrainedMaterialApp(
            keyboardInset: 300,
            home: Scaffold(
              body: Column(
                children: [
                  const Spacer(),
                  ComposerBar(onOpenSettings: () {}),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('DeepThink'), findsOneWidget);
      expect(find.byTooltip('Send message'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Open SlashCommandPalette while keyboard inset is active.
      await tester.enterText(find.byType(TextField), '/');
      await tester.pumpAndSettle();

      expect(find.byType(SlashCommandPalette), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ToolCard with 50-char MCP tool name renders without overflow at 320px & 1.3x scale', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      const longMcpName = 'mcp__github_enterprise__create_pull_request_review_comment';
      expect(longMcpName.length, greaterThanOrEqualTo(50));

      const item = ToolChatItem(
        callId: 'mcp-1',
        name: longMcpName,
        arguments: '{"path":"feather/lib/ui/chat/tool_card.dart","line":227}',
        status: ToolStatus.succeeded,
        resultParts: [TextPart('Comment posted cleanly.')],
      );

      await tester.pumpWidget(
        _constrainedMaterialApp(
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(12),
              child: ToolCard(item: item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(longMcpName), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text(longMcpName));
      await tester.pumpAndSettle();
      expect(find.textContaining('Comment posted cleanly.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CodeFullscreenSheet supports Copied state & Wrap toggle with zero overflow at 320px & 1.3x', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      FeatherSyntaxCache.clear();
      addTearDown(FeatherSyntaxCache.clear);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      const sampleCode =
          'final veryLongIdentifierLine = "abcdefghijklmnopqrstuvwxyz0123456789_very_long_code_line";\n'
          'print(veryLongIdentifierLine);\n';

      await tester.pumpWidget(
        _constrainedMaterialApp(
          home: const Scaffold(
            body: CodeFullscreenSheet(language: 'dart', code: sampleCode),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Default is horizontal scroll (softWrap: false).
      final codeTextBefore = tester.widget<Text>(
        find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
      );
      expect(codeTextBefore.softWrap, isFalse);

      // Toggle Wrap ON -> softWrap becomes true with zero overflow.
      await tester.tap(find.byTooltip('Enable line wrap'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Disable line wrap'), findsOneWidget);
      final codeTextAfter = tester.widget<Text>(
        find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
      );
      expect(codeTextAfter.softWrap, isTrue);

      // Trigger Copied state at 320px + 1.3x scale and verify zero overflow.
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(milliseconds: 1500));
    });

    testWidgets('ApprovalBanner renders 1 of 3 queue badge with zero overflow at 320px & 1.3x scale', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      const req = ApprovalRequest(
        eventId: 'ev-1',
        sessionId: 'sess-1',
        toolName: 'mcp__workspace__execute_shell_command_tool',
        reason: 'Execute build verification script in workspace directory',
      );

      await tester.pumpWidget(
        _constrainedMaterialApp(
          home: Scaffold(
            body: ApprovalBanner(
              request: req,
              argumentsPreview: '{"command":"flutter test --reporter expanded"}',
              queueIndex: 1,
              queueTotal: 3,
              onRespond: (_, _) async {},
              onAllowAlways: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 of 3'), findsOneWidget);
      expect(find.text('Deny'), findsOneWidget);
      expect(find.text('Allow Once'), findsOneWidget);
      expect(find.text('Allow Always'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('QuestionBanner & ChatPage overlays never overflow with keyboard inset (300px) at 320x568', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge();
      addTearDown(bridge.dispose);

      const q1 = UserQuestionRequest(
        eventId: 'q-1',
        sessionId: 'sess-q',
        questions: [
          UserQuestion(
            id: 'q1',
            header: 'Deployment Target',
            question: 'Which environment should this release target?',
            options: [
              QuestionOption('Staging', 'Verify on staging first'),
              QuestionOption('Production', 'Roll out directly'),
            ],
          ),
        ],
      );
      const q2 = UserQuestionRequest(
        eventId: 'q-2',
        sessionId: 'sess-q',
        questions: [UserQuestion(id: 'q2', question: 'Run smoke tests?')],
      );

      final chat = _ControlledChatController(
        const ChatViewState(
          sessionId: 'sess-q',
          title: 'Release Session With Very Long Title',
          lastUsage: TokenUsage(inputTokens: 12400, outputTokens: 3200),
          todos: [
            TodoItem('Run unit tests', 'completed'),
            TodoItem('Verify narrow viewport layouts', 'in_progress'),
          ],
          pendingQuestions: [q1, q2],
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
            chatProvider.overrideWith(() => chat),
          ],
          child: _constrainedMaterialApp(
            keyboardInset: 300,
            home: const ChatPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(QuestionBanner), findsOneWidget);
      expect(find.text('1 of 2'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Expanding ChatTasksSection while keyboard & QuestionBanner are visible must not overflow.
      await tester.tap(find.textContaining('Tasks · 1/2'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('PromptTemplatesSheet creation form with keyboard inset & Reset confirmation has zero overflow', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: _constrainedMaterialApp(
            keyboardInset: 300,
            home: const Scaffold(body: PromptTemplatesSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Open template creation form while 300px soft keyboard is active.
      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();
      expect(find.text('Save Template'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Save a custom template, then verify Reset defaults prompts for confirmation.
      await tester.enterText(find.byType(TextField).at(0), 'Audit Check');
      await tester.enterText(find.byType(TextField).at(1), 'Audit the diff carefully.');
      await tester.ensureVisible(find.text('Save Template'));
      await tester.tap(find.text('Save Template'));
      await tester.pumpAndSettle();
      expect(find.text('Audit Check'), findsOneWidget);

      await tester.ensureVisible(find.text('Reset defaults'));
      await tester.tap(find.text('Reset defaults'));
      await tester.pumpAndSettle();
      expect(find.text('Reset prompt templates'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Cancel preserves the custom template.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Audit Check'), findsOneWidget);
    });

    testWidgets('ModelPickerSheet supports search filtering and scrollable empty state at 320px & 1.3x', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final client = _createConnectedClient();
      final chat = _ControlledChatController(
        ChatViewState(
          sessionId: 'sess-m',
          catalog: _sampleDeepThinkCatalog(),
          currentProvider: 'deepseek-official',
          currentModel: 'deepseek-chat',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            chatProvider.overrideWith(() => chat),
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
          child: _constrainedMaterialApp(
            home: Scaffold(body: ModelPickerSheet(onOpenSettings: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Filter to Claude Sonnet 4.
      await tester.enterText(find.byType(TextField), 'sonnet');
      await tester.pumpAndSettle();
      expect(find.text('Claude Sonnet 4'), findsOneWidget);
      expect(find.text('DeepSeek Reasoner R1'), findsNothing);
      expect(tester.takeException(), isNull);

      // Non-matching query displays empty filter state with Clear filter CTA.
      await tester.enterText(find.byType(TextField), 'nonexistent-model-xyz');
      await tester.pumpAndSettle();
      expect(find.textContaining('No models matching'), findsOneWidget);
      await tester.tap(find.text('Clear filter'));
      await tester.pumpAndSettle();
      expect(find.text('DeepSeek Reasoner R1'), findsOneWidget);

      // Empty catalog renders inside scrollable container with zero overflow even with keyboard inset.
      chat.emitState(const ChatViewState(sessionId: 'sess-m'));
      await tester.pumpAndSettle();
      expect(find.text('No models available'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CustomProviderSheet supports create, edit existing, and 60-char model chips at 320px & 1.3x', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      const longModelId = 'organization-namespace/ultra-long-reasoning-model-identifier-v25-preview';
      expect(longModelId.length, greaterThanOrEqualTo(60));

      const existing = ProviderProfile(
        route: 'my-gateway',
        displayName: 'My Gateway',
        api: 'openai-completions',
        baseUrl: 'https://gateway.example.invalid/v1',
        apiKeyEnv: 'MY_GATEWAY_API_KEY',
        models: [ProviderModelSpec(id: longModelId)],
      );

      final settings = _ControlledSettingsController(
        const FeatherSettingsState(customProviders: [existing]),
      );

      // Create mode renders cleanly at 320px & 1.3x scale.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            settingsProvider.overrideWith(() => settings),
          ],
          child: _constrainedMaterialApp(
            home: const Scaffold(body: CustomProviderSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Add Custom Provider'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Edit mode pre-fills fields, constrains 60-char model chip, and preserves apiKeyEnv.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            settingsProvider.overrideWith(() => settings),
          ],
          child: _constrainedMaterialApp(
            home: const Scaffold(body: CustomProviderSheet(existing: existing)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Edit Custom Provider'), findsOneWidget);
      expect(find.text(longModelId), findsOneWidget);
      expect(find.byTooltip('Remove $longModelId'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Saving without re-entering API key preserves existing apiKeyEnv reference.
      await tester.ensureVisible(find.text('Save Changes'));
      await tester.tap(find.text('Save Changes'));
      await tester.pumpAndSettle();
      expect(settings.lastSavedProfile, isNotNull);
      expect(settings.lastSavedProfile!.route, 'my-gateway');
      expect(settings.lastSavedProfile!.apiKeyEnv, 'MY_GATEWAY_API_KEY');
      expect(settings.lastSavedApiKey, isNull);
    });

    testWidgets(
      'HostEditorSheet validates Direct HTTP token, shows Remote Launch Token toggle in SSH PEM mode, and cancels test on tab switch',
      (tester) async {
        _configureSmallScreen(tester);
        SharedPreferences.setMockInitialValues(const {});
        final prefs = await SharedPreferences.getInstance();

        HostProfile? testedProfile;
        HostTestCancelToken? activeCancelToken;
        final testStarted = Completer<void>();
        final testResultCompleter = Completer<HostTestResult>();

        Future<HostTestResult> fakeHostTester(
          HostProfile host, {
          HostTestCancelToken? cancelToken,
          SharedPreferences? prefs,
        }) {
          testedProfile = host;
          activeCancelToken = cancelToken;
          if (!testStarted.isCompleted) testStarted.complete();
          cancelToken?.onCancel(() {
            if (!testResultCompleter.isCompleted) {
              testResultCompleter.complete(
                const HostTestResult(
                  ok: false,
                  latency: Duration.zero,
                  summary: 'Connection test cancelled',
                ),
              );
            }
          });
          return testResultCompleter.future;
        }

        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: _constrainedMaterialApp(
              home: Scaffold(
                body: HostEditorSheet(prefs: prefs, hostTester: fakeHostTester),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Direct HTTP without token shows validation error.
        await tester.enterText(
          find.widgetWithText(TextField, 'Server or Launch URL'),
          'http://127.0.0.1:3080',
        );
        await tester.ensureVisible(find.text('Save'));
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Enter a launch token'), findsOneWidget);

        // URL with embedded token starts a connection test; switching tab cancels it cleanly.
        await tester.enterText(
          find.widgetWithText(TextField, 'Server or Launch URL'),
          'http://127.0.0.1:3080/?token=demo-launch-token',
        );
        await tester.ensureVisible(find.text('Test Connection'));
        await tester.tap(find.text('Test Connection'));
        await tester.pump();
        expect(testStarted.isCompleted, isTrue);
        expect(testedProfile?.token, 'demo-launch-token');
        expect(activeCancelToken, isNotNull);
        expect(activeCancelToken!.isCancelled, isFalse);
        expect(find.text('Testing...'), findsOneWidget);

        // Switch to SSH Tunnel tab -> cancels in-flight Direct HTTP test immediately.
        await tester.ensureVisible(find.text('SSH Tunnel'));
        await tester.tap(find.text('SSH Tunnel'));
        await tester.pumpAndSettle();
        expect(activeCancelToken!.isCancelled, isTrue);
        expect(find.text('Testing...'), findsNothing);
        expect(find.text('Test Connection'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Switch to Private Key (PEM) mode -> Remote Launch Token still has dedicated visibility toggle.
        await tester.ensureVisible(find.text('Private Key (PEM)'));
        await tester.tap(find.text('Private Key (PEM)'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final showTokenToggle = find.byTooltip('Show remote launch token');
        expect(showTokenToggle, findsOneWidget);
        await tester.ensureVisible(showTokenToggle);
        await tester.tap(showTokenToggle);
        await tester.pump();
        expect(find.byTooltip('Hide remote launch token'), findsOneWidget);
      },
    );

    testWidgets('EngineHostControlSheet displays local busy/error and remote connecting/error states at 320px', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeRuntimeBridge(
        initialStatus: const RuntimeStatus(
          phase: RuntimePhase.starting,
          runtimeVersion: 'r16-test',
        ),
      );
      addTearDown(bridge.dispose);

      // 1. Local host starting + error message.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
            initialRuntimeStatusProvider.overrideWithValue(
              const RuntimeStatus(
                phase: RuntimePhase.starting,
                runtimeVersion: 'r16-test',
                errorMessage: 'Previous launch exited with code 1',
              ),
            ),
          ],
          child: _constrainedMaterialApp(
            home: Scaffold(
              body: EngineHostControlSheet(
                onOpenSettings: () {},
                onAddHost: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Starting...'), findsOneWidget);
      expect(find.text('Previous launch exited with code 1'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. Remote host connecting disables Connect button and displays connection error.
      const remoteHost = HostProfile(
        id: 'remote-1',
        name: 'Lab Server',
        kind: HostKind.directHttp,
        url: 'https://lab.example.invalid:3080',
        token: 'tok-lab',
      );
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('remote-host-sheet'),
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
            hostsProvider.overrideWith(
              () => _FixedHostsController(
                const HostsState(
                  hosts: [HostProfile.local, remoteHost],
                  activeHostId: 'remote-1',
                ),
              ),
            ),
            connectionProvider.overrideWith(
              () => _FixedConnectionController(
                const FeatherConnectionState(
                  phase: ConnectionPhase.connecting,
                  host: remoteHost,
                  errorMessage: 'Reconnecting after timeout...',
                ),
              ),
            ),
          ],
          child: _constrainedMaterialApp(
            home: Scaffold(
              body: EngineHostControlSheet(
                onOpenSettings: () {},
                onAddHost: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Reconnecting after timeout...'), findsOneWidget);
      final connectBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Connecting...'),
      );
      expect(connectBtn.onPressed, isNull);
      expect(find.widgetWithText(OutlinedButton, 'Cancel'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('EngineLogsSheet supports immediate loading, inline Copied, Refresh, and real error display', (
      tester,
    ) async {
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

      var attempt = 0;
      final firstLoadGate = Completer<List<String>>();
      final bridge = _FakeRuntimeBridge(
        onGetLogs: () async {
          attempt++;
          if (attempt == 1) return firstLoadGate.future;
          if (attempt == 2) throw StateError('Native log file unreadable');
          return const ['[boot] dsh web ready on :3080'];
        },
      );
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            runtimeBridgeProvider.overrideWithValue(bridge),
            initialRuntimeStatusProvider.overrideWithValue(RuntimeStatus.initial()),
          ],
          child: _constrainedMaterialApp(
            home: const Scaffold(body: EngineLogsSheet()),
          ),
        ),
      );
      await tester.pump();

      // Immediate loading state while bridge future is pending.
      expect(find.text('Loading logs...'), findsOneWidget);
      expect(tester.takeException(), isNull);

      firstLoadGate.complete(const ['[boot] line 1', '[boot] line 2']);
      await tester.pumpAndSettle();
      expect(find.textContaining('[boot] line 1'), findsOneWidget);

      // Inline Copy -> Copied without hidden SnackBar.
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      expect(copiedText, '[boot] line 1\n[boot] line 2');
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 1500));

      // Refresh triggers fetchLogsStrict error path and shows real error UI + Retry.
      await tester.tap(find.byTooltip('Refresh logs'));
      await tester.pumpAndSettle();
      expect(find.text('Failed to load engine logs'), findsOneWidget);
      expect(find.textContaining('Native log file unreadable'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Retry recovers cleanly.
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.textContaining('dsh web ready'), findsOneWidget);
      expect(bridge.getLogsCalls, 3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('DiagnosticsPage confirms Clear All SSH hosts and dismisses lastActionMessage banner at 320px', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues({
        FeatherSshKnownHosts.prefsKey: jsonEncode({
          'node-a.internal:22': 'ssh-ed25519 SHA256:TESTFINGERPRINTA',
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final diagBridge = _FakeDiagnosticsBridge(
        payload: {
          'nativeExtractorAvailable': true,
          'launchMethod': 'direct',
          'runtimeVersion': 'r16-v25',
          'v8HeapCapMb': 512,
          'rootfsBytes': 420 * 1024 * 1024,
          'compileCacheBytes': 2 * 1024 * 1024,
          'compileCacheFiles': 12,
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            diagnosticsBridgeProvider.overrideWithValue(diagBridge),
          ],
          child: _constrainedMaterialApp(home: const DiagnosticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Scroll to SSH Known-Hosts and verify Clear All opens a confirmation dialog.
      final scroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(find.text('Clear All'), 120, scrollable: scroll);
      await tester.ensureVisible(find.text('Clear All'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear All'));
      await tester.pumpAndSettle();

      expect(find.text('Clear all SSH host keys'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Cancelling preserves pinned host.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('node-a.internal:22'), findsOneWidget);

      // Confirming clears pinned hosts and shows dismissible lastActionMessage banner.
      await tester.tap(find.text('Clear All'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(AlertDialog), matching: find.text('Clear All')),
      );
      await tester.pumpAndSettle();
      expect(find.text('node-a.internal:22'), findsNothing);

      await tester.scrollUntilVisible(find.byTooltip('Dismiss message'), -150, scrollable: scroll);
      await tester.ensureVisible(find.byTooltip('Dismiss message'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cleared all pinned SSH host keys'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss message'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cleared all pinned SSH host keys'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'SessionsDrawer shows dismissible error, syncs search on reset, disables disconnected actions & ChatCachedPreviewBanner offline text',
      (tester) async {
        _configureSmallScreen(tester);
        SharedPreferences.setMockInitialValues(const {});
        final prefs = await SharedPreferences.getInstance();
        final session = SessionSummary(
          sessionId: 's-1',
          updatedAt: DateTime.now(),
          running: false,
          blank: false,
          agentAvailable: true,
          projections: const SessionProjections(0, {'title': 'Architecture Review'}),
        );
        final sessionsCtrl = _ControlledSessionsController(
          SessionsState(
            sessions: [session],
            error: 'Could not refresh session list',
            searchQuery: 'arch',
          ),
        );
        final chatCtrl = _ControlledChatController(
          const ChatViewState(isCachedPreview: true),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              sessionsProvider.overrideWith(() => sessionsCtrl),
              chatProvider.overrideWith(() => chatCtrl),
              connectionProvider.overrideWith(
                () => _FixedConnectionController(
                  const FeatherConnectionState(
                    phase: ConnectionPhase.disconnected,
                    host: HostProfile.local,
                  ),
                ),
              ),
            ],
            child: _constrainedMaterialApp(
              home: Scaffold(
                body: Column(
                  children: [
                    const ChatCachedPreviewBanner(),
                    Expanded(
                      child: SessionsDrawer(
                        onOpenSettings: () {},
                        onAddHost: () async {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // ChatCachedPreviewBanner shows offline message without infinite spinner.
        expect(find.text('Showing cached preview (offline)'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);

        // SessionsDrawer error banner dismisses via clearError().
        expect(find.text('Could not refresh session list'), findsOneWidget);
        await tester.tap(find.byTooltip('Dismiss error'));
        await tester.pumpAndSettle();
        expect(sessionsCtrl.clearErrorCalls, 1);
        expect(find.text('Could not refresh session list'), findsNothing);

        // Search controller stays synced when host switch resets searchQuery to ''.
        expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'arch');
        sessionsCtrl.emitState(SessionsState(sessions: [session], searchQuery: ''));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '');

        // Disconnected menu disables Rename & Delete.
        await tester.tap(find.byTooltip('Chat options'));
        await tester.pumpAndSettle();
        final renameTile = tester.widget<ListTile>(find.widgetWithText(ListTile, 'Rename'));
        final deleteTile = tester.widget<ListTile>(find.widgetWithText(ListTile, 'Delete'));
        expect(renameTile.enabled, isFalse);
        expect(deleteTile.enabled, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('SlashCommandPalette handles 60-char skill commands without overflow at 320px & keyboard inset', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      const longSkill = SkillInfo(
        name: 'enterprise-automated-security-compliance-and-diff-audit-skill',
        description: 'Runs full compliance and regression verification across repository targets',
      );
      expect(longSkill.name.length, greaterThanOrEqualTo(60));

      await tester.pumpWidget(
        _constrainedMaterialApp(
          keyboardInset: 300,
          home: Scaffold(
            body: SlashCommandPalette(
              query: '/enterprise',
              skills: const [longSkill],
              loadingSkills: false,
              onSelect: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('/${longSkill.name}'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // ===========================================================================
  // 2. Confirmed Bug Regression Tests
  // ===========================================================================

  group('v2.5.0 UI Regression Tests', () {
    testWidgets('FeatherSyntaxCache isolates fullscreen 21px zoom from inline 12.5px code blocks', (tester) async {
      FeatherSyntaxCache.clear();
      addTearDown(FeatherSyntaxCache.clear);

      const snippet = 'int square(int n) => n * n;';
      final style21 = FeatherStyle.mono(fontSize: 21.0, color: Colors.black);
      final style125 = FeatherStyle.mono(fontSize: 12.5, color: Colors.black);

      // Cache-level isolation: populating with 21px first must NOT pollute 12.5px lookup.
      final zoomedFirst = FeatherSyntaxCache.highlightWithStyle(
        lang: 'dart',
        brightness: Brightness.light,
        code: snippet,
        baseStyle: style21,
      );
      expect(zoomedFirst.style?.fontSize, 21.0);

      final inlineAfter = FeatherSyntaxCache.highlight(
        lang: 'dart',
        brightness: Brightness.light,
        code: snippet,
        baseStyle: style125,
      );
      expect(inlineAfter.style?.fontSize, 12.5);
      expect(identical(inlineAfter.children, zoomedFirst.children), isTrue);

      // End-to-end widget verification: open CodeFullscreenSheet, zoom to 21px, close,
      // then verify inline FeatherMarkdownView still renders at 12.5px.
      FeatherSyntaxCache.clear();
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(text: '```dart\n$snippet\n```'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Expand code'));
      await tester.pumpAndSettle();
      expect(find.byType(CodeFullscreenSheet), findsOneWidget);

      // 13 -> 15 -> 17 -> 19 -> 21px.
      for (var i = 0; i < 4; i++) {
        await tester.tap(find.text('A+'));
        await tester.pump();
      }
      expect(find.text('21px'), findsOneWidget);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();

      // Mount a fresh FeatherMarkdownView with the exact same code -> must stay 12.5px.
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: FeatherMarkdownView(
                key: ValueKey('fresh-inline'),
                text: '```dart\n$snippet\n```',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final richCodeWidgets = tester
          .widgetList<Text>(find.byWidgetPredicate((w) => w is Text && w.textSpan != null))
          .where((t) => t.textSpan!.toPlainText().contains('square'))
          .toList();
      expect(richCodeWidgets, isNotEmpty);
      expect(richCodeWidgets.first.textSpan!.style?.fontSize, 12.5);
    });

    testWidgets('ToolCard displays and copies BOTH resultText and failureText when both are non-empty', (
      tester,
    ) async {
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

      const item = ToolChatItem(
        callId: 'c-both',
        name: 'bash',
        arguments: '{"command":"pytest"}',
        status: ToolStatus.failed,
        resultParts: [TextPart('2 passed, 1 failed in test_auth.py')],
        failure: ToolFailure('CommandFailed', 'exit_1', 'Process exited with status 1'),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: const Scaffold(body: ToolCard(item: item)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('bash'));
      await tester.pumpAndSettle();

      expect(find.text('Output'), findsOneWidget);
      expect(find.text('Error'), findsOneWidget);
      expect(find.textContaining('2 passed, 1 failed'), findsOneWidget);
      expect(find.textContaining('CommandFailed: Process exited with status 1'), findsOneWidget);

      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copiedText, contains('# result'));
      expect(copiedText, contains('2 passed, 1 failed'));
      expect(copiedText, contains('# error'));
      expect(copiedText, contains('CommandFailed: Process exited with status 1'));

      await tester.pump(const Duration(milliseconds: 1500));
    });

    testWidgets('ThinkingBlock Copy copies reasoning and PageStorage preserves expanded state across remount', (
      tester,
    ) async {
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

      final bucket = PageStorageBucket();
      const reasoningText = 'Step 1: inspect sliver transitions.\nStep 2: persist preference in PageStorage.';

      // Mount in "live tail" position; user expands reasoning and copies it.
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.dark(),
          home: Scaffold(
            body: PageStorage(
              bucket: bucket,
              child: const ThinkingBlock(
                key: ValueKey('live-tail-instance'),
                storageKey: ValueKey<String>('thinking:m1.1'),
                reasoning: reasoningText,
                streaming: false,
                hasAnswerText: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsNothing);

      // Copy button copies reasoning text cleanly.
      await tester.tap(find.byTooltip('Copy reasoning'));
      await tester.pump();
      expect(copiedText, reasoningText);
      expect(find.text('Copied'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1500));

      // User expands block.
      await tester.tap(find.text('Thought process'));
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsOneWidget);

      // Remount with a BRAND NEW widget Key (simulating _LiveTailSliver -> _SettledItemsSliver move)
      // sharing the same PageStorageBucket & storageKey -> remains expanded!
      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.dark(),
          home: Scaffold(
            body: PageStorage(
              bucket: bucket,
              child: const ThinkingBlock(
                key: ValueKey('settled-sliver-instance'),
                storageKey: ValueKey<String>('thinking:m1.1'),
                reasoning: reasoningText,
                streaming: false,
                hasAnswerText: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsOneWidget);
      expect(find.textContaining('Step 1: inspect sliver transitions.'), findsOneWidget);
    });

    testWidgets('ChatErrorBanner dismisses error via dismissError() and opens tap-to-inspect dialog', (
      tester,
    ) async {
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

      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      const fullError =
          'RPC timeout while streaming completion from remote host: upstream gateway returned 504 after 30000ms';
      final chat = _ControlledChatController(
        const ChatViewState(
          error: fullError,
          lastFailedPrompt: 'Retry me',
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
          child: MaterialApp(
            theme: FeatherTheme.dark(),
            home: const Scaffold(body: ChatErrorBanner()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap error text to open full Error Details dialog and copy it.
      await tester.tap(find.text(fullError));
      await tester.pumpAndSettle();
      expect(find.text('Error Details'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copiedText, fullError);
      expect(find.text('Copied'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // Retry calls unified retryLastFailedPrompt().
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(chat.retryLastFailedPromptCalls, 1);

      // Tap dismiss X -> invokes dismissError() and hides banner.
      await tester.tap(find.byTooltip('Dismiss error'));
      await tester.pumpAndSettle();
      expect(chat.dismissErrorCalls, 1);
      expect(find.text(fullError), findsNothing);
    });

    testWidgets('ComposerBar renders fallback icon on corrupt Image.memory attachment without throwing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final client = _createConnectedClient();

      final previousPicker = FilePickerPlatform.instance;
      final fakePicker = _FakeFilePickerPlatform(
        nextFiles: [
          _FakePlatformFile(
            name: 'corrupt-photo.heic',
            bytes: Uint8List.fromList(const <int>[0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x01]),
          ),
        ],
      );
      FilePickerPlatform.instance = fakePicker;
      addTearDown(() => FilePickerPlatform.instance = previousPicker);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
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
            theme: FeatherTheme.dark(),
            home: Scaffold(body: ComposerBar(onOpenSettings: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Attach image'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pumpAndSettle();

      expect(find.text('corrupt-photo.heic'), findsOneWidget);
      expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ComposerBar preserves edited text when editAndResend returns false and clears on true', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final client = _createConnectedClient();
      final chat = _ControlledChatController(
        const ChatViewState(sessionId: 'sess-edit'),
        editResult: false,
      );
      final editingItem = UserChatItem(
        seq: 1,
        time: DateTime.utc(2026, 4, 10, 9, 0),
        text: 'Original prompt',
        images: const [],
        files: const [],
      );
      var cancelCalls = 0;

      Widget buildHost(UserChatItem? editing) => ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          chatProvider.overrideWith(() => chat),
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
            body: ComposerBar(
              onOpenSettings: () {},
              editingMessage: editing,
              onCancelEdit: () => cancelCalls++,
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildHost(null));
      await tester.pumpAndSettle();
      await tester.pumpWidget(buildHost(editingItem));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Revised prompt text');
      await tester.pump();

      // Failing editAndResend must NOT wipe text or exit edit mode.
      await tester.tap(find.byTooltip('Save edit'));
      await tester.pumpAndSettle();
      expect(chat.editAndResendCalls, 1);
      expect(chat.lastEditedText, 'Revised prompt text');
      expect(cancelCalls, 0);
      expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'Revised prompt text');

      // Succeeding editAndResend clears text and invokes onCancelEdit.
      chat.editResult = true;
      await tester.tap(find.byTooltip('Save edit'));
      await tester.pumpAndSettle();
      expect(chat.editAndResendCalls, 2);
      expect(cancelCalls, 1);
      expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, isEmpty);
    });

    testWidgets('Hardware keyboard shortcuts: Escape closes ChatSearchBar & slash palette, Ctrl+Enter sends', (
      tester,
    ) async {
      // 1. Escape closes ChatSearchBar.
      var searchClosed = 0;
      final searchController = TextEditingController(text: 'needle');
      final searchFocus = FocusNode();
      addTearDown(() {
        searchController.dispose();
        searchFocus.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: FeatherTheme.light(),
          home: Scaffold(
            body: ChatSearchBar(
              controller: searchController,
              focusNode: searchFocus,
              hasQuery: true,
              matchCount: 1,
              currentMatchIndex: 0,
              onChanged: (_) {},
              onPrevious: () {},
              onNext: () {},
              onClose: () => searchClosed++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      searchFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(searchClosed, 1);

      // 2. ComposerBar: Escape dismisses slash palette, Ctrl+Enter sends message.
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final client = _createConnectedClient();
      final chat = _ControlledChatController(const ChatViewState(sessionId: 'sess-kb'));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            chatProvider.overrideWith(() => chat),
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
            home: Scaffold(body: ComposerBar(onOpenSettings: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), '/mo');
      await tester.pumpAndSettle();
      expect(find.byType(SlashCommandPalette), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SlashCommandPalette), findsNothing);

      await tester.enterText(find.byType(TextField), 'Send via shortcut');
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(chat.sentMessages, ['Send via shortcut']);
    });

    testWidgets('ChatMessageList preserves reading scroll position when older history is prepended', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      List<ChatItem> makeMessages(int startSeq, int count) => List<ChatItem>.unmodifiable([
        for (var i = 0; i < count; i++)
          UserChatItem(
            seq: startSeq + i,
            time: DateTime.utc(2026, 4, 10, 10, i),
            text: 'Message #${startSeq + i}\nLine two of message #${startSeq + i}\nLine three',
            images: const [],
            files: const [],
          ),
      ]);

      final initialItems = makeMessages(21, 15);
      final chat = _ControlledChatController(
        ChatViewState(
          sessionId: 'sess-hist',
          items: initialItems,
          settledItems: initialItems,
          hasMoreHistory: true,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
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
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll to top where 'Load earlier messages' sits.
      final scrollableState = tester.state<ScrollableState>(find.byType(Scrollable).first);
      scrollableState.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(scrollableState.position.pixels, 0.0);

      // Simulate loadingHistory -> prepending 20 older messages.
      chat.emitState(chat.state.copyWith(loadingHistory: true));
      await tester.pump();
      final merged = List<ChatItem>.unmodifiable([...makeMessages(1, 20), ...initialItems]);
      chat.emitState(
        chat.state.copyWith(
          loadingHistory: false,
          hasMoreHistory: false,
          items: merged,
          settledItems: merged,
        ),
      );
      await tester.pumpAndSettle();

      // Scroll offset must advance by the prepended height (neither stuck at 0 nor yanked to maxScrollExtent).
      expect(scrollableState.position.pixels, greaterThan(100.0));
      expect(scrollableState.position.pixels, lessThan(scrollableState.position.maxScrollExtent - 10.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('SlashCommandPalette with maxHeight 48 and modal sheets on short split-screen heights never throw ArgumentError', (
      tester,
    ) async {
      _configureSmallScreen(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      // Compact keyboard height + maxHeight < 56.0 must never throw ArgumentError.
      await tester.pumpWidget(
        _constrainedMaterialApp(
          keyboardInset: 300,
          home: Scaffold(
            body: SlashCommandPalette(
              query: '/',
              skills: const [],
              loadingSkills: true,
              maxHeight: 48.0,
              onSelect: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(SlashCommandPalette), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Short PiP / split-screen height (320x180) must never throw ArgumentError in modal sheets.
      tester.view.physicalSize = const Size(320, 180);
      tester.view.devicePixelRatio = 1.0;

      final sheets = <Widget>[
        const PromptTemplatesSheet(),
        const CustomProviderSheet(),
        HostEditorSheet(prefs: prefs),
        ModelPickerSheet(onOpenSettings: () {}),
      ];
      for (final sheet in sheets) {
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey<Type>(sheet.runtimeType),
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              chatProvider.overrideWith(() => _ControlledChatController(const ChatViewState())),
              connectionProvider.overrideWith(
                () => _FixedConnectionController(
                  const FeatherConnectionState(
                    phase: ConnectionPhase.disconnected,
                    host: HostProfile.local,
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              theme: FeatherTheme.dark(),
              home: Scaffold(body: sheet),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('ChatMessageList search jump on short chat (maxExtent < viewport * 0.75) never throws ArgumentError', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();

      // 20 short items (~55px each = ~1100px) followed by 1 tall item (~3800px) in a 3000px viewport:
      // maxExtent (~1900px) < viewport * 0.75 (2250px), and jumping from bottom to index 18 misses cache on pass 0
      // so pass 1 executes _convergeScrollToMatch's step clamp directly.
      final tallTail = List<String>.generate(162, (i) => 'L$i').join('\n');
      final items = List<ChatItem>.unmodifiable([
        for (var i = 0; i < 20; i++)
          UserChatItem(
            seq: i + 1,
            time: DateTime.utc(2026, 4, 10, 11, i),
            text: 'Match target #$i',
            images: const [],
            files: const [],
          ),
        UserChatItem(
          seq: 21,
          time: DateTime.utc(2026, 4, 10, 11, 30),
          text: tallTail,
          images: const [],
          files: const [],
        ),
      ]);
      final targetItem = items[18];
      final chat = _ControlledChatController(
        ChatViewState(
          sessionId: 'sess-short-search',
          items: items,
          settledItems: items,
        ),
      );

      Widget buildList({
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

      await tester.pumpWidget(buildList());
      await tester.pumpAndSettle();

      // At bottom (scrolled there by initState), maxScrollExtent is exact and strictly < viewport * 0.75.
      final scrollableState = tester.state<ScrollableState>(find.byType(Scrollable).first);
      expect(scrollableState.position.maxScrollExtent, greaterThan(0.0));
      expect(
        scrollableState.position.maxScrollExtent,
        lessThan(scrollableState.position.viewportDimension * 0.75),
      );

      // Jump to an out-of-cache match so pass 1 executes _convergeScrollToMatch step clamp safely.
      await tester.pumpWidget(
        buildList(
          matchKeys: {targetItem.key},
          activeKey: targetItem.key,
          activeIndex: 18,
          nonce: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Match target #18'), findsOneWidget);
    });

    testWidgets('ComposerBar isolates blank-chat drafts per hostId across host switches', (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final client = _createConnectedClient();
      const remoteHost = HostProfile(
        id: 'remote-draft-host',
        name: 'Remote Draft Host',
        kind: HostKind.directHttp,
        url: 'https://remote.example.invalid:3080',
        token: 'tok-draft',
      );
      final hostsCtrl = _FixedHostsController(
        const HostsState(
          hosts: [HostProfile.local, remoteHost],
          activeHostId: HostProfile.localId,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            hostsProvider.overrideWith(() => hostsCtrl),
            chatProvider.overrideWith(() => _ControlledChatController(const ChatViewState())),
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
            home: Scaffold(body: ComposerBar(onOpenSettings: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Type a blank-chat draft on Host A (local).
      await tester.enterText(find.byType(TextField), 'Local host draft');
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'Local host draft');

      final container = ProviderScope.containerOf(tester.element(find.byType(ComposerBar)));
      expect(container.read(draftsProvider.notifier).draftFor(null, hostId: HostProfile.localId), 'Local host draft');
      expect(container.read(draftsProvider.notifier).draftFor(null, hostId: remoteHost.id), isEmpty);

      // Switch to Host B on blank chat (__new__) -> composer must swap to Host B's empty draft without leaking.
      hostsCtrl.setActiveHost(remoteHost.id);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, isEmpty);

      // Type a distinct blank-chat draft on Host B.
      await tester.enterText(find.byType(TextField), 'Remote host draft');
      await tester.pump();
      expect(container.read(draftsProvider.notifier).draftFor(null, hostId: remoteHost.id), 'Remote host draft');
      expect(container.read(draftsProvider.notifier).draftFor(null, hostId: HostProfile.localId), 'Local host draft');

      // Switching back to Host A restores Host A's original blank-chat draft.
      hostsCtrl.setActiveHost(HostProfile.localId);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'Local host draft');
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    });
  });
}
