/// Folds [DshEvent]s from `DshClient.watch` into renderable chat items.
///
/// Feed every event to [ChatTranscript.apply] and render [ChatTranscript.items].
/// Durable events are merged by `seq` (so resync snapshots and older history
/// pages are idempotent); live assistant-stream frames become a streaming
/// draft that is replaced by the durable `assistant/message` when it lands.
library;

import 'dart:collection';

import 'goals_api.dart';
import 'json.dart';
import 'models.dart';
import 'todos_fold.dart';

sealed class ChatItem {
  const ChatItem();

  /// Stable key for list diffing.
  String get key;
}

/// What the person typed (plus images/files).
final class UserChatItem extends ChatItem {
  const UserChatItem({
    required this.seq,
    required this.time,
    required this.text,
    required this.images,
    required this.files,
    this.requestId,
    this.sourceKind = 'user',
  });

  final int seq;
  final DateTime time;
  final String text;
  final List<ImageAttachment> images;
  final List<FileAttachment> files;

  /// Matches the `requestId` returned by `DshClient.prompt` (optimistic echo).
  final String? requestId;
  final String sourceKind;

  @override
  String get key => 'u$seq';
}

/// Assistant text + reasoning of one step (tool calls follow as [ToolChatItem]s).
final class AssistantChatItem extends ChatItem {
  const AssistantChatItem({
    required this.id,
    required this.text,
    required this.reasoning,
    this.seq,
    this.time,
    this.streaming = false,
    this.interrupted = false,
    this.isFinalAnswer = false,
    this.screenLine = false,
    this.usage,
    this.model,
    this.rowKey,
  });

  /// `a<seq>` for durable messages, `d<attemptId>` for live drafts.
  final String id;

  /// `m<turn>.<step>`, shared by a draft and the message it commits to, so the row keeps its widget state.
  final String? rowKey;
  final int? seq;
  final DateTime? time;
  final String text;
  final String reasoning;

  /// Still receiving deltas.
  final bool streaming;

  /// The turn was cancelled mid-stream; [text] is the delivered prefix.
  final bool interrupted;

  /// The committed message contains explicitly marked final-answer text.
  final bool isFinalAnswer;

  /// An already spoken companion screen line committed without another model request.
  final bool screenLine;
  final TokenUsage? usage;
  final String? model;

  @override
  String get key => rowKey ?? id;
}

enum ToolStatus {
  /// Arguments are still streaming from the model.
  streaming,

  /// Dispatched, no result yet.
  running,

  /// An `approval/request` for this call is waiting for an answer.
  awaitingApproval,
  succeeded,
  failed,

  /// The approval was rejected/cancelled/unavailable.
  denied,

  /// The turn ended before a result arrived.
  cancelled,
}

final class ToolChatItem extends ChatItem {
  const ToolChatItem({
    required this.callId,
    required this.name,
    required this.arguments,
    required this.status,
    this.seq,
    this.phoneRunId,
    this.resultParts = const [],
    this.failure,
    this.approvalOutcome,
    this.pendingApproval,
    Object? meta,
  }) : _meta = meta,
       _metaSource = null;

  const ToolChatItem._({
    required this.callId,
    required this.name,
    required this.arguments,
    required this.status,
    this.seq,
    this.phoneRunId,
    this.resultParts = const [],
    this.failure,
    this.approvalOutcome,
    this.pendingApproval,
    ToolResultEvent? metaSource,
  }) : _meta = null,
       _metaSource = metaSource;

  final String callId;
  final String name;

  /// Raw JSON arguments (possibly partial while [status] is streaming).
  final String arguments;
  final ToolStatus status;
  final int? seq;
  final String? phoneRunId;
  final List<Part> resultParts;
  final ToolFailure? failure;
  final ApprovalOutcome? approvalOutcome;

  /// Answer this with `DshClient.respondApproval` to unblock the call.
  final ApprovalRequest? pendingApproval;
  final Object? _meta;
  final ToolResultEvent? _metaSource;

  Object? get meta => _metaSource != null ? _metaSource.meta : _meta;

  String get resultText {
    if (resultParts.isEmpty) return '';
    if (resultParts.length == 1) {
      final only = resultParts[0];
      return only is TextPart ? only.text : '';
    }
    String? single;
    StringBuffer? multi;
    for (final part in resultParts) {
      if (part is! TextPart) continue;
      if (multi != null) {
        multi.write(part.text);
      } else if (single == null) {
        single = part.text;
      } else {
        multi = StringBuffer(single)..write(part.text);
      }
    }
    return multi?.toString() ?? single ?? '';
  }

  @override
  String get key => name == 'mcp__phone__task' && seq != null ? 'phone-call:$seq:$callId' : 't$callId';
}

/// Turn-level notices: errors, cancellation, retries, max-tokens.
final class NoticeChatItem extends ChatItem {
  const NoticeChatItem({required this.seq, required this.kind, required this.text, this.failure});

  final int seq;

  /// `error`, `aborted`, `blocked`, `max-tokens`, `retry`, `interrupted`.
  final String kind;
  final String text;
  final LlmFailure? failure;

  @override
  String get key => 'n$seq';
}

class ChatTranscript {
  ChatTranscript({this.showSyntheticUserMessages = false});

  /// Show injected context (`runtime-context`, `skill-catalog`, ...) too.
  final bool showSyntheticUserMessages;

  final _EventLog _log = _EventLog();
  final Map<String, _Draft> _drafts = {};
  final Map<String, ApprovalRequest> _approvals = {};
  final Map<String, UserQuestionRequest> _questions = {};
  Map<String, List<Message>> _inbox = const {'next-turn': [], 'next-step': []};
  List<ChatItem>? _durable;
  List<ChatItem>? _liveDraftItems;
  // The live projection also stays stable until its durable base or drafts change.
  List<ChatItem>? _items;
  _DurableFold? _durableFold;
  final List<SessionLogEvent> _durableTail = [];
  bool? _derivedRunning;
  List<TurnTrace>? _traces;
  List<TurnTrace> _previousTraces = const [];
  List<TurnTrace>? _completedTracePrefix;
  List<SessionLogEvent>? _openTurnEvents;
  ({List<TodoItem>? todos})? _todos;
  ({GoalProjection? goal})? _goal;
  bool? _runningOverride;
  bool _lastApplyChangedView = false;

  SessionProjections projections = SessionProjections.empty;
  SessionHeader? header;
  String? _title;
  int? _titleSeq;
  int cursor = -1;

  /// Older history exists before [oldestSeq]; load it with `history()`.
  bool hasMoreHistory = false;
  DshConnectionState? connectionState;

  String? get title => _title ?? projections.title;
  int? get oldestSeq => _log.oldestSeq;
  int? get newestSeq => _log.newestSeq;

  /// Whether the most recent [apply] call mutated any visible chat/view state
  /// (items, drafts, running flag, title, todos, goal, inbox, approvals, or
  /// questions). Callers that render only visible UI state can skip rebuilds
  /// when `false` (e.g. `StepStartedEvent`, `StepEndedEvent`, `UsageChunk`, or
  /// non-visual `UnknownEvent`s).
  bool get lastApplyChangedView => _lastApplyChangedView;

  /// Pending approvals for this session, keyed by eventId.
  Map<String, ApprovalRequest> get pendingApprovals => Map.unmodifiable(_approvals);
  Map<String, UserQuestionRequest> get pendingQuestions => Map.unmodifiable(_questions);

  /// Clears pending host requests (`_approvals` and `_questions`) and invalidates
  /// cached item views so a resumed session watch repopulates only live requests.
  void clearPendingHostRequests() {
    _approvals.clear();
    _questions.clear();
    _durable = null;
    _items = null;
  }

  /// Prompts accepted by the Host but not yet in the transcript: steering
  /// messages (picked up at the running turn's next step) first, then those
  /// queued for the next turn. DSH writes `user/message` only once a prompt
  /// leaves the inbox.
  List<QueuedPrompt> get inbox => [
    for (final m in _inbox['next-step'] ?? const <Message>[]) QueuedPrompt(m, steering: true),
    for (final m in _inbox['next-turn'] ?? const <Message>[]) QueuedPrompt(m, steering: false),
  ];

  /// Whether a turn is in progress (Host status when known, else derived).
  bool get running {
    if (_runningOverride != null) return _runningOverride!;
    if (_derivedRunning case final cached?) return cached;
    final latest = _log.lastMatching((e) => e is TurnStartedEvent || e is TurnEndedEvent);
    return _derivedRunning = latest is TurnStartedEvent;
  }

  Iterable<SessionLogEvent> get events => _log.values;

  /// Loaded events at or after [seq], in sequence order.
  Iterable<SessionLogEvent> eventsFrom(int seq) => _log.eventsAfter(seq - 1);

  /// Where each loaded turn's time went ([traceTurns] over the merged log).
  /// Finished turns keep their [TurnTrace] instance across later events.
  List<TurnTrace> get turns => _traces ??= _buildTraces();

  List<TurnTrace> _buildTraces() {
    final prefix = _completedTracePrefix;
    if (prefix == null) {
      final traces = traceTurns(_log.values, reuse: _previousTraces);
      // Own this list: callers may mutate the growable result returned by turns.
      // An implicit interrupted turn has no endSeq and cannot bound a prefix.
      final completed = <TurnTrace>[];
      for (final trace in traces) {
        if (trace.endSeq == null) break;
        completed.add(trace);
      }
      _completedTracePrefix = completed;
      _openTurnEvents = completed.isEmpty
          ? List<SessionLogEvent>.of(_log.values)
          : _traceEventsAfter(completed.last.endSeq!).toList();
      return traces;
    }

    final openEvents = _openTurnEvents!;
    if (openEvents.isEmpty) {
      return List<TurnTrace>.of(prefix);
    }
    List<TurnTrace> tailReuse = const [];
    if (_previousTraces.length > prefix.length) {
      List<TurnTrace>? extra;
      for (var i = prefix.length; i < _previousTraces.length; i++) {
        final prev = _previousTraces[i];
        if (!prev.running) {
          (extra ??= <TurnTrace>[]).add(prev);
        }
      }
      if (extra != null) tailReuse = extra;
    }
    final tail = traceTurns(openEvents, reuse: tailReuse);
    var settled = 0;
    while (settled < tail.length && tail[settled].endSeq != null) {
      settled++;
    }
    if (settled > 0) {
      for (var i = 0; i < settled; i++) {
        prefix.add(tail[i]);
      }
      final cutoff = prefix.last.endSeq!;
      var keepFrom = 0;
      while (keepFrom < openEvents.length && openEvents[keepFrom].seq <= cutoff) {
        keepFrom++;
      }
      if (keepFrom >= openEvents.length) {
        openEvents.clear();
      } else if (keepFrom > 0) {
        openEvents.removeRange(0, keepFrom);
      }
    }
    if (settled >= tail.length) {
      return List<TurnTrace>.of(prefix);
    }
    return <TurnTrace>[
      ...prefix,
      for (var i = settled; i < tail.length; i++) tail[i],
    ];
  }

  Iterable<SessionLogEvent> _traceEventsAfter(int boundary) => _log.eventsAfter(boundary);

  /// The session's current todo list, as the Host's `todos` projection has
  /// it ([foldTodos]): the latest `todo/write`, cleared when the next turn
  /// starts, kept after its turn ends. Null when there is none.
  List<TodoItem>? get todos {
    final cached = _todos;
    if (cached != null) return cached.todos;
    final todos = foldTodos(projections, _log.values);
    _todos = (todos: todos);
    return todos;
  }

  /// The session's current goal, as the Host's `goal` projection has it
  /// ([foldGoalProjection]). Null when there is none (or it was cleared).
  GoalProjection? get goal {
    final cached = _goal;
    if (cached != null) return cached.goal;
    final goal = foldGoalProjection(projections, _log.values);
    _goal = (goal: goal);
    return goal;
  }

  void _logChanged({SessionLogEvent? appended}) {
    if (appended == null) {
      _completedTracePrefix = null;
      _openTurnEvents = null;
      _durableFold = null;
      _durableTail.clear();
      _derivedRunning = null;
    } else {
      if (_durableFold != null) _durableTail.add(appended);
      if (_openTurnEvents != null) _openTurnEvents!.add(appended);
      if (_derivedRunning != null) {
        if (appended is TurnStartedEvent) _derivedRunning = true;
        if (appended is TurnEndedEvent) _derivedRunning = false;
      }
    }
    // An appended event the fold ignores (turn start, usage, model, title…)
    // keeps the built items, and the list: nothing shown changed.
    if (appended == null || _DurableFold.folds(appended, showSyntheticUserMessages)) {
      _durable = null;
      _liveDraftItems = null;
      _items = null;
    }
    if (_traces case final traces?) _previousTraces = traces;
    _traces = null;
    // Only these appended events change the two projections. Snapshots,
    // history and replacements still invalidate both through appended == null.
    if (appended == null) {
      _todos = null;
    } else if (_todos != null) {
      final after = projections.has('todos') ? projections.asOfSeq : -1;
      if (appended.seq > after) {
        if (appended is TodoWriteEvent) {
          _todos = (todos: appended.todos);
        } else if (appended is TurnStartedEvent) {
          _todos = (todos: null);
        }
      }
    }
    if (appended == null ||
        appended.type == 'goal/change' ||
        (appended.type == 'user/message' && asMap(appended.data['source'])?['kind'] == 'goal')) {
      _goal = null;
    }
  }

  List<ChatItem> _ensureDurable() => _durable ??= _build();

  /// Cached unmodifiable snapshot of settled durable chat items.
  ///
  /// Object identity (`identical`) stays unchanged across streaming draft ticks
  /// and non-visual events until a durable event or pending approval mutates
  /// the folded durable transcript.
  List<ChatItem> get durableItems => _ensureDurable();

  /// Cached unmodifiable snapshot of currently active streaming draft items
  /// (`const <ChatItem>[]` when idle).
  List<ChatItem> get liveDraftItems {
    if (_drafts.isEmpty) return const <ChatItem>[];
    if (_liveDraftItems case final cached?) return cached;
    // Ensure _durableFold is up to date before checking committed messageKeys.
    _ensureDurable();
    // A draft shares its step's row key with the message it commits to; keys stay unique when a step
    // is already committed or has more than one live attempt (the latest keeps the key).
    final durableKeys = _durableFold!.messageKeys;
    final List<ChatItem> draftItems;
    if (_drafts.length == 1) {
      final draft = _drafts.values.first;
      draftItems = draft.items(useRowKey: !durableKeys.contains(draft.rowKey));
    } else {
      final latest = <String, _Draft>{};
      for (final draft in _drafts.values) {
        if (!durableKeys.contains(draft.rowKey)) {
          latest[draft.rowKey] = draft;
        }
      }
      draftItems = [
        for (final draft in _drafts.values) ...draft.items(useRowKey: identical(latest[draft.rowKey], draft)),
      ];
    }
    if (draftItems.isEmpty) return _liveDraftItems = const <ChatItem>[];
    return _liveDraftItems = List<ChatItem>.unmodifiable(draftItems);
  }

  List<ChatItem> get items {
    final durable = durableItems;
    if (_drafts.isEmpty) return durable;
    if (_items case final cached?) return cached;
    final draftItems = liveDraftItems;
    if (draftItems.isEmpty) return _items = durable;
    return _items = _ConcatListView(durable, draftItems);
  }

  static SessionLogEvent _compactEvent(SessionLogEvent event) => switch (event) {
    final AssistantMessageEvent e => e.compactForTranscript(),
    final AssistantAttemptEvent e => e.compactForTranscript(),
    final ToolResultEvent e => e.compactForTranscript(),
    final UserMessageEvent e => e.compactForTranscript(),
    final ToolCallEvent e => e.compactForTranscript(),
    final UnknownEvent e => e.compactForTranscript(),
    _ => event,
  };

  /// Applies one event; returns `true` when [items] may have changed.
  bool apply(DshEvent event) {
    switch (event) {
      case SessionSnapshotEvent():
        final previousLast = event.isResync ? _log.newestSeq : null;
        if (!event.isResync) _log.clear();
        header = event.header;
        projections = event.projections;
        _inbox = projections.inbox;
        cursor = event.cursor;
        if (!event.isResync) hasMoreHistory = event.hasMore;
        _drafts.clear();
        _runningOverride = null;

        var incrementalTail = event.isResync;
        if (incrementalTail) {
          var expectedMin = previousLast;
          for (final e in event.events) {
            if (expectedMin != null && e.seq <= expectedMin) {
              incrementalTail = false;
              break;
            }
            expectedMin = e.seq;
          }
        }

        final active = event.activeAttempt;
        if (active != null) {
          final draft = _Draft(active.attemptId, active.turn, active.step, active.startedAfterSeq);
          for (final timed in active.chunks) {
            draft.apply(timed.chunk);
          }
          draft.nextIndex = active.nextIndex;
          _drafts[active.attemptId] = draft;
        }

        if (incrementalTail) {
          var anyFolded = false;
          for (final raw in event.events) {
            final e = _compactEvent(raw);
            _log[e.seq] = e;
            if (e is TitleChangedEvent && (_titleSeq == null || e.seq >= _titleSeq!)) {
              _title = e.title;
              _titleSeq = e.seq;
            }
            if (_durableFold != null) _durableTail.add(e);
            if (_openTurnEvents != null) _openTurnEvents!.add(e);
            if (_derivedRunning != null) {
              if (e is TurnStartedEvent) _derivedRunning = true;
              if (e is TurnEndedEvent) _derivedRunning = false;
            }
            if (_DurableFold.folds(e, showSyntheticUserMessages)) {
              anyFolded = true;
            }
          }
          if (anyFolded) _durable = null;
          _liveDraftItems = null;
          _items = null;
          if (_traces case final traces?) _previousTraces = traces;
          _traces = null;
          _todos = null;
          _goal = null;
          _lastApplyChangedView = true;
          return true;
        }

        final compactedEvents = <SessionLogEvent>[
          for (final raw in event.events) _compactEvent(raw),
        ];
        _log.mergeBatch(compactedEvents);
        _recomputeTitle();
        _logChanged();
        _lastApplyChangedView = true;
        return true;
      case SessionLogEvent():
        // The follow cursor may exceed (or trail) the loaded log after snapshots.
        final compacted = _compactEvent(event);
        final previousLast = _log.newestSeq;
        final appended = previousLast == null || compacted.seq > previousLast;
        final fresh = compacted.seq > cursor;
        _log[compacted.seq] = compacted;
        if (fresh) cursor = compacted.seq;
        var visual = !appended || _DurableFold.folds(compacted, showSyntheticUserMessages);
        switch (compacted) {
          case InboxSplicedEvent() when fresh:
            _spliceInbox(compacted);
            visual = true;
          case TitleChangedEvent():
            visual = true;
            if (_titleSeq == null || compacted.seq >= _titleSeq!) {
              _title = compacted.title;
              _titleSeq = compacted.seq;
            } else if (_log[_titleSeq!] is! TitleChangedEvent) {
              _recomputeTitle();
            }
          case TurnStartedEvent():
            _runningOverride = true;
            visual = true;
          case TurnEndedEvent():
            _runningOverride = false;
            visual = true;
          case TodoWriteEvent() || ModelSelectedEvent():
            visual = true;
          case AssistantMessageEvent(:final turn, :final step) || AssistantAttemptEvent(:final turn, :final step):
            final beforeDrafts = _drafts.length;
            _drafts.removeWhere((_, d) => d.turn == turn && d.step == step && d.startedAfterSeq < compacted.seq);
            if (_drafts.length != beforeDrafts || compacted is AssistantMessageEvent) {
              _liveDraftItems = null;
              _items = null;
              visual = true;
            }
          default:
            if (compacted.type == 'goal/change' ||
                (compacted is UserMessageEvent && asMap(compacted.data['source'])?['kind'] == 'goal')) {
              visual = true;
            }
        }
        _logChanged(appended: appended ? compacted : null);
        _lastApplyChangedView = visual;
        return true;
      case AssistantStreamStarted():
        _drafts[event.attemptId] = _Draft(event.attemptId, event.turn, event.step, event.startedAfterSeq);
        _liveDraftItems = null;
        _items = null;
        _lastApplyChangedView = true;
        return true;
      case AssistantChunkEvent():
        final draft = _drafts[event.attemptId];
        if (draft == null || event.index < draft.nextIndex) {
          _lastApplyChangedView = false;
          return false;
        }
        final visual = draft.apply(event.chunk);
        draft.nextIndex = event.index + 1;
        if (visual) {
          _liveDraftItems = null;
          _items = null;
        }
        _lastApplyChangedView = visual;
        return true;
      case AssistantStreamEnded():
        final draft = _drafts[event.attemptId];
        if (draft == null) {
          _lastApplyChangedView = false;
          return false;
        }
        final seq = event.committedSeq;
        if (!event.committed || (seq != null && _log.containsKey(seq))) {
          _drafts.remove(event.attemptId);
        } else {
          draft.streaming = false;
        }
        _liveDraftItems = null;
        _items = null;
        _lastApplyChangedView = true;
        return true;
      case ApprovalRequestedEvent(:final request):
        _approvals[request.eventId] = request;
        _durable = null;
        _items = null;
        _lastApplyChangedView = true;
        return true;
      case UserQuestionRequestedEvent(:final request):
        _questions[request.eventId] = request;
        _lastApplyChangedView = true;
        return true;
      case HostRequestCancelledEvent(:final eventId):
        final removed = _approvals.remove(eventId) != null || _questions.remove(eventId) != null;
        if (removed) {
          _durable = null;
          _items = null;
        }
        _lastApplyChangedView = removed;
        return removed;
      case SessionStatusEvent(:final running):
        final changedRunning = this.running != running;
        _runningOverride = running;
        _lastApplyChangedView = changedRunning;
        return true;
      case ConnectionStateEvent(:final state):
        final changedConn = connectionState != state;
        connectionState = state;
        _lastApplyChangedView = changedConn;
        return true;
      default:
        _lastApplyChangedView = false;
        return false;
    }
  }

  void _spliceInbox(InboxSplicedEvent event) {
    final list = [...?_inbox[event.target]];
    final start = event.start.clamp(0, list.length);
    final end = (start + event.removedCount).clamp(start, list.length);
    list.replaceRange(start, end, event.inserted);
    _inbox = {..._inbox, event.target: list};
  }

  /// Merges an older page from `DshClient.history(beforeSeq: oldestSeq)`.
  void prependHistory(HistoryPage page) {
    hasMoreHistory = page.hasMore;
    if (page.events.isEmpty) return;
    final compacted = <SessionLogEvent>[
      for (final raw in page.events) _compactEvent(raw),
    ];
    _log.mergeBatch(compacted);
    _recomputeTitle();
    _logChanged();
  }

  /// Latest `session/title` in the merged log wins; else the projection.
  void _recomputeTitle() {
    final latest = _log.lastMatching((e) => e is TitleChangedEvent);
    if (latest is TitleChangedEvent) {
      _title = latest.title;
      _titleSeq = latest.seq;
    } else {
      _title = null;
      _titleSeq = null;
    }
  }

  List<ChatItem> _build() {
    var fold = _durableFold;
    if (fold == null) {
      fold = _DurableFold(showSyntheticUserMessages);
      for (final event in _log.values) {
        fold.apply(event);
      }
      _durableFold = fold;
    } else {
      for (final event in _durableTail) {
        fold.apply(event);
      }
    }
    _durableTail.clear();
    return fold.build(_approvals.values);
  }

  static NoticeChatItem? _turnNotice(int seq, TurnEndReason reason) => switch (reason.kind) {
    'completed' => null,
    'aborted' => NoticeChatItem(seq: seq, kind: 'aborted', text: 'Stopped'),
    'error' => NoticeChatItem(
      seq: seq,
      kind: 'error',
      text: reason.error?.message ?? 'The turn failed',
      failure: reason.error,
    ),
    'max-tokens' => NoticeChatItem(seq: seq, kind: 'max-tokens', text: 'Output token limit reached'),
    'blocked' => NoticeChatItem(seq: seq, kind: 'blocked', text: 'Turn blocked'),
    'interrupted' => NoticeChatItem(seq: seq, kind: 'interrupted', text: 'Interrupted (Host restarted)'),
    _ => null,
  };
}

// Folded prefix of the log, extended by strictly appended events. Tools stay global:
// late results and approvals can still update a row from an ended turn.
class _DurableFold {
  _DurableFold(this.showSyntheticUserMessages);

  static const ChatItem _toolSlotPlaceholder = NoticeChatItem(seq: -1, kind: '', text: '');

  final bool showSyntheticUserMessages;
  final _ChunkedChatItemBuffer _built = _ChunkedChatItemBuffer();
  final tools = <String, _ToolBuilder>{};
  final phoneCallsBySeq = <int, _ToolBuilder>{};
  final splitCallIds = <String>{};
  final approvalCalls = <String, ({String callId, _ToolBuilder? owner})>{};
  final messageKeys = <String>{};
  final unresolved = <_ToolBuilder>{};
  final Set<_ToolBuilder> _dirtyTools = {};
  Map<_ToolBuilder, ApprovalRequest> _previousPendingOwners = const {};
  bool _dirty = true;
  List<ChatItem>? _cachedSnapshot;

  /// Whether [apply] can change what [build] gives for [event].
  static bool folds(SessionLogEvent event, bool showSyntheticUserMessages) => switch (event) {
    UserMessageEvent() => event.isHumanPrompt || showSyntheticUserMessages,
    AssistantMessageEvent() ||
    ToolCallEvent() ||
    ToolResultEvent() ||
    ApprovalAskedEvent(callId: _?) ||
    ApprovalDecidedEvent() ||
    TurnEndedEvent() ||
    LlmRetryEvent() => true,
    _ => false,
  };

  _ToolBuilder tool(String callId, String name, String arguments, int seq, {bool start = false}) {
    final previous = tools[callId];
    if (previous != null &&
        !(start && previous.dispatched && (previous.phoneRunId != null || name == 'mcp__phone__task'))) {
      return previous;
    }
    if (previous != null) splitCallIds.add(callId);
    final builder = _ToolBuilder(callId, name, arguments, seq, _built.length);
    tools[callId] = builder;
    _built.add(_toolSlotPlaceholder);
    unresolved.add(builder);
    _dirtyTools.add(builder);
    _dirty = true;
    return builder;
  }

  _ToolBuilder? approvalOwner(String callId) {
    if (!splitCallIds.contains(callId)) return tools[callId];
    return unresolved.where((builder) => builder.callId == callId).singleOrNull;
  }

  void apply(SessionLogEvent event) {
    switch (event) {
      case UserMessageEvent(:final message):
        if (!event.isHumanPrompt && !showSyntheticUserMessages) break;
        _built.add(
          UserChatItem(
            seq: event.seq,
            time: event.time,
            text: message.text,
            images: message.parts.whereType<ImagePart>().map((p) => p.attachment).toList(),
            files: message.parts.whereType<FilePart>().map((p) => p.attachment).toList(),
            requestId: event.requestId,
            sourceKind: message.source.kind,
          ),
        );
        _dirty = true;
      case AssistantMessageEvent(:final message):
        final text = message.text;
        final reasoning = message.reasoning;
        final screenLine = message.id.startsWith('screen:');
        final saidAt = screenLine ? asEpochMs(event.data['saidAtUtc']) : null;
        if (text.trim().isNotEmpty || reasoning.trim().isNotEmpty || event.interrupted) {
          final rowKey = 'm${event.turn}.${event.step}';
          _built.add(
            AssistantChatItem(
              id: 'a${event.seq}',
              rowKey: messageKeys.add(rowKey) ? rowKey : null,
              seq: event.seq,
              time: saidAt ?? event.time,
              text: text,
              reasoning: reasoning,
              interrupted: event.interrupted,
              isFinalAnswer: message.isFinalAnswer,
              screenLine: screenLine,
              usage: event.usage,
              model: message.source.model,
            ),
          );
          _dirty = true;
        }
        for (final call in message.toolCalls) {
          tool(call.id, call.name, call.arguments, event.seq, start: true);
        }
      case ToolCallEvent():
        final builder = tool(event.callId, event.name, event.arguments, event.seq, start: true)..dispatched = true;
        if (event.name == 'mcp__phone__task') {
          builder.phoneRunId = event.phoneRunId;
          builder.phoneCallSeq = event.seq;
          phoneCallsBySeq[event.seq] = builder;
          _dirtyTools.add(builder);
        }
      case ToolResultEvent():
        final referenced = phoneCallsBySeq[event.callSeq];
        if (referenced != null && referenced.callId != event.callId) break;
        // A late or paged-out result must never settle a newer phone call with the same id.
        final current = tools[event.callId];
        if (referenced == null &&
            (current?.phoneRunId != null || (event.callSeq != null && current?.phoneCallSeq != null))) {
          break;
        }
        final builder = referenced ?? tool(event.callId, 'tool', '', event.seq);
        unresolved.remove(builder);
        builder
          ..result = event
          ..dispatched = true;
        _dirtyTools.add(builder);
      case ApprovalAskedEvent(:final callId?):
        final owner = approvalOwner(callId);
        approvalCalls[event.approvalId] = (callId: callId, owner: owner);
        if (owner != null) {
          owner.approvalAsked = true;
          _dirtyTools.add(owner);
        }
      case ApprovalDecidedEvent():
        final asked = approvalCalls[event.approvalId];
        if (asked != null) {
          final owner = asked.owner ?? (splitCallIds.contains(asked.callId) ? null : tools[asked.callId]);
          if (owner != null) {
            owner.approvalOutcome = event.outcome;
            _dirtyTools.add(owner);
          }
        }
      case TurnEndedEvent(:final reason):
        for (final builder in unresolved) {
          builder.turnEnded = true;
          _dirtyTools.add(builder);
        }
        unresolved.clear();
        final notice = ChatTranscript._turnNotice(event.seq, reason);
        if (notice != null) {
          _built.add(notice);
          _dirty = true;
        }
      case LlmRetryEvent():
        _built.add(
          NoticeChatItem(
            seq: event.seq,
            kind: 'retry',
            text:
                'Retrying model request (${event.retry}${event.maxRetries == null ? '' : '/${event.maxRetries}'})'
                '${event.failure == null ? '' : ': ${event.failure!.message}'}',
            failure: event.failure,
          ),
        );
        _dirty = true;
      default:
        break;
    }
  }

  List<ChatItem> build(Iterable<ApprovalRequest> approvals) {
    Map<_ToolBuilder, ApprovalRequest> pendingByOwner = const {};
    if (approvals.isNotEmpty) {
      pendingByOwner = <_ToolBuilder, ApprovalRequest>{};
      for (final request in approvals) {
        final callId = request.callId;
        if (callId == null) continue;
        final owner = approvalOwner(callId);
        if (owner != null) pendingByOwner[owner] = request;
      }
    }
    if (_previousPendingOwners.isNotEmpty || pendingByOwner.isNotEmpty) {
      for (final entry in _previousPendingOwners.entries) {
        if (!identical(pendingByOwner[entry.key], entry.value)) {
          _dirtyTools.add(entry.key);
        }
      }
      for (final entry in pendingByOwner.entries) {
        if (!identical(_previousPendingOwners[entry.key], entry.value)) {
          _dirtyTools.add(entry.key);
        }
      }
      _previousPendingOwners = pendingByOwner;
    }
    if (_dirtyTools.isNotEmpty) {
      for (final builder in _dirtyTools) {
        final built = builder.build(pendingByOwner[builder]);
        if (!identical(_built[builder.index], built)) {
          _built[builder.index] = built;
          _dirty = true;
        }
      }
      _dirtyTools.clear();
    }
    if (_dirty || _cachedSnapshot == null) {
      _cachedSnapshot = _built.snapshot();
      _dirty = false;
    }
    return _cachedSnapshot!;
  }
}

class _ToolBuilder {
  _ToolBuilder(this.callId, this.name, this.arguments, this.seq, this.index);

  final String callId;
  final String name;
  final String arguments;
  final int seq;
  final int index;
  String? phoneRunId;
  int? phoneCallSeq;
  bool dispatched = false;
  bool approvalAsked = false;
  bool turnEnded = false;
  ApprovalOutcome? approvalOutcome;
  ToolResultEvent? result;

  /// The last item built, and the result it was built from: a call nothing
  /// happened to since keeps its item.
  ToolChatItem? _item;
  ToolResultEvent? _itemResult;

  ToolChatItem build(ApprovalRequest? pending) {
    final result = this.result;
    final ToolStatus status;
    if (result != null) {
      final denied = approvalOutcome != null && approvalOutcome != ApprovalOutcome.allowedOnce;
      status = denied ? ToolStatus.denied : (result.isError ? ToolStatus.failed : ToolStatus.succeeded);
    } else if (pending != null || (approvalAsked && approvalOutcome == null && !turnEnded)) {
      status = ToolStatus.awaitingApproval;
    } else if (turnEnded) {
      status = ToolStatus.cancelled;
    } else {
      status = ToolStatus.running;
    }
    final built = _item;
    if (built != null &&
        built.status == status &&
        built.phoneRunId == phoneRunId &&
        built.seq == (phoneCallSeq ?? seq) &&
        identical(_itemResult, result) &&
        // Read from the event's data each time, not kept with it.
        identical(built.meta, result?.meta) &&
        identical(built.pendingApproval, pending) &&
        built.approvalOutcome == approvalOutcome) {
      return built;
    }
    _itemResult = result;
    return _item = ToolChatItem._(
      callId: callId,
      name: name,
      arguments: arguments,
      status: status,
      seq: phoneCallSeq ?? seq,
      phoneRunId: phoneRunId,
      resultParts: result?.message.parts ?? const [],
      failure: result?.failure,
      approvalOutcome: approvalOutcome,
      pendingApproval: pending,
      metaSource: result,
    );
  }
}

/// Copy-on-write 64-element chunked buffer backing [_DurableFold].
///
/// Published snapshots share unmodified 64-item chunks so tail appends and tool
/// status updates copy at most one 64-element chunk instead of O(N) items.
final class _ChunkedChatItemBuffer {
  static const int _shift = 6;
  static const int _chunkSize = 1 << _shift;
  static const int _mask = _chunkSize - 1;

  final List<List<ChatItem>> _chunks = <List<ChatItem>>[];
  final List<bool> _shared = <bool>[];
  final List<int> _dirtyChunks = <int>[];
  int _length = 0;

  int get length => _length;

  ChatItem operator [](int index) => _chunks[index >> _shift][index & _mask];

  void operator []=(int index, ChatItem value) {
    final chunkIndex = index >> _shift;
    if (_shared[chunkIndex]) {
      _chunks[chunkIndex] = List<ChatItem>.of(_chunks[chunkIndex], growable: chunkIndex == _chunks.length - 1);
      _shared[chunkIndex] = false;
      _dirtyChunks.add(chunkIndex);
    }
    _chunks[chunkIndex][index & _mask] = value;
  }

  void add(ChatItem item) {
    if (_chunks.isEmpty || _chunks.last.length == _chunkSize) {
      final chunkIndex = _chunks.length;
      _chunks.add(<ChatItem>[item]);
      _shared.add(false);
      _dirtyChunks.add(chunkIndex);
    } else {
      final chunkIndex = _chunks.length - 1;
      if (_shared[chunkIndex]) {
        _chunks[chunkIndex] = <ChatItem>[..._chunks[chunkIndex], item];
        _shared[chunkIndex] = false;
        _dirtyChunks.add(chunkIndex);
      } else {
        _chunks[chunkIndex].add(item);
      }
    }
    _length++;
  }

  List<ChatItem> snapshot() {
    if (_length == 0) return const <ChatItem>[];
    for (final chunkIndex in _dirtyChunks) {
      _shared[chunkIndex] = true;
    }
    _dirtyChunks.clear();
    return _ChunkedChatItemList(List<List<ChatItem>>.of(_chunks, growable: false), _length);
  }
}

final class _ChunkedChatItemList extends ListBase<ChatItem> {
  _ChunkedChatItemList(this._chunks, this._length);

  final List<List<ChatItem>> _chunks;
  final int _length;

  @override
  int get length => _length;

  @override
  set length(int newLength) => throw UnsupportedError('Cannot change the length of an unmodifiable list');

  @override
  ChatItem operator [](int index) {
    if (index < 0 || index >= _length) {
      throw RangeError.index(index, this);
    }
    return _chunks[index >> _ChunkedChatItemBuffer._shift][index & _ChunkedChatItemBuffer._mask];
  }

  @override
  void operator []=(int index, ChatItem value) => throw UnsupportedError('Cannot modify an unmodifiable list');
}

/// Immutable O(1) concatenation view over a durable prefix and live draft suffix.
final class _ConcatListView extends ListBase<ChatItem> {
  _ConcatListView(this._prefix, this._suffix);

  final List<ChatItem> _prefix;
  final List<ChatItem> _suffix;

  @override
  int get length => _prefix.length + _suffix.length;

  @override
  set length(int newLength) => throw UnsupportedError('Cannot change the length of an unmodifiable list');

  @override
  ChatItem operator [](int index) {
    final prefixLen = _prefix.length;
    return index < prefixLen ? _prefix[index] : _suffix[index - prefixLen];
  }

  @override
  void operator []=(int index, ChatItem value) => throw UnsupportedError('Cannot modify an unmodifiable list');
}

/// Contiguous `List<SessionLogEvent>` log storage with automatic sparse
/// [SplayTreeMap] fallback when sequence gaps or non-contiguous writes occur,
/// plus O(1) [oldestSeq] and [newestSeq] tracking.
final class _EventLog {
  List<SessionLogEvent>? _contiguous = <SessionLogEvent>[];
  SplayTreeMap<int, SessionLogEvent>? _sparse;
  int _baseSeq = 0;
  int? _oldestSeq;
  int? _newestSeq;

  int? get oldestSeq => _oldestSeq;
  int? get newestSeq => _newestSeq;

  void clear() {
    _contiguous = <SessionLogEvent>[];
    _sparse = null;
    _baseSeq = 0;
    _oldestSeq = null;
    _newestSeq = null;
  }

  SessionLogEvent? operator [](int seq) {
    final list = _contiguous;
    if (list != null) {
      if (list.isEmpty) return null;
      final index = seq - _baseSeq;
      return (index >= 0 && index < list.length) ? list[index] : null;
    }
    return _sparse![seq];
  }

  bool containsKey(int seq) => this[seq] != null;

  void operator []=(int seq, SessionLogEvent event) {
    final list = _contiguous;
    if (list != null) {
      if (list.isEmpty) {
        _baseSeq = seq;
        list.add(event);
        _oldestSeq = seq;
        _newestSeq = seq;
        return;
      }
      final index = seq - _baseSeq;
      if (index == list.length) {
        list.add(event);
        _newestSeq = seq;
        return;
      }
      if (index >= 0 && index < list.length) {
        list[index] = event;
        return;
      }
      _promoteToSparse();
    }
    final sparse = _sparse!;
    sparse[seq] = event;
    if (_oldestSeq == null || seq < _oldestSeq!) _oldestSeq = seq;
    if (_newestSeq == null || seq > _newestSeq!) _newestSeq = seq;
  }

  /// Merges a batch of events while staying in contiguous [List] mode whenever
  /// the incoming events are contiguous and meet or overlap the existing range.
  void mergeBatch(List<SessionLogEvent> incoming) {
    if (incoming.isEmpty) return;
    final list = _contiguous;
    if (list != null && list.isNotEmpty) {
      final firstSeq = incoming.first.seq;
      var contiguousIncoming = true;
      for (var i = 1; i < incoming.length; i++) {
        if (incoming[i].seq != firstSeq + i) {
          contiguousIncoming = false;
          break;
        }
      }
      if (contiguousIncoming) {
        final lastIncomingSeq = firstSeq + incoming.length - 1;
        final existingEnd = _baseSeq + list.length - 1;
        if (firstSeq <= _baseSeq && lastIncomingSeq >= _baseSeq - 1) {
          final merged = <SessionLogEvent>[...incoming];
          final tailStart = lastIncomingSeq + 1 - _baseSeq;
          if (tailStart < list.length) {
            merged.addAll(list.getRange(tailStart, list.length));
          }
          _contiguous = merged;
          _baseSeq = firstSeq;
          _oldestSeq = firstSeq;
          _newestSeq = lastIncomingSeq > existingEnd ? lastIncomingSeq : existingEnd;
          return;
        }
        if (firstSeq >= _baseSeq && firstSeq <= existingEnd + 1) {
          for (final event in incoming) {
            this[event.seq] = event;
          }
          return;
        }
      }
    }
    for (final event in incoming) {
      this[event.seq] = event;
    }
  }

  void _promoteToSparse() {
    final list = _contiguous!;
    final sparse = SplayTreeMap<int, SessionLogEvent>();
    for (final event in list) {
      sparse[event.seq] = event;
    }
    _contiguous = null;
    _sparse = sparse;
  }

  Iterable<SessionLogEvent> get values {
    final list = _contiguous;
    if (list != null) {
      return UnmodifiableListView<SessionLogEvent>(list);
    }
    return _sparse!.values;
  }

  Iterable<SessionLogEvent> eventsAfter(int boundary) {
    final list = _contiguous;
    if (list != null) {
      if (list.isEmpty || boundary >= _newestSeq!) {
        return const <SessionLogEvent>[];
      }
      final start = boundary < _baseSeq ? 0 : (boundary - _baseSeq + 1);
      if (start >= list.length) return const <SessionLogEvent>[];
      return _ListSliceView(list, start, list.length - start);
    }
    return _sparseEventsAfter(boundary);
  }

  Iterable<SessionLogEvent> _sparseEventsAfter(int boundary) sync* {
    final sparse = _sparse!;
    var seq = sparse.firstKeyAfter(boundary);
    while (seq != null) {
      yield sparse[seq]!;
      seq = sparse.firstKeyAfter(seq);
    }
  }

  SessionLogEvent? lastMatching(bool Function(SessionLogEvent event) test) {
    final list = _contiguous;
    if (list != null) {
      for (var i = list.length - 1; i >= 0; i--) {
        final event = list[i];
        if (test(event)) return event;
      }
      return null;
    }
    final sparse = _sparse!;
    var seq = sparse.lastKey();
    while (seq != null) {
      final event = sparse[seq]!;
      if (test(event)) return event;
      seq = sparse.lastKeyBefore(seq);
    }
    return null;
  }
}

final class _ListSliceView extends ListBase<SessionLogEvent> {
  _ListSliceView(this._source, this._start, this._length);

  final List<SessionLogEvent> _source;
  final int _start;
  final int _length;

  @override
  int get length => _length;

  @override
  set length(int newLength) => throw UnsupportedError('Cannot change the length of an unmodifiable list');

  @override
  SessionLogEvent operator [](int index) {
    if (index < 0 || index >= _length) {
      throw RangeError.index(index, this);
    }
    return _source[_start + index];
  }

  @override
  void operator []=(int index, SessionLogEvent value) =>
      throw UnsupportedError('Cannot modify an unmodifiable list');
}

class _DraftBlock {
  _DraftBlock(this.type);
  String type;
  final StringBuffer text = StringBuffer();
  String? toolId;
  String? toolName;
  Part? finished;
  ToolChatItem? cachedTool;
  int? cachedToolOrdinal;
}

class _Draft {
  _Draft(this.attemptId, this.turn, this.step, this.startedAfterSeq);

  final String attemptId;
  final int turn;
  final int step;
  final int startedAfterSeq;
  final SplayTreeMap<int, _DraftBlock> blocks = SplayTreeMap();
  int nextIndex = 0;
  bool streaming = true;
  String _cachedText = '';
  String _cachedReasoning = '';
  bool _textDirty = false;
  bool _reasoningDirty = false;

  bool apply(StreamChunk chunk) {
    switch (chunk) {
      case BlockStartChunk(:final blockIndex, :final blockType):
        final previous = blocks[blockIndex];
        blocks[blockIndex] = _DraftBlock(blockType);
        if (previous != null) {
          _textDirty = true;
          _reasoningDirty = true;
          return true;
        }
        return blockType == 'tool-call';
      case TextDeltaChunk(:final blockIndex, :final text):
        final block = blocks[blockIndex] ??= _DraftBlock('text');
        if (text.isEmpty) return false;
        block.text.write(text);
        if (block.type == 'reasoning') {
          _reasoningDirty = true;
        } else if (block.type == 'tool-call') {
          block.cachedTool = null;
        } else {
          _textDirty = true;
        }
        return true;
      case ReasoningDeltaChunk(:final blockIndex, :final text):
        final block = blocks[blockIndex] ??= _DraftBlock('reasoning');
        if (text.isEmpty) return false;
        block.text.write(text);
        if (block.type == 'text') {
          _textDirty = true;
        } else if (block.type == 'tool-call') {
          block.cachedTool = null;
        } else {
          _reasoningDirty = true;
        }
        return true;
      case ToolCallDeltaChunk(:final blockIndex, :final id, :final name, :final argumentsDelta):
        final block = blocks[blockIndex] ??= _DraftBlock('tool-call');
        block
          ..toolId = id
          ..toolName = name ?? block.toolName
          ..text.write(argumentsDelta)
          ..cachedTool = null;
        if (block.type == 'text') _textDirty = true;
        if (block.type == 'reasoning') _reasoningDirty = true;
        return true;
      case BlockEndChunk(:final blockIndex, :final block):
        final entry = blocks[blockIndex] ??= _DraftBlock('unknown');
        final previousFinished = entry.finished;
        entry
          ..finished = block
          ..cachedTool = null;
        if (block is TextPart || entry.type == 'text' || previousFinished is TextPart) _textDirty = true;
        if (block is ReasoningPart || entry.type == 'reasoning' || previousFinished is ReasoningPart) {
          _reasoningDirty = true;
        }
        return true;
      case FinishChunk():
        final changed = streaming;
        streaming = false;
        return changed;
      default:
        return false;
    }
  }

  String get rowKey => 'm$turn.$step';

  String _resolveText() {
    if (!_textDirty) return _cachedText;
    _textDirty = false;
    String? single;
    StringBuffer? multi;
    for (final block in blocks.values) {
      final finished = block.finished;
      final String? chunk;
      if (finished is TextPart) {
        chunk = finished.text;
      } else if (finished is ReasoningPart || finished is ToolCallPart) {
        continue;
      } else if (block.type == 'text') {
        chunk = block.text.isEmpty ? null : block.text.toString();
      } else {
        continue;
      }
      if (chunk == null || chunk.isEmpty) continue;
      if (multi != null) {
        multi.write(chunk);
      } else if (single == null) {
        single = chunk;
      } else {
        multi = StringBuffer(single)..write(chunk);
      }
    }
    return _cachedText = multi?.toString() ?? single ?? '';
  }

  String _resolveReasoning() {
    if (!_reasoningDirty) return _cachedReasoning;
    _reasoningDirty = false;
    String? single;
    StringBuffer? multi;
    for (final block in blocks.values) {
      final finished = block.finished;
      final String? chunk;
      if (finished is ReasoningPart) {
        chunk = finished.text;
      } else if (finished is TextPart || finished is ToolCallPart) {
        continue;
      } else if (block.type == 'reasoning') {
        chunk = block.text.isEmpty ? null : block.text.toString();
      } else {
        continue;
      }
      if (chunk == null || chunk.isEmpty) continue;
      if (multi != null) {
        multi.write(chunk);
      } else if (single == null) {
        single = chunk;
      } else {
        multi = StringBuffer(single)..write(chunk);
      }
    }
    return _cachedReasoning = multi?.toString() ?? single ?? '';
  }

  List<ChatItem> items({required bool useRowKey}) {
    final text = _resolveText();
    final reasoning = _resolveReasoning();
    List<ChatItem>? out;
    if (text.isNotEmpty || reasoning.isNotEmpty) {
      out = [
        AssistantChatItem(
          id: 'd$attemptId',
          rowKey: useRowKey ? rowKey : null,
          text: text,
          reasoning: reasoning,
          streaming: streaming,
        ),
      ];
    }
    var toolOrdinal = 0;
    for (final block in blocks.values) {
      final finished = block.finished;
      if (finished is ToolCallPart) {
        final tool = block.cachedTool ??= ToolChatItem(
          callId: finished.id,
          name: finished.name,
          arguments: finished.arguments,
          status: ToolStatus.running,
        );
        (out ??= []).add(tool);
        toolOrdinal++;
      } else if (finished is! TextPart && finished is! ReasoningPart && block.type == 'tool-call') {
        var tool = block.cachedTool;
        if (tool == null || (block.toolId == null && block.cachedToolOrdinal != toolOrdinal)) {
          tool = ToolChatItem(
            callId: block.toolId ?? '$attemptId#$toolOrdinal',
            name: block.toolName ?? '',
            arguments: block.text.toString(),
            status: ToolStatus.streaming,
          );
          block.cachedTool = tool;
          block.cachedToolOrdinal = toolOrdinal;
        }
        (out ??= []).add(tool);
        toolOrdinal++;
      }
    }
    return out ?? const [];
  }
}

/// One prompt waiting in the agent inbox.
class QueuedPrompt {
  const QueuedPrompt(this.message, {required this.steering});

  final Message message;

  /// In `next-step` (joins the running turn) rather than `next-turn`.
  final bool steering;

  /// Inbox item id, for `session/updateQueue`.
  String get id => message.id;

  /// The client `requestId` it was sent with, when sent by a client.
  String? get requestId => message.source.requestId;
  String get text => message.text;
}

// =============================================================================
// Turn traces: where one turn's time went
// =============================================================================

/// What one [TraceSpan] of a turn was spent on.
enum TraceKind {
  /// One model request: from the step's start to its committed message
  /// (retries included).
  model,

  /// A dispatched tool call, from `tool/call` (or from the approval answer
  /// that let it run) to `tool/result`.
  tool,

  /// The turn waits for the person to answer an approval prompt.
  approval,

  /// The turn waits for the person to answer an `ask_user_question` call.
  question,
}

/// Token use summed over model requests (DSH reports uncached input apart
/// from cache reads and writes; billed input is all three).
class TraceUsage {
  const TraceUsage({
    this.uncachedInput = 0,
    this.cacheRead = 0,
    this.cacheWrite = 0,
    this.output = 0,
    this.reasoning = 0,
    this.requests = 0,
  });

  static const zero = TraceUsage();

  final int uncachedInput;
  final int cacheRead;
  final int cacheWrite;
  final int output;

  /// Part of [output] the model spent reasoning, when the provider reports it.
  final int reasoning;

  /// Requests that reported usage.
  final int requests;

  int get input => uncachedInput + cacheRead + cacheWrite;
  int get total => input + output;
  bool get isEmpty => requests == 0;

  /// Share of input served from the provider's prompt cache.
  double? get cacheHitRate => input == 0 ? null : cacheRead / input;

  TraceUsage add(TokenUsage? usage) {
    if (usage == null) return this;
    return TraceUsage(
      uncachedInput: uncachedInput + usage.inputTokens,
      cacheRead: cacheRead + (usage.cacheReadTokens ?? 0),
      cacheWrite: cacheWrite + (usage.cacheWriteTokens ?? 0),
      output: output + usage.outputTokens,
      reasoning: reasoning + (usage.reasoningTokens ?? 0),
      requests: requests + 1,
    );
  }

  TraceUsage operator +(TraceUsage other) => TraceUsage(
    uncachedInput: uncachedInput + other.uncachedInput,
    cacheRead: cacheRead + other.cacheRead,
    cacheWrite: cacheWrite + other.cacheWrite,
    output: output + other.output,
    reasoning: reasoning + other.reasoning,
    requests: requests + other.requests,
  );
}

/// One timed span of a turn. Times are the Host's durable event timestamps;
/// [end] is null while the span is still going on (nothing is invented for
/// work in progress).
class TraceSpan {
  const TraceSpan({
    required this.kind,
    required this.step,
    required this.seq,
    required this.start,
    this.end,
    this.cutShort = false,
    this.usage,
    this.provider,
    this.model,
    this.firstToken,
    this.lastToken,
    this.retries = 0,
    this.retryFailures = const [],
    this.hasText = false,
    this.hasReasoning = false,
    this.toolCalls = 0,
    this.interrupted = false,
    this.callId,
    this.toolName,
    this.arguments,
    this.dispatched,
    this.failed = false,
    this.outcome,
  });

  final TraceKind kind;

  /// DSH step number (one model request plus the tool calls it made).
  final int step;

  /// The event that names the span: `assistant/message` (model; -1 while the
  /// request is in flight), `tool/call` (tool, question), `approval/asked`.
  final int seq;
  final DateTime start;
  final DateTime? end;

  /// Ended by the turn ending (cancelled, failed), not by its own event.
  final bool cutShort;

  // --- model requests ---
  final TokenUsage? usage;
  final String? provider;
  final String? model;

  /// First streamed token (earlier failed attempts included), when recorded.
  final DateTime? firstToken;

  /// Last streamed token, when recorded.
  final DateTime? lastToken;
  final int retries;
  final List<String> retryFailures;
  final bool hasText;
  final bool hasReasoning;

  /// Tool calls the message asked for.
  final int toolCalls;

  /// The message was cut off by a cancel.
  final bool interrupted;

  // --- tool calls, questions, approvals ---
  final String? callId;
  final String? toolName;

  /// Raw JSON arguments of the call.
  final String? arguments;

  /// When the call was dispatched; [start] is later when it waited for an
  /// approval first.
  final DateTime? dispatched;

  /// The result was an error.
  final bool failed;

  /// Approvals: the answer. Tools: the answer that let them run (or not).
  final ApprovalOutcome? outcome;

  bool get open => end == null;

  /// Waiting for the person rather than for the agent.
  bool get waiting => kind == TraceKind.approval || kind == TraceKind.question;
  Duration? get duration => end?.difference(start);

  /// Time to first token: step start to the first streamed token.
  Duration? get ttft {
    final first = firstToken;
    if (kind != TraceKind.model || first == null) return null;
    final value = first.difference(start);
    return value.isNegative ? null : value;
  }

  /// First token to the committed message (the official trajectory view's
  /// "decoding": TTFT plus decoding is the request's whole time).
  Duration? get decoding {
    final first = firstToken;
    final last = end ?? lastToken;
    if (kind != TraceKind.model || first == null || last == null) return null;
    final value = last.difference(first);
    return value.isNegative ? null : value;
  }

  /// Output tokens per second while decoding; null when not measurable.
  double? get tokensPerSecond {
    final output = usage?.outputTokens;
    final decoding = this.decoding;
    if (output == null || output <= 0 || decoding == null || decoding.inMilliseconds < 200) {
      return null;
    }
    return output / (decoding.inMilliseconds / 1000);
  }
}

/// One turn (`turn/start` … `turn/end`) folded into timed [spans].
class TurnTrace {
  TurnTrace({
    required this.turn,
    required this.startSeq,
    required this.start,
    required this.spans,
    this.endSeq,
    this.end,
    this.endReason,
  });

  final int turn;
  final int startSeq;
  final DateTime start;

  /// `turn/end`; null while the turn runs.
  final int? endSeq;
  final DateTime? end;
  final TurnEndReason? endReason;

  /// In start order (ties by seq).
  final List<TraceSpan> spans;

  bool get running => end == null;
  Duration? get duration => end?.difference(start);

  /// Model requests made (DSH steps that reached the model).
  late final int steps = spans.where((s) => s.kind == TraceKind.model && s.seq >= 0).length;

  late final TraceUsage usage = spans.fold(TraceUsage.zero, (sum, s) => sum.add(s.usage));

  /// Time to first token of the turn's first model request, when recorded.
  late final Duration? ttft = spans.where((s) => s.kind == TraceKind.model).firstOrNull?.ttft;

  /// The span still going on (the latest one), while the turn runs.
  TraceSpan? get current => running ? spans.lastWhereOrNull((s) => s.open) : null;

  /// Summed durations of closed spans by kind (spans may overlap when tools
  /// run concurrently, so the parts can exceed the turn's duration).
  late final Duration modelTime = _sum((s) => s.kind == TraceKind.model);
  late final Duration toolTime = _sum((s) => s.kind == TraceKind.tool);
  late final Duration waitTime = _sum((s) => s.waiting);

  Duration _sum(bool Function(TraceSpan) test) =>
      spans.where((s) => test(s) && !s.open).fold(Duration.zero, (sum, s) => sum + s.duration!);

  /// The model of the turn's last request (`provider`, `model`).
  ({String? provider, String? model}) get lastModel {
    for (final span in spans.reversed) {
      if (span.kind == TraceKind.model && span.model != null) {
        return (provider: span.provider, model: span.model);
      }
    }
    return (provider: null, model: null);
  }
}

extension<T> on Iterable<T> {
  T? lastWhereOrNull(bool Function(T) test) {
    T? found;
    for (final value in this) {
      if (test(value)) found = value;
    }
    return found;
  }
}

/// Folds durable session events into one [TurnTrace] per turn, oldest first.
///
/// - A model span runs from `step/start` (else from the previous boundary:
///   turn start, last tool result, last message) to its `assistant/message`;
///   TTFT comes from the timed stream stored with the message, as in the
///   official trajectory view (step start to first token, earlier failed
///   attempts included).
/// - A tool span runs from `tool/call` to `tool/result`; when the call waited
///   for an approval, the wait is its own [TraceKind.approval] span and the
///   tool span starts at the answer.
/// - `ask_user_question` calls are [TraceKind.question] spans.
/// - Turns whose `turn/start` is not loaded are skipped (no honest start).
/// - While a turn runs, unfinished work is an open span; when nothing is
///   dispatched the model is being asked, so an open model span from the
///   last boundary stands for it.
///
/// [reuse]: earlier traces; finished turns with the same start and end are
/// returned as the same instance (durable events never change).
List<TurnTrace> traceTurns(Iterable<SessionLogEvent> events, {List<TurnTrace> reuse = const []}) {
  final finished = {
    for (final trace in reuse)
      if (!trace.running) trace.startSeq: trace,
  };
  final out = <TurnTrace>[];
  _TurnTracer? current;
  int? skipThrough;
  for (final event in events) {
    if (skipThrough != null) {
      if (event.seq <= skipThrough) continue;
      skipThrough = null;
    }
    if (event is TurnStartedEvent) {
      if (current != null) out.add(current.finish(null, current.lastSeen));
      final known = finished[event.seq];
      if (known != null && known.endSeq != null) {
        out.add(known);
        skipThrough = known.endSeq;
        current = null;
        continue;
      }
      current = _TurnTracer(event.turn, event.seq, event.time);
      continue;
    }
    final tracer = current;
    if (tracer == null) continue;
    if (event is TurnEndedEvent) {
      out.add(tracer.finish(event, event.time));
      current = null;
      continue;
    }
    tracer.apply(event);
  }
  if (current != null) out.add(current.running());
  return out;
}

class _OpenTool {
  _OpenTool(this.event) : start = event.time;
  final ToolCallEvent event;
  DateTime start;
  ApprovalOutcome? outcome;
  bool waiting = false;
}

class _OpenApproval {
  _OpenApproval(this.event);
  final ApprovalAskedEvent event;
}

class _TurnTracer {
  _TurnTracer(this.turn, this.startSeq, this.start) : boundary = start, lastSeen = start;

  final int turn;
  final int startSeq;
  final DateTime start;

  /// Latest moment the agent was between two pieces of work.
  DateTime boundary;

  /// Time of the latest event of the turn.
  DateTime lastSeen;
  int lastStep = 0;
  final List<TraceSpan> spans = [];
  final Map<int, DateTime> stepStarts = {};
  final Map<int, DateTime> attemptFirstToken = {};
  final Map<int, List<String>> retries = {};
  final Map<String, _OpenTool> tools = {};
  final Map<String, _OpenApproval> approvals = {};

  void apply(SessionLogEvent event) {
    if (event.time.isAfter(lastSeen)) lastSeen = event.time;
    switch (event) {
      case StepStartedEvent(:final step):
        stepStarts[step] = event.time;
        if (step > lastStep) lastStep = step;
      case AssistantAttemptEvent(:final step):
        final first = event.streamBounds.first;
        if (first != null) {
          final known = attemptFirstToken[step];
          if (known == null || first.isBefore(known)) attemptFirstToken[step] = first;
        }
      case LlmRetryEvent(:final step, :final failure):
        (retries[step] ??= []).add(failure?.message ?? '');
      case AssistantMessageEvent(:final step, :final message):
        if (step > lastStep) lastStep = step;
        final bounds = event.streamBounds;
        var first = bounds.first;
        final attempt = attemptFirstToken.remove(step);
        if (attempt != null && (first == null || attempt.isBefore(first))) first = attempt;
        final failures = retries.remove(step) ?? const [];
        spans.add(
          TraceSpan(
            kind: TraceKind.model,
            step: step,
            seq: event.seq,
            start: stepStarts.remove(step) ?? boundary,
            end: event.time,
            usage: event.usage,
            provider: message.source.provider,
            model: message.source.model,
            firstToken: first,
            lastToken: bounds.last,
            retries: failures.length,
            retryFailures: List.unmodifiable(failures.where((f) => f.isNotEmpty)),
            hasText: message.parts.any((p) => p is TextPart && p.text.trim().isNotEmpty),
            hasReasoning: message.parts.any((p) => p is ReasoningPart && p.text.trim().isNotEmpty),
            toolCalls: message.parts.whereType<ToolCallPart>().length,
            interrupted: event.interrupted,
          ),
        );
        boundary = event.time;
      case ToolCallEvent(:final callId):
        tools[callId] = _OpenTool(event);
      case ApprovalAskedEvent(:final callId):
        approvals[event.approvalId] = _OpenApproval(event);
        if (callId != null) tools[callId]?.waiting = true;
      case ApprovalDecidedEvent(:final approvalId, :final outcome):
        final asked = approvals.remove(approvalId);
        if (asked == null) break;
        spans.add(_approvalSpan(asked, event.time, outcome: outcome));
        final tool = tools[asked.event.callId];
        if (tool != null) {
          tool
            ..start = event.time
            ..outcome = outcome
            ..waiting = false;
        }
      case ToolResultEvent(:final callId):
        final tool = tools.remove(callId);
        if (tool == null) break;
        for (final entry in approvals.entries.toList()) {
          if (entry.value.event.callId == callId) {
            spans.add(_approvalSpan(entry.value, event.time, cutShort: true));
            approvals.remove(entry.key);
          }
        }
        spans.add(_toolSpan(tool, end: event.time, failed: event.isError));
        boundary = event.time;
      case StepEndedEvent() || UserMessageEvent():
        if (event.time.isAfter(boundary)) boundary = event.time;
      default:
        break;
    }
  }

  TraceSpan _approvalSpan(_OpenApproval asked, DateTime? end, {ApprovalOutcome? outcome, bool cutShort = false}) =>
      TraceSpan(
        kind: TraceKind.approval,
        step: tools[asked.event.callId]?.event.step ?? lastStep,
        seq: asked.event.seq,
        start: asked.event.time,
        end: end,
        cutShort: cutShort,
        callId: asked.event.callId,
        toolName: asked.event.toolName,
        arguments: tools[asked.event.callId]?.event.arguments,
        outcome: outcome,
      );

  TraceSpan _toolSpan(_OpenTool tool, {DateTime? end, bool failed = false, bool cutShort = false}) {
    final call = tool.event;
    return TraceSpan(
      kind: call.name == 'ask_user_question' ? TraceKind.question : TraceKind.tool,
      step: call.step,
      seq: call.seq,
      start: tool.start,
      end: end,
      cutShort: cutShort,
      callId: call.callId,
      toolName: call.name,
      arguments: call.arguments,
      dispatched: call.time,
      failed: failed,
      outcome: tool.outcome,
    );
  }

  /// Closes everything still open at [time] (the turn ended, or a new turn
  /// started without a `turn/end`: the Host went away).
  TurnTrace finish(TurnEndedEvent? event, DateTime time) {
    final all = [
      ...spans,
      for (final asked in approvals.values) _approvalSpan(asked, time, cutShort: true),
      for (final tool in tools.values)
        if (!tool.waiting) _toolSpan(tool, end: time, cutShort: true),
      if (stepStarts.isNotEmpty)
        for (final MapEntry(key: step, value: start) in stepStarts.entries)
          TraceSpan(kind: TraceKind.model, step: step, seq: -1, start: start, end: time, cutShort: true),
    ];
    return TurnTrace(
      turn: turn,
      startSeq: startSeq,
      start: start,
      endSeq: event?.seq,
      end: time,
      endReason: event?.reason ?? const TurnEndReason('interrupted'),
      spans: _ordered(all),
    );
  }

  /// The turn still runs: open spans for what is in flight.
  TurnTrace running() {
    final open = <TraceSpan>[
      for (final asked in approvals.values) _approvalSpan(asked, null),
      for (final tool in tools.values)
        if (!tool.waiting) _toolSpan(tool),
    ];
    if (stepStarts.isNotEmpty) {
      for (final MapEntry(key: step, value: start) in stepStarts.entries) {
        open.add(_inFlight(step, start));
      }
    } else if (open.isEmpty) {
      // Nothing dispatched and no step marker: the model is being asked.
      open.add(_inFlight(lastStep + 1, boundary));
    }
    return TurnTrace(turn: turn, startSeq: startSeq, start: start, spans: _ordered([...spans, ...open]));
  }

  /// A model request still in flight (retries so far included).
  TraceSpan _inFlight(int step, DateTime start) {
    final failures = retries[step] ?? const <String>[];
    return TraceSpan(
      kind: TraceKind.model,
      step: step,
      seq: -1,
      start: start,
      firstToken: attemptFirstToken[step],
      retries: failures.length,
      retryFailures: List.unmodifiable(failures.where((f) => f.isNotEmpty)),
    );
  }

  static List<TraceSpan> _ordered(List<TraceSpan> spans) {
    final sorted = [...spans]
      ..sort((a, b) {
        final byStart = a.start.compareTo(b.start);
        if (byStart != 0) return byStart;
        // An open model request (seq -1) follows what closed at the same time.
        final aSeq = a.seq < 0 ? 1 << 62 : a.seq;
        final bSeq = b.seq < 0 ? 1 << 62 : b.seq;
        return aSeq.compareTo(bSeq);
      });
    return List.unmodifiable(sorted);
  }
}
