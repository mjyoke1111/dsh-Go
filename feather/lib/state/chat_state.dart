import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../runtime/engine_hibernate.dart';
import '../runtime/runtime_controller.dart';
import 'connection_state.dart';
import 'sessions_state.dart';

/// Adaptive burst-coalescing delay for live streaming deltas.
///
/// Keeps small chats snappy at 32 ms, steps down to 64 ms at >= 40 items,
/// and throttles long conversations (>= 200 items) to 250 ms.
Duration computeChatCoalesceDelay(int itemCount) {
  if (itemCount >= 200) return const Duration(milliseconds: 250);
  if (itemCount >= 40) return const Duration(milliseconds: 64);
  return const Duration(milliseconds: 32);
}

/// Formats a chat transcript into clean Markdown suitable for sharing or export.
String formatTranscriptMarkdown({
  String? title,
  required List<ChatItem> items,
}) {
  final out = StringBuffer();
  void addSection(String section) {
    if (out.isNotEmpty) out.write('\n\n');
    out.write(section);
  }

  final trimmedTitle = title?.trim();
  if (trimmedTitle != null && trimmedTitle.isNotEmpty) {
    addSection('# $trimmedTitle');
  }

  for (final item in items) {
    switch (item) {
      case UserChatItem():
        final body = item.text.trim();
        final attachmentNames = <String>[
          for (final image in item.images)
            if (image.name != null && image.name!.trim().isNotEmpty) image.name!.trim() else 'image',
          for (final file in item.files)
            if (file.name != null && file.name!.trim().isNotEmpty) file.name!.trim() else 'file',
        ];
        final section = StringBuffer('## User');
        if (body.isNotEmpty) {
          section
            ..write('\n\n')
            ..write(body);
        }
        if (attachmentNames.isNotEmpty) {
          section
            ..write('\n\n_Attachments: ')
            ..write(attachmentNames.join(', '))
            ..write('_');
        }
        addSection(section.toString());

      case AssistantChatItem():
        final reasoning = item.reasoning.trim();
        final text = item.text.trim();
        final section = StringBuffer('## Assistant');
        if (reasoning.isNotEmpty) {
          section
            ..write('\n\n<details>\n<summary>Thought process</summary>\n\n')
            ..write(reasoning)
            ..write('\n</details>');
        }
        if (text.isNotEmpty) {
          section
            ..write('\n\n')
            ..write(text);
        }
        addSection(section.toString());

      case ToolChatItem():
        final toolName = item.name.trim().isEmpty ? 'tool' : item.name.trim();
        addSection('> Tool `$toolName` (${item.status.name})');

      case NoticeChatItem():
        addSection('> Note (${item.kind}): ${item.text.trim()}');
    }
  }

  return out.toString();
}

/// Immutable view state for the active chat screen.
class ChatViewState {
  const ChatViewState({
    this.sessionId,
    this.items = const [],
    this.running = false,
    this.title,
    this.pendingApprovals = const [],
    this.pendingQuestions = const [],
    this.sending = false,
    this.error,
    this.currentProvider,
    this.currentModel,
    this.currentReasoningEffort,
    this.catalog,
    this.loadingHistory = false,
    this.hasMoreHistory = false,
    this.todos = const [],
    this.lastUsage,
    this.lastFailedPrompt,
  });

  final String? sessionId;
  final List<ChatItem> items;
  final bool running;
  final String? title;
  final List<ApprovalRequest> pendingApprovals;
  final List<UserQuestionRequest> pendingQuestions;
  final bool sending;
  final String? error;
  final String? currentProvider;
  final String? currentModel;
  final String? currentReasoningEffort;
  final ModelCatalog? catalog;
  final bool loadingHistory;
  final bool hasMoreHistory;
  final List<TodoItem> todos;
  final TokenUsage? lastUsage;
  final String? lastFailedPrompt;

  ChatViewState copyWith({
    String? sessionId,
    bool clearSessionId = false,
    List<ChatItem>? items,
    bool? running,
    String? title,
    bool clearTitle = false,
    List<ApprovalRequest>? pendingApprovals,
    List<UserQuestionRequest>? pendingQuestions,
    bool? sending,
    String? error,
    bool clearError = false,
    String? currentProvider,
    String? currentModel,
    String? currentReasoningEffort,
    bool clearReasoningEffort = false,
    ModelCatalog? catalog,
    bool clearCatalog = false,
    bool? loadingHistory,
    bool? hasMoreHistory,
    List<TodoItem>? todos,
    TokenUsage? lastUsage,
    bool clearLastUsage = false,
    String? lastFailedPrompt,
    bool clearLastFailedPrompt = false,
  }) {
    return ChatViewState(
      sessionId: clearSessionId ? null : (sessionId ?? this.sessionId),
      items: items ?? this.items,
      running: running ?? this.running,
      title: clearTitle ? null : (title ?? this.title),
      pendingApprovals: pendingApprovals ?? this.pendingApprovals,
      pendingQuestions: pendingQuestions ?? this.pendingQuestions,
      sending: sending ?? this.sending,
      error: clearError ? null : (error ?? this.error),
      currentProvider: currentProvider ?? this.currentProvider,
      currentModel: currentModel ?? this.currentModel,
      currentReasoningEffort: clearReasoningEffort
          ? null
          : (currentReasoningEffort ?? this.currentReasoningEffort),
      catalog: clearCatalog ? null : (catalog ?? this.catalog),
      loadingHistory: loadingHistory ?? this.loadingHistory,
      hasMoreHistory: hasMoreHistory ?? this.hasMoreHistory,
      todos: todos ?? this.todos,
      lastUsage: clearLastUsage ? null : (lastUsage ?? this.lastUsage),
      lastFailedPrompt: clearLastFailedPrompt ? null : (lastFailedPrompt ?? this.lastFailedPrompt),
    );
  }
}

/// Manages the active session's transcript stream, adaptive burst coalescing,
/// approvals/questions, model selection, and history pagination.
class ChatController extends Notifier<ChatViewState> {
  int _connectionGen = 0;
  int _watchGen = 0;
  DshClient? _boundClient;
  bool _isLocalHost = true;
  String? _boundSessionId;
  ChatTranscript? _transcript;
  StreamSubscription<DshEvent>? _watchSub;
  StreamSubscription<HostEvent>? _hostEventSub;
  Timer? _flushTimer;
  bool _lastReportedRunning = false;

  @override
  ChatViewState build() {
    final initialConn = ref.read(connectionProvider);
    final initialClient = initialConn.client;
    final initialIsLocal = initialConn.host.isLocal;
    final initialSessionId = ref.read(activeSessionIdProvider);

    _boundClient = initialClient;
    _isLocalHost = initialIsLocal;
    _boundSessionId = initialSessionId;

    ref.listen<DshClient?>(
      connectionProvider.select((c) => c.client),
      (previous, next) {
        if (identical(previous, next) && identical(next, _boundClient)) return;
        final isLocal = ref.read(connectionProvider).host.isLocal;
        _onConnectionChanged(next, isLocalHost: isLocal);
      },
    );

    ref.listen<bool>(
      connectionProvider.select((c) => c.host.isLocal),
      (_, next) {
        _isLocalHost = next;
      },
    );

    ref.listen<String?>(
      activeSessionIdProvider,
      (previous, next) {
        if (previous == next && next == _boundSessionId) return;
        _onSessionChanged(next);
      },
    );

    ref.onDispose(() {
      _connectionGen++;
      _watchGen++;
      _cleanupWatch();
      _cleanupHostEvents();
    });

    if (initialClient != null) {
      final connGen = ++_connectionGen;
      _subscribeHostEvents(initialClient, connGen);
      Future<void>.microtask(() {
        if (!ref.mounted || connGen != _connectionGen) return;
        unawaited(_loadCatalog(initialClient, connGen));
      });
      if (initialSessionId != null) {
        _startWatch(initialClient, initialSessionId, ++_watchGen);
      }
    }

    return ChatViewState(sessionId: initialSessionId);
  }

  void _onConnectionChanged(DshClient? client, {required bool isLocalHost}) {
    final connGen = ++_connectionGen;
    final previousIsLocal = _isLocalHost;
    _watchGen++;
    _cleanupWatch();
    _cleanupHostEvents();
    _boundClient = client;
    _isLocalHost = isLocalHost;

    if (_lastReportedRunning) {
      _syncRunningActivity(false, isLocalHost: previousIsLocal);
    }

    final sessionId = ref.read(activeSessionIdProvider);
    _boundSessionId = sessionId;

    state = ChatViewState(sessionId: sessionId);

    if (client == null) return;

    _subscribeHostEvents(client, connGen);
    unawaited(_loadCatalog(client, connGen));
    if (sessionId != null) {
      _startWatch(client, sessionId, ++_watchGen);
    }
  }

  void _onSessionChanged(String? sessionId) {
    final previousSessionId = _boundSessionId;
    _boundSessionId = sessionId;
    final watchGen = ++_watchGen;
    _cleanupWatch();

    if (_lastReportedRunning) {
      _syncRunningActivity(false, isLocalHost: _isLocalHost);
    }

    final preservePreSelectedModel = previousSessionId == null && sessionId != null && state.sending;
    final defaultSelection = state.catalog?.defaultSelection;

    state = ChatViewState(
      sessionId: sessionId,
      sending: preservePreSelectedModel,
      catalog: state.catalog,
      currentProvider: preservePreSelectedModel ? state.currentProvider : defaultSelection?.provider,
      currentModel: preservePreSelectedModel ? state.currentModel : defaultSelection?.model,
      currentReasoningEffort: preservePreSelectedModel
          ? state.currentReasoningEffort
          : defaultSelection?.reasoningEffort,
    );

    final client = _boundClient ?? ref.read(connectionProvider).client;
    if (client != null && sessionId != null) {
      _startWatch(client, sessionId, watchGen);
    }
  }

  void _subscribeHostEvents(DshClient client, int connGen) {
    _hostEventSub = client.mux.hostEvents.listen(
      (event) {
        if (!ref.mounted || connGen != _connectionGen) return;
        if (event is CredentialUpdatedEvent ||
            (event is SettingsUpdatedEvent && event.namespace == piAiSettingsNs)) {
          unawaited(_loadCatalog(client, connGen));
        }
      },
      onError: (Object _) {},
    );
  }

  void _startWatch(DshClient client, String sessionId, int watchGen) {
    final transcript = ChatTranscript();
    _transcript = transcript;
    _watchSub = client
        .watch(sessionId, options: const WatchOptions(assistantStream: true))
        .listen(
          (event) {
            if (!ref.mounted || watchGen != _watchGen) return;
            _onWatchEvent(event, transcript, sessionId);
          },
          onError: (Object error, StackTrace _) {
            if (!ref.mounted || watchGen != _watchGen) return;
            _flushTimer?.cancel();
            _flushTimer = null;
            state = state.copyWith(error: _formatError(error));
          },
        );
  }

  void _cleanupWatch() {
    _flushTimer?.cancel();
    _flushTimer = null;
    final watchSub = _watchSub;
    _watchSub = null;
    _transcript = null;
    if (watchSub != null) unawaited(watchSub.cancel());
  }

  void _cleanupHostEvents() {
    final hostSub = _hostEventSub;
    _hostEventSub = null;
    if (hostSub != null) unawaited(hostSub.cancel());
  }

  void _onWatchEvent(
    DshEvent event,
    ChatTranscript transcript,
    String sessionId,
  ) {
    final changed = transcript.apply(event);

    if (event is SessionErrorEvent) {
      _flushTimer?.cancel();
      _flushTimer = null;
      _publishTranscript(transcript, sessionId, error: event.message);
      return;
    }

    if (event is TitleChangedEvent && event.title.isNotEmpty) {
      ref.read(sessionsProvider.notifier).updateLocalTitle(sessionId, event.title);
    }

    ModelSelection? modelUpdate;
    if (event is SessionSnapshotEvent) {
      modelUpdate = transcript.projections.nextModel;
    } else if (event is ModelSelectedEvent) {
      modelUpdate = event.selection;
    }

    final isCoalesceableDelta =
        event is AssistantChunkEvent && event.chunk is! FinishChunk;

    if (isCoalesceableDelta) {
      if (!changed) return;
      if (_flushTimer == null || !_flushTimer!.isActive) {
        final delay = computeChatCoalesceDelay(state.items.length);
        _flushTimer = Timer(delay, () {
          _flushTimer = null;
          if (!ref.mounted || !identical(_transcript, transcript)) return;
          _publishTranscript(transcript, sessionId, deltaOnly: true);
        });
      }
      return;
    }

    // Non-delta event: flush immediately so approvals, questions, turn boundaries,
    // and durable messages appear without artificial latency.
    _flushTimer?.cancel();
    _flushTimer = null;
    if (changed || modelUpdate != null) {
      _publishTranscript(
        transcript,
        sessionId,
        modelSelection: modelUpdate,
        clearError: event is SessionSnapshotEvent,
      );
    }
  }

  void _publishTranscript(
    ChatTranscript transcript,
    String sessionId, {
    ModelSelection? modelSelection,
    String? error,
    bool clearError = false,
    bool deltaOnly = false,
  }) {
    final running = transcript.running;
    if (running != _lastReportedRunning) {
      _syncRunningActivity(running, isLocalHost: _isLocalHost);
    }

    final items = List<ChatItem>.unmodifiable(transcript.items);

    // Hot path for live streaming text/thinking deltas: reuse unchanged
    // secondary slices by identical reference so Riverpod `.select(...)`
    // subscribers (AppBar, Tasks strip, approvals, questions, usage) skip
    // rebuilds completely and avoid per-tick allocations & scans.
    if (deltaOnly && modelSelection == null && error == null && !clearError) {
      state = state.copyWith(
        sessionId: sessionId,
        items: items,
        running: running,
      );
      return;
    }

    final nextTodosRaw = transcript.todos;
    final todos = _sameTodoList(state.todos, nextTodosRaw)
        ? state.todos
        : (nextTodosRaw == null || nextTodosRaw.isEmpty
              ? const <TodoItem>[]
              : List<TodoItem>.unmodifiable(nextTodosRaw));

    final nextApprovals = _reuseIfSameApprovals(state.pendingApprovals, transcript.pendingApprovals.values);
    final nextQuestions = _reuseIfSameQuestions(state.pendingQuestions, transcript.pendingQuestions.values);
    final lastUsage = _extractLastUsage(items);

    state = state.copyWith(
      sessionId: sessionId,
      items: items,
      running: running,
      title: transcript.title,
      pendingApprovals: nextApprovals,
      pendingQuestions: nextQuestions,
      hasMoreHistory: transcript.hasMoreHistory,
      todos: todos,
      lastUsage: lastUsage,
      clearLastUsage: lastUsage == null,
      currentProvider: modelSelection?.provider ?? state.currentProvider,
      currentModel: modelSelection?.model ?? state.currentModel,
      currentReasoningEffort: modelSelection != null
          ? modelSelection.reasoningEffort
          : state.currentReasoningEffort,
      clearReasoningEffort: modelSelection != null && modelSelection.reasoningEffort == null,
      error: error,
      clearError: clearError,
    );
  }

  static bool _sameTodoList(List<TodoItem> current, List<TodoItem>? incoming) {
    if (incoming == null || incoming.isEmpty) return current.isEmpty;
    if (identical(current, incoming)) return true;
    if (current.length != incoming.length) return false;
    for (var i = 0; i < current.length; i++) {
      final a = current[i];
      final b = incoming[i];
      if (!identical(a, b) && (a.id != b.id || a.status != b.status || a.content != b.content)) {
        return false;
      }
    }
    return true;
  }

  static List<ApprovalRequest> _reuseIfSameApprovals(
    List<ApprovalRequest> current,
    Iterable<ApprovalRequest> incoming,
  ) {
    if (incoming.isEmpty) return current.isEmpty ? current : const <ApprovalRequest>[];
    final next = incoming.toList(growable: false);
    if (current.length == next.length) {
      var same = true;
      for (var i = 0; i < current.length; i++) {
        if (current[i].eventId != next[i].eventId) {
          same = false;
          break;
        }
      }
      if (same) return current;
    }
    return List<ApprovalRequest>.unmodifiable(next);
  }

  static List<UserQuestionRequest> _reuseIfSameQuestions(
    List<UserQuestionRequest> current,
    Iterable<UserQuestionRequest> incoming,
  ) {
    if (incoming.isEmpty) return current.isEmpty ? current : const <UserQuestionRequest>[];
    final next = incoming.toList(growable: false);
    if (current.length == next.length) {
      var same = true;
      for (var i = 0; i < current.length; i++) {
        if (current[i].eventId != next[i].eventId) {
          same = false;
          break;
        }
      }
      if (same) return current;
    }
    return List<UserQuestionRequest>.unmodifiable(next);
  }

  void _syncRunningActivity(bool running, {required bool isLocalHost}) {
    _lastReportedRunning = running;
    if (isLocalHost) {
      unawaited(ref.read(runtimeStatusProvider.notifier).setTurnRunning(running));
    }
    try {
      ref.read(engineHibernatedProvider.notifier).onTurnActivityChanged(running);
    } on Object {
      // Ignore if auto-hibernate provider is not active in isolated tests.
    }
  }

  Future<void> _loadCatalog(DshClient client, int connGen) async {
    try {
      final catalog = await client.listModels();
      if (!ref.mounted || connGen != _connectionGen) return;
      final defaultSelection = catalog.defaultSelection;
      state = state.copyWith(
        catalog: catalog,
        currentProvider: state.currentProvider ?? defaultSelection?.provider,
        currentModel: state.currentModel ?? defaultSelection?.model,
        currentReasoningEffort: state.currentReasoningEffort ?? defaultSelection?.reasoningEffort,
      );
    } on Object {
      // Model catalog load failure is non-fatal; explicit refreshModels surfaces errors.
    }
  }

  Future<void> sendMessage(
    String text, {
    List<PromptImage> images = const [],
    List<({String name, Uint8List bytes})> files = const [],
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty && images.isEmpty && files.isEmpty) return;

    final client = ref.read(connectionProvider).client;
    if (client == null) {
      state = state.copyWith(
        error: 'Not connected to a host.',
        lastFailedPrompt: trimmed.isNotEmpty ? trimmed : null,
        clearLastFailedPrompt: trimmed.isEmpty,
      );
      return;
    }

    final hadSession = (state.sessionId ?? ref.read(activeSessionIdProvider)) != null;
    final pendingProvider = state.currentProvider;
    final pendingModel = state.currentModel;
    final pendingEffort = state.currentReasoningEffort;
    final defaultSelection = state.catalog?.defaultSelection;

    state = state.copyWith(sending: true, clearError: true, clearLastFailedPrompt: true);

    try {
      var sid = state.sessionId ?? ref.read(activeSessionIdProvider);
      if (sid == null) {
        final created = await ref.read(sessionsProvider.notifier).createSession();
        if (!ref.mounted) return;
        if (created == null || created.sessionId.isEmpty) {
          throw StateError('Failed to create a new session.');
        }
        sid = created.sessionId;

        if (!hadSession && pendingProvider != null && pendingModel != null) {
          final matchesDefault =
              defaultSelection != null &&
              defaultSelection.provider == pendingProvider &&
              defaultSelection.model == pendingModel &&
              defaultSelection.reasoningEffort == pendingEffort;
          if (!matchesDefault) {
            try {
              await client.setModel(
                sid,
                provider: pendingProvider,
                model: pendingModel,
                reasoningEffort: pendingEffort,
              );
            } on Object {
              // Keep sending even if applying pre-selected model failed.
            }
          }
        }
      }

      if (trimmed.startsWith('/') && images.isEmpty && files.isEmpty) {
        final result = await client.executeCommand(sid, trimmed);
        if (!ref.mounted) return;
        state = state.copyWith(
          sending: false,
          error: result.success ? null : (result.text ?? 'Command failed: $trimmed'),
          clearError: result.success,
          lastFailedPrompt: result.success ? null : trimmed,
          clearLastFailedPrompt: result.success,
        );
        return;
      }

      final receiptIds = <String>[];
      final workspacePaths = <String>[];
      for (final file in files) {
        if (client.carrier is DshHttpCarrier || client.supportsEndpoint('fileUploads/upload')) {
          final receipt = await client.uploadFile(sid, file.bytes, name: file.name);
          receiptIds.add(receipt.receiptId);
        } else if (client.supportsWorkspaceUpload) {
          final uploaded = await client.uploadWorkspaceFile(sid, file.bytes, name: file.name);
          workspacePaths.add(uploaded.path);
        } else {
          final receipt = await client.uploadFile(sid, file.bytes, name: file.name);
          receiptIds.add(receipt.receiptId);
        }
      }

      var promptText = trimmed.isEmpty ? '' : text;
      if (workspacePaths.isNotEmpty) {
        final listing = workspacePaths.map((p) => '[Attached file: $p]').join('\n');
        promptText = promptText.isEmpty ? listing : '$promptText\n\n$listing';
      }

      await client.prompt(
        sid,
        promptText,
        images: images,
        fileReceiptIds: receiptIds,
      );
      if (!ref.mounted) return;
      state = state.copyWith(sending: false);
    } on Object catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        sending: false,
        error: _formatError(error),
        lastFailedPrompt: trimmed.isNotEmpty ? trimmed : null,
        clearLastFailedPrompt: trimmed.isEmpty,
      );
    }
  }

  Future<void> cancelTurn() async {
    final client = ref.read(connectionProvider).client;
    final sid = state.sessionId ?? ref.read(activeSessionIdProvider);
    if (client == null || sid == null) return;

    try {
      await client.cancel(sid);
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: _formatError(error));
      }
    }
  }

  Future<void> respondApproval(ApprovalRequest req, ApprovalDecision decision) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;

    try {
      await client.respondApproval(req, decision);
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: _formatError(error));
      }
    }
  }

  Future<void> answerQuestion(UserQuestionRequest req, List<QuestionAnswer> answers) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;

    try {
      await client.answerQuestion(req, answers);
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: _formatError(error));
      }
    }
  }

  Future<void> rejectQuestion(UserQuestionRequest req) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;

    try {
      await client.rejectQuestion(req);
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: _formatError(error));
      }
    }
  }

  Future<void> selectModel({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    final previousProvider = state.currentProvider;
    final previousModel = state.currentModel;
    final previousEffort = state.currentReasoningEffort;

    state = state.copyWith(
      currentProvider: provider,
      currentModel: model,
      currentReasoningEffort: reasoningEffort,
      clearReasoningEffort: reasoningEffort == null,
      clearError: true,
    );

    final client = ref.read(connectionProvider).client;
    final sid = state.sessionId ?? ref.read(activeSessionIdProvider);
    if (client == null || sid == null) return;

    try {
      final selected = await client.setModel(
        sid,
        provider: provider,
        model: model,
        reasoningEffort: reasoningEffort,
      );
      if (!ref.mounted) return;
      state = state.copyWith(
        currentProvider: selected.provider,
        currentModel: selected.model,
        currentReasoningEffort: selected.reasoningEffort,
        clearReasoningEffort: selected.reasoningEffort == null,
        clearError: true,
      );
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(
          currentProvider: previousProvider,
          currentModel: previousModel,
          currentReasoningEffort: previousEffort,
          clearReasoningEffort: previousEffort == null,
          error: _formatError(error),
        );
      }
      rethrow;
    }
  }

  Future<void> refreshModels() async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;

    try {
      final catalog = await client.listModels();
      if (!ref.mounted) return;
      final defaultSelection = catalog.defaultSelection;
      state = state.copyWith(
        catalog: catalog,
        currentProvider: state.currentProvider ?? defaultSelection?.provider,
        currentModel: state.currentModel ?? defaultSelection?.model,
        currentReasoningEffort: state.currentReasoningEffort ?? defaultSelection?.reasoningEffort,
        clearError: true,
      );
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: _formatError(error));
      }
      rethrow;
    }
  }

  bool get canToggleDeepThink {
    final activeModel = _activeModelInfo();
    if (activeModel == null) return false;
    if (activeModel.efforts.any((e) => e.id != 'off')) {
      return true;
    }
    return _findPairedDeepThinkModel(activeModel) != null;
  }

  bool get isDeepThinkActive {
    final activeModel = _activeModelInfo();
    if (activeModel != null && activeModel.efforts.isNotEmpty) {
      final effort = state.currentReasoningEffort ?? activeModel.defaultEffort;
      return effort != null && effort.isNotEmpty && effort != 'off';
    }
    final modelId = activeModel?.id ?? state.currentModel ?? state.catalog?.defaultSelection?.model;
    if (modelId != null && modelId.isNotEmpty) {
      return _isReasonerModelId(modelId);
    }
    return false;
  }

  Future<void> toggleDeepThink() async {
    final activeModel = _activeModelInfo();
    if (activeModel == null) return;

    final nonOffEfforts = [
      for (final effort in activeModel.efforts)
        if (effort.id.isNotEmpty && effort.id != 'off') effort,
    ];

    if (nonOffEfforts.isNotEmpty) {
      if (isDeepThinkActive) {
        final hasOff = activeModel.efforts.any((e) => e.id == 'off');
        if (hasOff) {
          await _selectModelSafely(
            provider: activeModel.provider,
            model: activeModel.id,
            reasoningEffort: 'off',
          );
          return;
        }
        final pairedNonReasoner = _findPairedNonReasonerModel(
          activeModel,
          requireCanDisableReasoning: !_isReasonerModelId(activeModel.id),
        );
        if (pairedNonReasoner != null) {
          await _selectModelSafely(
            provider: pairedNonReasoner.provider,
            model: pairedNonReasoner.id,
            reasoningEffort: _defaultOffEffortFor(pairedNonReasoner),
          );
        }
        return;
      }

      final targetEffort = _pickEnableEffort(activeModel, nonOffEfforts);
      await _selectModelSafely(
        provider: activeModel.provider,
        model: activeModel.id,
        reasoningEffort: targetEffort,
      );
      return;
    }

    final paired = _findPairedDeepThinkModel(activeModel);
    if (paired == null) return;

    final switchingToReasoner = _isReasonerModelId(paired.id);
    final pairedEffort = switchingToReasoner ? _defaultOnEffortFor(paired) : _defaultOffEffortFor(paired);
    await _selectModelSafely(
      provider: paired.provider,
      model: paired.id,
      reasoningEffort: pairedEffort,
    );
  }

  String exportMarkdown() => formatTranscriptMarkdown(
    title: state.title,
    items: state.items,
  );

  Future<void> retryLastFailedPrompt() async {
    final prompt = state.lastFailedPrompt?.trim();
    if (prompt == null || prompt.isEmpty) return;
    await sendMessage(prompt);
  }

  Future<void> loadOlderHistory() async {
    if (state.loadingHistory || !state.hasMoreHistory) return;
    final client = ref.read(connectionProvider).client;
    final transcript = _transcript;
    final sid = state.sessionId;
    if (client == null || transcript == null || sid == null) return;

    final oldest = transcript.oldestSeq;
    final through = transcript.cursor;
    if (oldest == null || oldest <= 0 || through < 0) {
      state = state.copyWith(hasMoreHistory: false);
      return;
    }

    state = state.copyWith(loadingHistory: true, clearError: true);
    try {
      final page = await client.history(
        sid,
        throughSeq: through,
        beforeSeq: oldest,
        maxMessages: 200,
        turnWindow: const TurnWindow(50, 2),
      );
      if (!ref.mounted || !identical(_transcript, transcript)) return;
      transcript.prependHistory(page);
      final items = List<ChatItem>.unmodifiable(transcript.items);
      final todos = List<TodoItem>.unmodifiable(transcript.todos ?? const <TodoItem>[]);
      final lastUsage = _extractLastUsage(items);
      state = state.copyWith(
        items: items,
        todos: todos,
        lastUsage: lastUsage,
        clearLastUsage: lastUsage == null,
        hasMoreHistory: transcript.hasMoreHistory,
        loadingHistory: false,
      );
    } on Object catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(loadingHistory: false, error: _formatError(error));
    }
  }

  Future<void> _selectModelSafely({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    try {
      await selectModel(
        provider: provider,
        model: model,
        reasoningEffort: reasoningEffort,
      );
    } on Object {
      // selectModel already rolled back selection and recorded the error in state.
    }
  }

  ModelInfo? _activeModelInfo() {
    final catalog = state.catalog;
    if (catalog == null) return null;

    final providerId = state.currentProvider ?? catalog.defaultSelection?.provider;
    final modelId = state.currentModel ?? catalog.defaultSelection?.model;
    if (modelId == null || modelId.isEmpty) return null;

    if (providerId != null && providerId.isNotEmpty) {
      for (final group in catalog.groups) {
        if (group.id != providerId) continue;
        for (final model in group.models) {
          if (model.id == modelId) return model;
        }
      }
    }
    for (final model in catalog.models) {
      if (model.id == modelId) return model;
    }
    return null;
  }

  List<ModelInfo> _sameProviderSiblings(ModelInfo active) {
    final catalog = state.catalog;
    if (catalog == null) return const [];
    for (final group in catalog.groups) {
      if (group.id == active.provider) {
        return [
          for (final model in group.models)
            if (model.id != active.id) model,
        ];
      }
    }
    return [
      for (final model in catalog.models)
        if (model.provider == active.provider && model.id != active.id) model,
    ];
  }

  ModelInfo? _findPairedDeepThinkModel(ModelInfo active) {
    if (_isReasonerModelId(active.id)) {
      return _findPairedNonReasonerModel(active);
    }
    return _findPairedReasonerModel(active);
  }

  ModelInfo? _findPairedReasonerModel(ModelInfo active) {
    final candidates = [
      for (final model in _sameProviderSiblings(active))
        if (_isReasonerModelId(model.id)) model,
    ];
    if (candidates.isEmpty) return null;

    final stem = _stripModelSuffix(active.id);
    for (final suffix in const ['-reasoner', '-r1', '-thinking']) {
      final target = '$stem$suffix';
      for (final candidate in candidates) {
        if (candidate.id.toLowerCase() == target) return candidate;
      }
    }
    for (final candidate in candidates) {
      final id = candidate.id.toLowerCase();
      if (id.startsWith('$stem-') || id.startsWith('$stem/')) return candidate;
    }
    final slashIdx = active.id.indexOf('/');
    if (slashIdx > 0) {
      final vendorPrefix = active.id.substring(0, slashIdx + 1).toLowerCase();
      for (final candidate in candidates) {
        if (candidate.id.toLowerCase().startsWith(vendorPrefix)) return candidate;
      }
    }
    return candidates.first;
  }

  ModelInfo? _findPairedNonReasonerModel(
    ModelInfo active, {
    bool requireCanDisableReasoning = false,
  }) {
    final allNonReasoners = [
      for (final model in _sameProviderSiblings(active))
        if (!_isReasonerModelId(model.id)) model,
    ];
    if (allNonReasoners.isEmpty) return null;

    final disableable = [
      for (final model in allNonReasoners)
        if (model.efforts.isEmpty || model.efforts.any((e) => e.id == 'off')) model,
    ];
    final candidates = disableable.isNotEmpty
        ? disableable
        : (requireCanDisableReasoning ? const <ModelInfo>[] : allNonReasoners);
    if (candidates.isEmpty) return null;

    final stem = _stripModelSuffix(active.id);
    for (final candidate in candidates) {
      if (candidate.id.toLowerCase() == stem) return candidate;
    }
    final chatTarget = '$stem-chat';
    for (final candidate in candidates) {
      if (candidate.id.toLowerCase() == chatTarget) return candidate;
    }
    for (final candidate in candidates) {
      final id = candidate.id.toLowerCase();
      if (id.startsWith('$stem-') || id.startsWith('$stem/')) return candidate;
    }
    final slashIdx = active.id.indexOf('/');
    if (slashIdx > 0) {
      final vendorPrefix = active.id.substring(0, slashIdx + 1).toLowerCase();
      for (final candidate in candidates) {
        if (candidate.id.toLowerCase().startsWith(vendorPrefix)) return candidate;
      }
    }
    for (final candidate in candidates) {
      if (candidate.id.toLowerCase().contains('chat')) return candidate;
    }
    return candidates.first;
  }

  static bool _isReasonerModelId(String modelId) {
    final lower = modelId.toLowerCase();
    return lower.contains('reasoner') || lower.contains('-r1') || lower.contains('thinking');
  }

  static String _stripModelSuffix(String modelId) {
    var lower = modelId.toLowerCase();
    for (final suffix in const ['-reasoner', '-thinking', '-r1', '-chat']) {
      if (lower.endsWith(suffix) && lower.length > suffix.length) {
        lower = lower.substring(0, lower.length - suffix.length);
        break;
      }
    }
    return lower;
  }

  static String _pickEnableEffort(ModelInfo model, List<ReasoningEffort> nonOffEfforts) {
    if (nonOffEfforts.any((e) => e.id == 'medium')) return 'medium';
    final defaultEffort = model.defaultEffort;
    if (defaultEffort != null && defaultEffort.isNotEmpty && defaultEffort != 'off') {
      return defaultEffort;
    }
    return nonOffEfforts.first.id;
  }

  static String? _defaultOnEffortFor(ModelInfo model) {
    final nonOff = [
      for (final effort in model.efforts)
        if (effort.id.isNotEmpty && effort.id != 'off') effort,
    ];
    if (nonOff.isEmpty) return model.defaultEffort;
    return _pickEnableEffort(model, nonOff);
  }

  static String? _defaultOffEffortFor(ModelInfo model) {
    if (model.efforts.any((e) => e.id == 'off')) return 'off';
    return null;
  }

  static TokenUsage? _extractLastUsage(List<ChatItem> items) {
    for (final item in items.reversed) {
      if (item is AssistantChatItem && item.usage != null) {
        return item.usage;
      }
    }
    return null;
  }

  static String _formatError(Object error) {
    if (error is DshException) return error.message;
    return error.toString();
  }
}

final chatProvider = NotifierProvider<ChatController, ChatViewState>(ChatController.new);
