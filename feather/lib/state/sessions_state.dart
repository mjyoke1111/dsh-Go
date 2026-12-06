import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../runtime/runtime_controller.dart';
import 'connection_state.dart';

/// Immutable snapshot of the active host's session list and search filter.
///
/// Lazily memoizes [filteredSessions] and [groupedSessions] (keyed by local
/// calendar day so midnight boundaries stay accurate) to avoid redundant list
/// allocations and scans across drawer rebuilds.
class SessionsState {
  SessionsState({
    this.sessions = const [],
    this.loading = false,
    this.error,
    this.searchQuery = '',
  });

  final List<SessionSummary> sessions;
  final bool loading;
  final String? error;
  final String searchQuery;

  List<SessionSummary>? _cachedFiltered;
  Map<String, List<SessionSummary>>? _cachedGrouped;
  int? _cachedGroupedDayKey;

  List<SessionSummary> get filteredSessions {
    final existing = _cachedFiltered;
    if (existing != null) return existing;

    final query = searchQuery.trim().toLowerCase();
    if (query.isEmpty) {
      return _cachedFiltered = sessions;
    }
    return _cachedFiltered = List<SessionSummary>.unmodifiable([
      for (final session in sessions)
        if ((session.title?.toLowerCase().contains(query) ?? false) ||
            (session.cwd?.toLowerCase().contains(query) ?? false) ||
            session.sessionId.toLowerCase().contains(query))
          session,
    ]);
  }

  /// Sessions grouped into `Today`, `Yesterday`, `Previous 7 days`, and `Older`.
  Map<String, List<SessionSummary>> get groupedSessions {
    final now = DateTime.now();
    final dayKey = now.year * 10000 + now.month * 100 + now.day;
    final existing = _cachedGrouped;
    if (existing != null && _cachedGroupedDayKey == dayKey) {
      return existing;
    }

    final todayStart = DateTime(now.year, now.month, now.day);
    final yesterdayStart = todayStart.subtract(const Duration(days: 1));
    final weekStart = todayStart.subtract(const Duration(days: 7));

    final today = <SessionSummary>[];
    final yesterday = <SessionSummary>[];
    final previous7Days = <SessionSummary>[];
    final older = <SessionSummary>[];

    for (final session in filteredSessions) {
      final localTime = session.updatedAt.toLocal();
      if (!localTime.isBefore(todayStart)) {
        today.add(session);
      } else if (!localTime.isBefore(yesterdayStart)) {
        yesterday.add(session);
      } else if (!localTime.isBefore(weekStart)) {
        previous7Days.add(session);
      } else {
        older.add(session);
      }
    }

    _cachedGroupedDayKey = dayKey;
    return _cachedGrouped = Map<String, List<SessionSummary>>.unmodifiable({
      if (today.isNotEmpty) 'Today': List<SessionSummary>.unmodifiable(today),
      if (yesterday.isNotEmpty) 'Yesterday': List<SessionSummary>.unmodifiable(yesterday),
      if (previous7Days.isNotEmpty) 'Previous 7 days': List<SessionSummary>.unmodifiable(previous7Days),
      if (older.isNotEmpty) 'Older': List<SessionSummary>.unmodifiable(older),
    });
  }

  SessionsState copyWith({
    List<SessionSummary>? sessions,
    bool? loading,
    String? error,
    bool clearError = false,
    String? searchQuery,
  }) {
    return SessionsState(
      sessions: sessions ?? this.sessions,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      searchQuery: searchQuery ?? this.searchQuery,
    );
  }
}

/// Currently selected session id (`null` means the empty new-chat landing state).
class ActiveSessionIdController extends Notifier<String?> {
  @override
  String? build() => null;

  void select(String? sessionId) {
    state = sessionId;
  }
}

final activeSessionIdProvider = NotifierProvider<ActiveSessionIdController, String?>(
  ActiveSessionIdController.new,
);

/// Manages the active host's session list with live `$events` updates.
class SessionsController extends Notifier<SessionsState> {
  int _generation = 0;
  DshClient? _boundClient;
  StreamSubscription<HostEvent>? _hostEventsSub;
  StreamSubscription<WorkspaceUpdate>? _workspacesSub;
  final Set<String> _archivedIds = {};

  @override
  SessionsState build() {
    final initialConnection = ref.read(connectionProvider);

    ref.listen<FeatherConnectionState>(connectionProvider, (previous, next) {
      final hostChanged = previous != null && previous.host.id != next.host.id;
      if (hostChanged) {
        ref.read(activeSessionIdProvider.notifier).select(null);
      }

      final nextClient = next.isConnected ? next.client : null;
      if (identical(nextClient, _boundClient)) return;

      _bindClient(nextClient, resetSearch: hostChanged);
    });

    ref.onDispose(() {
      _generation++;
      _unbindClient();
    });

    if (initialConnection.isConnected && initialConnection.client != null) {
      final client = initialConnection.client!;
      _boundClient = client;
      _subscribe(client, _generation);
      Future<void>.microtask(() {
        if (!ref.mounted) return;
        unawaited(refresh());
      });
      return SessionsState(loading: true);
    }

    return SessionsState();
  }

  void _bindClient(DshClient? client, {bool resetSearch = false}) {
    final gen = ++_generation;
    _unbindClient();
    _boundClient = client;
    _archivedIds.clear();

    if (client == null) {
      state = SessionsState(searchQuery: resetSearch ? '' : state.searchQuery);
      return;
    }

    state = SessionsState(
      loading: true,
      searchQuery: resetSearch ? '' : state.searchQuery,
    );
    _subscribe(client, gen);
    unawaited(refresh());
  }

  void _unbindClient() {
    final hostSub = _hostEventsSub;
    final workspaceSub = _workspacesSub;
    _hostEventsSub = null;
    _workspacesSub = null;
    _boundClient = null;
    if (hostSub != null) unawaited(hostSub.cancel());
    if (workspaceSub != null) unawaited(workspaceSub.cancel());
  }

  void _subscribe(DshClient client, int gen) {
    _hostEventsSub = client.mux.hostEvents.listen(
      (event) {
        if (!ref.mounted || gen != _generation) return;
        _handleHostEvent(event);
      },
      onError: (Object _) {},
    );

    _workspacesSub = client.watchWorkspaces().listen(
      (update) {
        if (!ref.mounted || gen != _generation) return;
        switch (update) {
          case WorkspaceBaseline(:final archivedSessionIds):
            _applyArchivedIds(archivedSessionIds);
          case WorkspaceArchivedUpdate(:final archivedSessionIds):
            _applyArchivedIds(archivedSessionIds);
          default:
            break;
        }
      },
      onError: (Object _) {},
    );
  }

  void _applyArchivedIds(List<String> archivedIds) {
    _archivedIds
      ..clear()
      ..addAll(archivedIds);
    if (_archivedIds.isEmpty || state.sessions.isEmpty) return;
    final filtered = [
      for (final session in state.sessions)
        if (!_archivedIds.contains(session.sessionId)) session,
    ];
    if (filtered.length != state.sessions.length) {
      state = state.copyWith(sessions: List<SessionSummary>.unmodifiable(filtered));
    }
  }

  void _handleHostEvent(HostEvent event) {
    switch (event) {
      case SessionAddedEvent(:final summary):
        if (summary.isSubagent || _archivedIds.contains(summary.sessionId)) return;
        _upsertSession(summary);
      case SessionRemovedEvent(:final sessionId):
        _removeLocalSession(sessionId);
      case SessionStatusEvent(:final sessionId, :final running):
        _updateSession(sessionId, (existing) => existing.copyWith(running: running));
      case SessionActivityEvent(:final sessionId, :final updatedAt):
        _updateSession(sessionId, (existing) => existing.copyWith(updatedAt: updatedAt), resort: true);
      case HostReadyEvent():
        unawaited(refresh());
      default:
        break;
    }
  }

  Future<void> refresh() async {
    final client = _boundClient ?? (ref.read(connectionProvider).isConnected ? ref.read(connectionProvider).client : null);
    if (client == null) return;
    final gen = _generation;

    state = state.copyWith(loading: true, clearError: true);
    try {
      final raw = await client.listSessions();
      if (!ref.mounted || gen != _generation) return;

      final visible = [
        for (final session in raw)
          if (!session.isSubagent && !_archivedIds.contains(session.sessionId)) session,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

      state = state.copyWith(
        sessions: List<SessionSummary>.unmodifiable(visible),
        loading: false,
        clearError: true,
      );
    } on Object catch (error) {
      if (!ref.mounted || gen != _generation) return;
      state = state.copyWith(
        loading: false,
        error: error is DshException ? error.message : error.toString(),
      );
    }
  }

  void setSearchQuery(String query) {
    if (state.searchQuery == query) return;
    state = state.copyWith(searchQuery: query);
  }

  Future<SessionSummary?> createSession({String? cwd}) async {
    final conn = ref.read(connectionProvider);
    final client = conn.client;
    if (client == null) return null;

    var effectiveCwd = cwd;
    if (effectiveCwd == null && conn.host.isLocal) {
      final localDir = ref.read(runtimeStatusProvider).workspaceDir;
      if (localDir != null && localDir.isNotEmpty) {
        effectiveCwd = localDir;
      }
    }

    try {
      final created = await client.createSession(cwd: effectiveCwd);
      if (!ref.mounted) return null;

      final summary = SessionSummary(
        sessionId: created.sessionId,
        updatedAt: DateTime.now(),
        running: false,
        blank: true,
        agentAvailable: true,
        cwd: effectiveCwd,
      );
      _upsertSession(summary);
      ref.read(activeSessionIdProvider.notifier).select(created.sessionId);
      return summary;
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: error is DshException ? error.message : error.toString());
      }
      return null;
    }
  }

  Future<void> renameSession(String id, String title) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;
    final trimmed = title.trim();
    if (trimmed.isEmpty) return;

    try {
      final savedTitle = await client.renameSession(id, trimmed);
      if (!ref.mounted) return;
      updateLocalTitle(id, savedTitle);
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: error is DshException ? error.message : error.toString());
      }
    }
  }

  Future<void> deleteOrArchiveSession(String id) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;

    try {
      var deletedPermanently = false;
      try {
        if (await client.supportsSessionDeletion()) {
          await client.deleteSessionPermanently(id);
          deletedPermanently = true;
        }
      } on Object {
        deletedPermanently = false;
      }

      if (!deletedPermanently) {
        final archived = await client.archiveSession(id, stopActivity: true);
        _archivedIds
          ..addAll(archived)
          ..add(id);
      }

      if (!ref.mounted) return;
      _removeLocalSession(id);
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: error is DshException ? error.message : error.toString());
      }
    }
  }

  /// Updates the cached title for [id] when live session events rename it.
  void updateLocalTitle(String id, String title) {
    _updateSession(
      id,
      (existing) => existing.copyWith(
        projections: existing.projections.withValue('title', title, existing.projections.asOfSeq + 1),
      ),
    );
  }

  void _upsertSession(SessionSummary summary) {
    final list = [...state.sessions];
    final index = list.indexWhere((s) => s.sessionId == summary.sessionId);
    final SessionSummary merged;
    if (index >= 0) {
      final existing = list[index];
      merged = summary.title == null && existing.title != null
          ? summary.copyWith(projections: existing.projections, projectionsKind: existing.projectionsKind)
          : summary;
      list.removeAt(index);
    } else {
      merged = summary;
    }
    _insertDescending(list, merged);
    state = state.copyWith(sessions: List<SessionSummary>.unmodifiable(list));
  }

  void _updateSession(
    String sessionId,
    SessionSummary Function(SessionSummary existing) transform, {
    bool resort = false,
  }) {
    final index = state.sessions.indexWhere((s) => s.sessionId == sessionId);
    if (index < 0) return;
    final list = [...state.sessions];
    final updated = transform(list[index]);
    if (resort) {
      list.removeAt(index);
      _insertDescending(list, updated);
    } else {
      list[index] = updated;
    }
    state = state.copyWith(sessions: List<SessionSummary>.unmodifiable(list));
  }

  /// Inserts [item] into an already newest-first list in O(N) without sorting
  /// the entire list (O(1) fast-path when [item] is the most recently active).
  static void _insertDescending(List<SessionSummary> list, SessionSummary item) {
    if (list.isEmpty || !item.updatedAt.isBefore(list.first.updatedAt)) {
      list.insert(0, item);
      return;
    }
    var lo = 0;
    var hi = list.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (item.updatedAt.isAfter(list[mid].updatedAt)) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    list.insert(lo, item);
  }

  void _removeLocalSession(String sessionId) {
    final next = [
      for (final session in state.sessions)
        if (session.sessionId != sessionId) session,
    ];
    if (next.length != state.sessions.length) {
      state = state.copyWith(sessions: List<SessionSummary>.unmodifiable(next));
    }
    if (ref.read(activeSessionIdProvider) == sessionId) {
      ref.read(activeSessionIdProvider.notifier).select(null);
    }
  }
}

final sessionsProvider = NotifierProvider<SessionsController, SessionsState>(SessionsController.new);
