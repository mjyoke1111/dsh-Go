import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../runtime/runtime_controller.dart';
import 'chat_state.dart'
    show
        loadCachedPreviewSnippets,
        markPreviewSessionsDeleted,
        removeCachedPreviewSnippet,
        removeCachedPreviewSnippets;
import 'connection_state.dart';
import 'hosts_state.dart';
import 'shared_prefs_provider.dart';

const String _kSessionsCacheKeyPrefix = 'feather.cache.sessions.v1.';
const String _kLastActiveSessionKeyPrefix = 'feather.last_active_session.v1.';
const String _kPinnedSessionsKeyPrefix = 'feather.pinned_sessions.v1.';
const int _kMaxCachedSessions = 40;
const Duration _kCacheSaveDebounce = Duration(milliseconds: 450);

/// Filter applied to the sessions drawer list.
enum SessionFilter { all, pinned, running }

String _sessionsCacheKey(String hostId) => '$_kSessionsCacheKeyPrefix$hostId';
String _lastActiveSessionKey(String hostId) => '$_kLastActiveSessionKeyPrefix$hostId';
String _pinnedSessionsKey(String hostId) => '$_kPinnedSessionsKeyPrefix$hostId';

Set<String> _readPinnedSessions(SharedPreferences? prefs, String hostId) {
  if (prefs == null || hostId.isEmpty) return const <String>{};
  final raw = prefs.get(_pinnedSessionsKey(hostId));
  if (raw == null) return const <String>{};
  final result = <String>{};
  if (raw is String) {
    if (raw.isEmpty) return const <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List<Object?>) {
        for (final entry in decoded) {
          if (entry is String && entry.trim().isNotEmpty) {
            result.add(entry.trim());
          }
        }
      }
    } on Object {
      return const <String>{};
    }
  } else if (raw is List<Object?>) {
    for (final entry in raw) {
      if (entry is String && entry.trim().isNotEmpty) {
        result.add(entry.trim());
      }
    }
  }
  if (result.isEmpty) return const <String>{};
  return Set<String>.unmodifiable(result);
}

SharedPreferences? _tryReadSharedPrefs(Ref ref) {
  try {
    return ref.read(sharedPreferencesProvider);
  } on Object {
    return null;
  }
}

String _tryReadActiveHostId(Ref ref) {
  try {
    return ref.read(hostsProvider).activeHost.id;
  } on Object {
    return HostProfile.localId;
  }
}

({List<SessionSummary> sessions, String? lastActiveSessionId}) _readSessionsCache(
  SharedPreferences? prefs,
  String hostId,
) {
  if (prefs == null || hostId.isEmpty) {
    return (sessions: const <SessionSummary>[], lastActiveSessionId: null);
  }
  final raw = prefs.getString(_sessionsCacheKey(hostId));
  if (raw == null || raw.isEmpty) {
    return (sessions: const <SessionSummary>[], lastActiveSessionId: null);
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<Object?, Object?>) {
      return (sessions: const <SessionSummary>[], lastActiveSessionId: null);
    }
    final rawLast = decoded['lastActiveSessionId'];
    final lastActive = rawLast is String && rawLast.trim().isNotEmpty ? rawLast.trim() : null;
    final rawList = decoded['sessions'];
    final sessions = <SessionSummary>[];
    if (rawList is List<Object?>) {
      for (final item in rawList) {
        if (sessions.length >= _kMaxCachedSessions) break;
        if (item is! Map<Object?, Object?>) continue;
        final id = item['sessionId'];
        if (id is! String || id.isEmpty) continue;
        final updatedMs = item['updatedAt'];
        final updatedAt = updatedMs is num
            ? DateTime.fromMillisecondsSinceEpoch(updatedMs.toInt())
            : DateTime.fromMillisecondsSinceEpoch(0);
        final title = item['title'] is String ? item['title'] as String : null;
        final cwd = item['cwd'] is String ? item['cwd'] as String : null;
        final projections = (title != null && title.isNotEmpty)
            ? SessionProjections(0, {'title': title})
            : SessionProjections.empty;
        sessions.add(
          SessionSummary(
            sessionId: id,
            updatedAt: updatedAt,
            running: false,
            blank: item['blank'] == true,
            agentAvailable: item['agentAvailable'] == true,
            cwd: cwd,
            projections: projections,
          ),
        );
      }
    }
    return (
      sessions: List<SessionSummary>.unmodifiable(sessions),
      lastActiveSessionId: lastActive,
    );
  } on Object {
    return (sessions: const <SessionSummary>[], lastActiveSessionId: null);
  }
}

Map<String, Object?> _encodeSessionCacheItem(SessionSummary session) => {
  'sessionId': session.sessionId,
  'updatedAt': session.updatedAt.millisecondsSinceEpoch,
  'blank': session.blank,
  'agentAvailable': session.agentAvailable,
  if (session.cwd != null) 'cwd': session.cwd,
  if (session.title != null && session.title!.isNotEmpty) 'title': session.title,
};

Future<void> _writeSessionsCache(
  SharedPreferences? prefs,
  String hostId, {
  required List<SessionSummary> sessions,
  required String? lastActiveSessionId,
}) async {
  if (prefs == null || hostId.isEmpty) return;
  final capped = sessions.length > _kMaxCachedSessions
      ? sessions.sublist(0, _kMaxCachedSessions)
      : sessions;
  final payload = <String, Object?>{
    'v': 1,
    if (lastActiveSessionId != null && lastActiveSessionId.isNotEmpty)
      'lastActiveSessionId': lastActiveSessionId,
    'sessions': [for (final s in capped) _encodeSessionCacheItem(s)],
  };
  try {
    await prefs.setString(_sessionsCacheKey(hostId), jsonEncode(payload));
  } on Object {
    // Cache persistence is best-effort.
  }
}

String? _readLastActiveSessionId(
  SharedPreferences? prefs,
  String hostId, {
  ({List<SessionSummary> sessions, String? lastActiveSessionId})? cached,
}) {
  if (prefs == null || hostId.isEmpty) return null;
  final key = _lastActiveSessionKey(hostId);
  if (prefs.containsKey(key)) {
    final raw = prefs.getString(key)?.trim();
    return (raw != null && raw.isNotEmpty) ? raw : null;
  }
  // Backwards-compatible fallback to legacy field stored inside the sessions blob.
  return (cached ?? _readSessionsCache(prefs, hostId)).lastActiveSessionId;
}

Future<void> _writeLastActiveSessionId(
  SharedPreferences? prefs,
  String hostId,
  String? sessionId,
) async {
  if (prefs == null || hostId.isEmpty) return;
  final key = _lastActiveSessionKey(hostId);
  final normalized = sessionId?.trim() ?? '';
  if (prefs.containsKey(key) && prefs.getString(key) == normalized) return;
  try {
    await prefs.setString(key, normalized);
  } on Object {
    // Persistence is best-effort.
  }
}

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
    this.previewSnippets = const {},
    this.pinnedIds = const <String>{},
    this.filter = SessionFilter.all,
  });

  final List<SessionSummary> sessions;
  final bool loading;
  final String? error;
  final String searchQuery;
  final Map<String, String> previewSnippets;
  final Set<String> pinnedIds;
  final SessionFilter filter;

  List<SessionSummary>? _cachedFiltered;
  Map<String, List<SessionSummary>>? _cachedGrouped;
  int? _cachedGroupedDayKey;

  bool isPinned(String sessionId) => pinnedIds.contains(sessionId);

  List<SessionSummary> get filteredSessions {
    final existing = _cachedFiltered;
    if (existing != null) return existing;

    final query = searchQuery.trim().toLowerCase();
    final hasQuery = query.isNotEmpty;
    final hasPinned = pinnedIds.isNotEmpty;

    if (!hasQuery && filter == SessionFilter.all && !hasPinned) {
      return _cachedFiltered = sessions;
    }

    final pinned = <SessionSummary>[];
    final unpinned = <SessionSummary>[];
    var pinnedNeedsSort = false;
    var unpinnedNeedsSort = false;

    for (final session in sessions) {
      final sessionPinned = hasPinned && pinnedIds.contains(session.sessionId);
      switch (filter) {
        case SessionFilter.all:
          break;
        case SessionFilter.pinned:
          if (!sessionPinned) continue;
        case SessionFilter.running:
          if (!session.running) continue;
      }
      if (hasQuery &&
          !(session.title?.toLowerCase().contains(query) ?? false) &&
          !(session.cwd?.toLowerCase().contains(query) ?? false) &&
          !session.sessionId.toLowerCase().contains(query) &&
          !(previewSnippets[session.sessionId]?.toLowerCase().contains(query) ?? false)) {
        continue;
      }
      if (sessionPinned) {
        if (pinned.isNotEmpty && session.updatedAt.isAfter(pinned.last.updatedAt)) {
          pinnedNeedsSort = true;
        }
        pinned.add(session);
      } else {
        if (unpinned.isNotEmpty && session.updatedAt.isAfter(unpinned.last.updatedAt)) {
          unpinnedNeedsSort = true;
        }
        unpinned.add(session);
      }
    }

    if (pinnedNeedsSort) {
      pinned.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }
    if (unpinnedNeedsSort) {
      unpinned.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }

    if (pinned.isEmpty && unpinned.isEmpty) {
      return _cachedFiltered = const <SessionSummary>[];
    }
    return _cachedFiltered = List<SessionSummary>.unmodifiable(<SessionSummary>[
      ...pinned,
      ...unpinned,
    ]);
  }

  /// Returns a compact 1-line preview excerpt for [sessionId], or `null` when
  /// no cached preview snippet exists.
  ///
  /// When [searchQuery] matches inside the cached preview, centers the excerpt
  /// window around the match so users immediately see why the session matched.
  String? snippetFor(String sessionId) {
    final raw = previewSnippets[sessionId];
    if (raw == null) return null;
    final snippet = raw.trim();
    if (snippet.isEmpty) return null;

    const maxChars = 120;
    final query = searchQuery.trim().toLowerCase();
    if (query.isEmpty || snippet.length <= maxChars) {
      if (snippet.length <= maxChars) return snippet;
      var cut = maxChars - 1;
      if (cut > 0 && snippet.codeUnitAt(cut - 1) >= 0xD800 && snippet.codeUnitAt(cut - 1) <= 0xDBFF) {
        cut--;
      }
      return '${snippet.substring(0, cut).trimRight()}…';
    }

    final matchIndex = snippet.toLowerCase().indexOf(query);
    if (matchIndex < 0) {
      var cut = maxChars - 1;
      if (cut > 0 && snippet.codeUnitAt(cut - 1) >= 0xD800 && snippet.codeUnitAt(cut - 1) <= 0xDBFF) {
        cut--;
      }
      return '${snippet.substring(0, cut).trimRight()}…';
    }

    final windowChars = query.length + 16 > maxChars ? query.length + 16 : maxChars;
    var start = matchIndex - 28;
    if (start < 0) start = 0;
    if (start > 0 && snippet.length - start < windowChars) {
      start = snippet.length - windowChars;
      if (start < 0) start = 0;
    }
    var end = start + windowChars;
    if (end > snippet.length) end = snippet.length;

    if (start > 0 && start < snippet.length) {
      final unit = snippet.codeUnitAt(start);
      if (unit >= 0xDC00 && unit <= 0xDFFF) start++;
    }
    if (end > start && end < snippet.length) {
      final prevUnit = snippet.codeUnitAt(end - 1);
      if (prevUnit >= 0xD800 && prevUnit <= 0xDBFF) end--;
    }

    final prefix = start > 0 ? '…' : '';
    final suffix = end < snippet.length ? '…' : '';
    return '$prefix${snippet.substring(start, end).trim()}$suffix';
  }

  /// Sessions grouped into `Pinned` (when pinned sessions exist), `Today`,
  /// `Yesterday`, `Previous 7 days`, and `Older`.
  Map<String, List<SessionSummary>> get groupedSessions {
    final now = DateTime.now();
    final dayKey = now.year * 10000 + now.month * 100 + now.day;
    final existing = _cachedGrouped;
    if (existing != null && _cachedGroupedDayKey == dayKey) {
      return existing;
    }

    final todayStart = DateTime(now.year, now.month, now.day);
    final yesterdayStart = DateTime(now.year, now.month, now.day - 1);
    final weekStart = DateTime(now.year, now.month, now.day - 7);

    final pinned = <SessionSummary>[];
    final today = <SessionSummary>[];
    final yesterday = <SessionSummary>[];
    final previous7Days = <SessionSummary>[];
    final older = <SessionSummary>[];

    for (final session in filteredSessions) {
      if (pinnedIds.contains(session.sessionId)) {
        pinned.add(session);
        continue;
      }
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
      if (pinned.isNotEmpty) 'Pinned': List<SessionSummary>.unmodifiable(pinned),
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
    Map<String, String>? previewSnippets,
    Set<String>? pinnedIds,
    SessionFilter? filter,
  }) {
    return SessionsState(
      sessions: sessions ?? this.sessions,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      searchQuery: searchQuery ?? this.searchQuery,
      previewSnippets: previewSnippets ?? this.previewSnippets,
      pinnedIds: pinnedIds ?? this.pinnedIds,
      filter: filter ?? this.filter,
    );
  }
}

/// Currently selected session id (`null` means the empty new-chat landing state).
///
/// Hydrates the last active session synchronously from the active host's
/// persisted sessions cache so cold start can immediately display frame-1 content.
class ActiveSessionIdController extends Notifier<String?> {
  String _ownerHostId = HostProfile.localId;

  /// Host ID that owns the currently selected session ID.
  String get ownerHostId => _ownerHostId;

  @override
  String? build() {
    final prefs = _tryReadSharedPrefs(ref);
    final hostId = _tryReadActiveHostId(ref);
    _ownerHostId = hostId;
    return _readLastActiveSessionId(prefs, hostId);
  }

  void select(String? sessionId, {String? hostId}) {
    final effectiveHostId = hostId ?? _resolveCurrentHostId();
    final hostChanged = _ownerHostId != effectiveHostId;
    if (state == sessionId && !hostChanged) return;
    _ownerHostId = effectiveHostId;
    state = sessionId;
    final prefs = _tryReadSharedPrefs(ref);
    unawaited(_writeLastActiveSessionId(prefs, effectiveHostId, sessionId));
  }

  /// Synchronizes selection ownership to [hostId] using its cached last active
  /// session without writing back to the previous host's cache.
  void syncToHost(String hostId) {
    if (_ownerHostId == hostId) return;
    _ownerHostId = hostId;
    final prefs = _tryReadSharedPrefs(ref);
    final nextSessionId = _readLastActiveSessionId(prefs, hostId);
    if (state != nextSessionId) {
      state = nextSessionId;
    }
  }

  String _resolveCurrentHostId() {
    try {
      if (ref.read(connectionProvider.exists)) {
        return ref.read(connectionProvider).host.id;
      }
    } on Object {
      // Fall back to hostsProvider below.
    }
    return _tryReadActiveHostId(ref);
  }
}

final activeSessionIdProvider = NotifierProvider<ActiveSessionIdController, String?>(
  ActiveSessionIdController.new,
);

/// Manages the active host's session list with 0ms cached cold-start hydration
/// and live `$events` + `watchWorkspaces()` updates.
class SessionsController extends Notifier<SessionsState> {
  int _generation = 0;
  int _refreshSeq = 0;
  String _boundHostId = HostProfile.localId;
  String? _snippetsHydratedHostId;
  DshClient? _boundClient;
  SharedPreferences? _prefs;
  String? _lastActiveSessionId;
  List<SessionSummary> _lastCachedSessions = const [];
  StreamSubscription<HostEvent>? _hostEventsSub;
  StreamSubscription<WorkspaceUpdate>? _workspacesSub;
  final Set<String> _archivedIds = {};
  final Map<String, Set<String>> _pendingPinnedByHost = <String, Set<String>>{};
  final Map<String, int> _pinnedWriteGenByHost = <String, int>{};
  Future<void> _pinnedWriteChain = Future<void>.value();
  Timer? _cacheSaveTimer;
  bool _cacheDirty = false;

  @override
  SessionsState build() {
    final initialConnection = ref.read(connectionProvider);
    _boundHostId = initialConnection.host.id;
    _prefs = _tryReadSharedPrefs(ref);
    final cached = _readSessionsCache(_prefs, _boundHostId);
    _lastCachedSessions = cached.sessions;
    _lastActiveSessionId =
        ref.read(activeSessionIdProvider) ??
        _readLastActiveSessionId(_prefs, _boundHostId, cached: cached);

    ref.listen<({String hostId, DshClient? client, bool isUnauthorized})>(
      connectionProvider.select(
        (c) => (
          hostId: c.host.id,
          client: c.client,
          isUnauthorized: c.muxState == DshConnectionState.unauthorized,
        ),
      ),
      (previous, next) {
        final hostChanged = previous != null && previous.hostId != next.hostId;
        ({List<SessionSummary> sessions, String? lastActiveSessionId})? nextCache;
        if (hostChanged) {
          unawaited(_flushCacheSave());
          _boundHostId = next.hostId;
          nextCache = _readSessionsCache(_prefs, next.hostId);
          _lastCachedSessions = nextCache.sessions;
          _lastActiveSessionId = _readLastActiveSessionId(_prefs, next.hostId, cached: nextCache);
          ref.read(activeSessionIdProvider.notifier).syncToHost(next.hostId);
        }

        final nextClient = next.isUnauthorized ? null : next.client;
        if (!hostChanged && identical(nextClient, _boundClient)) return;

        _bindClient(
          nextClient,
          hostId: next.hostId,
          resetSearch: hostChanged,
          clearForUnauthorized: next.isUnauthorized,
          hostChanged: hostChanged,
          cachedSessions: nextCache?.sessions,
        );
      },
    );

    ref.listen<String?>(activeSessionIdProvider, (previous, next) {
      if (previous == next) return;
      _lastActiveSessionId = next;
    });

    ref.onDispose(() {
      _generation++;
      unawaited(_flushCacheSave());
      _unbindClient();
    });

    final initialClient = initialConnection.muxState == DshConnectionState.unauthorized
        ? null
        : initialConnection.client;
    final cachedSnippets = loadCachedPreviewSnippets(_prefs, _boundHostId);
    _snippetsHydratedHostId = _boundHostId;
    final initialPinned = _loadPinnedIdsForHost(_prefs, _boundHostId);
    if (initialClient != null) {
      _boundClient = initialClient;
      _subscribe(initialClient, _generation);
      Future<void>.microtask(() {
        if (!ref.mounted) return;
        unawaited(refresh());
      });
      return SessionsState(
        sessions: cached.sessions,
        loading: cached.sessions.isEmpty,
        previewSnippets: cachedSnippets,
        pinnedIds: initialPinned,
      );
    }

    return SessionsState(
      sessions: cached.sessions,
      previewSnippets: cachedSnippets,
      pinnedIds: initialPinned,
    );
  }

  void _bindClient(
    DshClient? client, {
    required String hostId,
    bool resetSearch = false,
    bool clearForUnauthorized = false,
    bool hostChanged = false,
    List<SessionSummary>? cachedSessions,
  }) {
    final gen = ++_generation;
    _refreshSeq++;
    _unbindClient();
    _boundHostId = hostId;
    _boundClient = client;
    _archivedIds.clear();

    final searchQuery = resetSearch ? '' : state.searchQuery;
    final nextFilter = resetSearch ? SessionFilter.all : state.filter;
    final prefs = _tryReadSharedPrefs(ref);
    final hydratedSessions = hostChanged
        ? (cachedSessions ?? _readSessionsCache(prefs, hostId).sessions)
        : (clearForUnauthorized ? const <SessionSummary>[] : state.sessions);
    final hydratedSnippets = hostChanged
        ? loadCachedPreviewSnippets(prefs, hostId)
        : (clearForUnauthorized ? const <String, String>{} : state.previewSnippets);
    if (hostChanged) {
      _snippetsHydratedHostId = hostId;
    } else if (clearForUnauthorized) {
      _snippetsHydratedHostId = null;
    }
    final hydratedPinned = hostChanged
        ? _loadPinnedIdsForHost(prefs, hostId)
        : state.pinnedIds;

    if (client == null) {
      state = SessionsState(
        sessions: hydratedSessions,
        loading: false,
        searchQuery: searchQuery,
        previewSnippets: hydratedSnippets,
        pinnedIds: hydratedPinned,
        filter: nextFilter,
      );
      return;
    }

    state = SessionsState(
      sessions: hydratedSessions,
      loading: hydratedSessions.isEmpty,
      searchQuery: searchQuery,
      previewSnippets: hydratedSnippets,
      pinnedIds: hydratedPinned,
      filter: nextFilter,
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
            _applyArchivedIds(archivedSessionIds, isBaseline: true);
          case WorkspaceArchivedUpdate(:final archivedSessionIds):
            _applyArchivedIds(archivedSessionIds, isBaseline: false);
          default:
            break;
        }
      },
      onError: (Object _) {},
    );
  }

  void _applyArchivedIds(List<String> archivedIds, {bool isBaseline = false}) {
    final previousArchived = Set<String>.of(_archivedIds);
    final nextArchived = Set<String>.of(archivedIds);
    final unarchivedAny = !isBaseline && previousArchived.any((id) => !nextArchived.contains(id));

    _archivedIds
      ..clear()
      ..addAll(nextArchived);

    if (_archivedIds.isNotEmpty) {
      final removedIds = <String>[];
      final filtered = <SessionSummary>[];
      for (final session in state.sessions) {
        if (_archivedIds.contains(session.sessionId)) {
          removedIds.add(session.sessionId);
        } else {
          filtered.add(session);
        }
      }

      final toClean = <String>{
        ...removedIds,
        for (final id in _archivedIds)
          if (!previousArchived.contains(id)) id,
      };
      // Record tombstones BEFORE clearing activeSessionIdProvider so ChatController
      // never stashes or re-persists an archived active session.
      markPreviewSessionsDeleted(_boundHostId, _archivedIds);

      final hasArchivedSnippet = state.previewSnippets.keys.any(_archivedIds.contains);
      final nextSnippets = hasArchivedSnippet
          ? Map<String, String>.unmodifiable(<String, String>{
              for (final entry in state.previewSnippets.entries)
                if (!_archivedIds.contains(entry.key)) entry.key: entry.value,
            })
          : state.previewSnippets;

      final hasArchivedPin = state.pinnedIds.any(_archivedIds.contains);
      final nextPinned = hasArchivedPin
          ? Set<String>.unmodifiable(<String>{
              for (final id in state.pinnedIds)
                if (!_archivedIds.contains(id)) id,
            })
          : state.pinnedIds;

      if (removedIds.isNotEmpty || hasArchivedSnippet || hasArchivedPin) {
        state = state.copyWith(
          sessions: List<SessionSummary>.unmodifiable(filtered),
          previewSnippets: nextSnippets,
          pinnedIds: nextPinned,
        );
        if (removedIds.isNotEmpty || hasArchivedSnippet) {
          _scheduleCacheSave();
        }
        if (hasArchivedPin) {
          unawaited(_persistPinnedIds(_boundHostId, nextPinned));
        }
      }

      if (toClean.isNotEmpty) {
        unawaited(removeCachedPreviewSnippets(_prefs, _boundHostId, toClean));
      }

      final activeId = ref.read(activeSessionIdProvider);
      if (activeId != null && _archivedIds.contains(activeId)) {
        ref.read(activeSessionIdProvider.notifier).select(null, hostId: _boundHostId);
      }
    }

    if (unarchivedAny) {
      unawaited(refresh());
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
        _updateSession(
          sessionId,
          (existing) => existing.running == running ? existing : existing.copyWith(running: running),
        );
      case SessionActivityEvent(:final sessionId, :final updatedAt):
        _updateSession(
          sessionId,
          (existing) => existing.updatedAt == updatedAt ? existing : existing.copyWith(updatedAt: updatedAt),
          resort: true,
        );
      case HostReadyEvent():
        unawaited(refresh());
      default:
        break;
    }
  }

  Future<void> refresh() async {
    final conn = ref.read(connectionProvider);
    final client = _boundClient ?? (conn.muxState == DshConnectionState.unauthorized ? null : conn.client);
    if (client == null) return;
    final gen = _generation;
    final refreshSeq = ++_refreshSeq;

    state = state.copyWith(loading: true, clearError: true);
    try {
      final raw = await client.listSessions();
      if (!ref.mounted || gen != _generation || refreshSeq != _refreshSeq) return;

      final visible = [
        for (final session in raw)
          if (!session.isSubagent && !_archivedIds.contains(session.sessionId)) session,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

      final visibleIds = <String>{for (final session in visible) session.sessionId};
      final Map<String, String> candidateSnippets;
      if (_snippetsHydratedHostId == _boundHostId) {
        candidateSnippets = state.previewSnippets;
      } else {
        final diskSnippets = loadCachedPreviewSnippets(_prefs, _boundHostId);
        _snippetsHydratedHostId = _boundHostId;
        candidateSnippets = diskSnippets.isEmpty && state.previewSnippets.isEmpty
            ? const <String, String>{}
            : <String, String>{
                ...diskSnippets,
                ...state.previewSnippets,
              };
      }
      final hasStaleSnippets = candidateSnippets.keys.any((id) => !visibleIds.contains(id));
      final Map<String, String> mergedSnippets;
      if (hasStaleSnippets) {
        mergedSnippets = Map<String, String>.unmodifiable(<String, String>{
          for (final entry in candidateSnippets.entries)
            if (visibleIds.contains(entry.key)) entry.key: entry.value,
        });
      } else if (identical(candidateSnippets, state.previewSnippets)) {
        mergedSnippets = state.previewSnippets;
      } else {
        mergedSnippets = candidateSnippets.isEmpty
            ? const <String, String>{}
            : Map<String, String>.unmodifiable(candidateSnippets);
      }
      final hasStalePins = state.pinnedIds.any((id) => !visibleIds.contains(id));
      final nextPinned = hasStalePins
          ? Set<String>.unmodifiable(<String>{
              for (final id in state.pinnedIds)
                if (visibleIds.contains(id)) id,
            })
          : state.pinnedIds;
      state = state.copyWith(
        sessions: List<SessionSummary>.unmodifiable(visible),
        loading: false,
        clearError: true,
        previewSnippets: mergedSnippets,
        pinnedIds: nextPinned,
      );
      _scheduleCacheSave();
      if (hasStalePins) {
        unawaited(_persistPinnedIds(_boundHostId, nextPinned));
      }
    } on Object catch (error) {
      if (!ref.mounted || gen != _generation || refreshSeq != _refreshSeq) return;
      state = state.copyWith(
        loading: false,
        error: error is DshException ? error.message : error.toString(),
      );
    }
  }

  void clearError() {
    if (state.error == null) return;
    state = state.copyWith(clearError: true);
  }

  /// Flushes any pending debounced sessions list cache write immediately.
  Future<void> flushCacheNow() => _flushCacheSave();

  void setSearchQuery(String query) {
    if (state.searchQuery == query) return;
    state = state.copyWith(searchQuery: query);
  }

  /// Sets the active drawer session filter (`all`, `pinned`, or `running`).
  void setFilter(SessionFilter filter) {
    if (state.filter == filter) return;
    state = state.copyWith(filter: filter);
  }

  /// Toggles the pinned status of [sessionId] for the active host and persists
  /// the updated set under `'feather.pinned_sessions.v1.<hostId>'`.
  Future<void> togglePin(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    final hostId = _boundHostId;
    final next = Set<String>.of(state.pinnedIds);
    if (!next.add(trimmed)) {
      next.remove(trimmed);
    }
    final frozen = next.isEmpty ? const <String>{} : Set<String>.unmodifiable(next);
    state = state.copyWith(pinnedIds: frozen);
    return _persistPinnedIds(hostId, frozen);
  }

  Set<String> _loadPinnedIdsForHost(SharedPreferences? prefs, String hostId) {
    final pending = _pendingPinnedByHost[hostId];
    if (pending != null) return pending;
    return _readPinnedSessions(prefs, hostId);
  }

  Future<void> _persistPinnedIds(String hostId, Set<String> pinnedIds) {
    if (hostId.isEmpty) return Future<void>.value();
    final prefs = _prefs ?? _tryReadSharedPrefs(ref);
    if (prefs == null) return Future<void>.value();
    final writeGen = (_pinnedWriteGenByHost[hostId] ?? 0) + 1;
    _pinnedWriteGenByHost[hostId] = writeGen;
    _pendingPinnedByHost[hostId] = pinnedIds;
    final snapshot = List<String>.unmodifiable(pinnedIds);

    final write = _pinnedWriteChain.then((_) async {
      try {
        if (snapshot.isEmpty) {
          await prefs.remove(_pinnedSessionsKey(hostId));
        } else {
          await prefs.setString(_pinnedSessionsKey(hostId), jsonEncode(snapshot));
        }
      } on Object {
        // Pin persistence is best-effort.
      } finally {
        if (_pinnedWriteGenByHost[hostId] == writeGen) {
          _pendingPinnedByHost.remove(hostId);
        }
      }
    });
    _pinnedWriteChain = write.catchError((Object _) {});
    return write;
  }

  /// Updates the in-memory searchable preview snippet for [sessionId].
  void updatePreviewSnippet(String sessionId, String snippet) {
    final cleaned = snippet.trim();
    if (sessionId.isEmpty || cleaned.isEmpty || _archivedIds.contains(sessionId)) return;
    if (state.previewSnippets[sessionId] == cleaned) return;
    final next = Map<String, String>.of(state.previewSnippets)..[sessionId] = cleaned;
    state = state.copyWith(previewSnippets: Map<String, String>.unmodifiable(next));
  }

  /// Reloads cached preview snippets for the active host from [SharedPreferences].
  void refreshPreviewSnippets() {
    final loaded = loadCachedPreviewSnippets(_prefs ?? _tryReadSharedPrefs(ref), _boundHostId);
    _snippetsHydratedHostId = _boundHostId;
    state = state.copyWith(previewSnippets: loaded);
  }

  Future<SessionSummary?> createSession({String? cwd}) async {
    final conn = ref.read(connectionProvider);
    final client = conn.client;
    if (client == null) return null;
    final gen = _generation;

    var effectiveCwd = cwd;
    if (effectiveCwd == null && conn.host.isLocal) {
      final localDir = ref.read(runtimeStatusProvider).workspaceDir;
      if (localDir != null && localDir.isNotEmpty) {
        effectiveCwd = localDir;
      }
    }

    try {
      final created = await client.createSession(cwd: effectiveCwd);
      if (!ref.mounted || gen != _generation) return null;

      final summary = SessionSummary(
        sessionId: created.sessionId,
        updatedAt: DateTime.now(),
        running: false,
        blank: true,
        agentAvailable: true,
        cwd: effectiveCwd,
      );
      _upsertSession(summary);
      ref.read(activeSessionIdProvider.notifier).select(created.sessionId, hostId: _boundHostId);
      return summary;
    } on Object catch (error) {
      if (ref.mounted && gen == _generation) {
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
    final gen = _generation;

    try {
      final savedTitle = await client.renameSession(id, trimmed);
      if (!ref.mounted || gen != _generation) return;
      updateLocalTitle(id, savedTitle);
    } on Object catch (error) {
      if (ref.mounted && gen == _generation) {
        state = state.copyWith(error: error is DshException ? error.message : error.toString());
      }
    }
  }

  Future<void> deleteOrArchiveSession(String id) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;
    final gen = _generation;

    try {
      var deletedPermanently = false;
      try {
        final supportsDelete = await client.supportsSessionDeletion();
        if (!ref.mounted || gen != _generation) return;
        if (supportsDelete) {
          await client.deleteSessionPermanently(id);
          if (!ref.mounted || gen != _generation) return;
          deletedPermanently = true;
        }
      } on Object catch (error) {
        if (!ref.mounted || gen != _generation) return;
        if (!_isDeleteUnsupportedError(error)) {
          rethrow;
        }
        deletedPermanently = false;
      }

      if (!deletedPermanently) {
        final archived = await client.archiveSession(id, stopActivity: true);
        if (!ref.mounted || gen != _generation) return;
        _archivedIds
          ..addAll(archived)
          ..add(id);
      }

      if (!ref.mounted || gen != _generation) return;
      _removeLocalSession(id);
    } on Object catch (error) {
      if (ref.mounted && gen == _generation) {
        state = state.copyWith(error: error is DshException ? error.message : error.toString());
      }
    }
  }

  static bool _isDeleteUnsupportedError(Object error) {
    if (error is DshHttpException) {
      return error.statusCode == 404 || error.statusCode == 405 || error.statusCode == 501;
    }
    if (error is DshRemoteException) {
      final code = error.code.toLowerCase();
      return code == 'unavailable' ||
          code == 'gateway/not-found' ||
          code == 'method_not_allowed' ||
          code == 'not_implemented' ||
          code == 'unsupported' ||
          code == 'not_supported';
    }
    return error is UnsupportedError;
  }

  /// Updates the cached title for [id] when live session events rename it.
  void updateLocalTitle(String id, String title) {
    _updateSession(
      id,
      (existing) => existing.title == title
          ? existing
          : existing.copyWith(
              projections: existing.projections.withValue('title', title, existing.projections.asOfSeq + 1),
            ),
    );
  }

  /// Locally upserts a known [SessionSummary] (e.g. immediately after local
  /// session creation or fork) without issuing a full `listSessions()` RPC.
  void upsertLocalSession(SessionSummary summary, {String? hostId}) {
    if (hostId != null && hostId != _boundHostId) return;
    if (summary.isSubagent || _archivedIds.contains(summary.sessionId)) return;
    _upsertSession(summary);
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
    _scheduleCacheSave();
  }

  void _updateSession(
    String sessionId,
    SessionSummary Function(SessionSummary existing) transform, {
    bool resort = false,
  }) {
    final current = state.sessions;
    final index = current.indexWhere((s) => s.sessionId == sessionId);
    if (index < 0) return;
    final existing = current[index];
    final updated = transform(existing);
    if (identical(updated, existing)) return;

    final staysInPlace =
        !resort ||
        ((index == 0 || !updated.updatedAt.isAfter(current[index - 1].updatedAt)) &&
            (index == current.length - 1 || !updated.updatedAt.isBefore(current[index + 1].updatedAt)));

    final List<SessionSummary> list;
    if (staysInPlace) {
      // Fast path when active/updated session stays in place (e.g. index 0):
      // update in place without removeAt(0) + insert(0) shifts.
      list = List<SessionSummary>.of(current, growable: false);
      list[index] = updated;
    } else {
      list = List<SessionSummary>.of(current);
      list.removeAt(index);
      _insertDescending(list, updated);
    }
    state = state.copyWith(sessions: UnmodifiableListView<SessionSummary>(list));
    _scheduleCacheSave();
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
    // Record tombstone BEFORE updating state or clearing activeSessionIdProvider
    // so ChatController._onSessionChanged skips stashing/re-persisting the deleted session.
    markPreviewSessionsDeleted(_boundHostId, <String>{sessionId});
    final next = [
      for (final session in state.sessions)
        if (session.sessionId != sessionId) session,
    ];
    final hadSnippet = state.previewSnippets.containsKey(sessionId);
    final nextSnippets = hadSnippet
        ? Map<String, String>.unmodifiable(<String, String>{
            for (final entry in state.previewSnippets.entries)
              if (entry.key != sessionId) entry.key: entry.value,
          })
        : state.previewSnippets;
    final hadPin = state.pinnedIds.contains(sessionId);
    final nextPinned = hadPin
        ? Set<String>.unmodifiable(<String>{
            for (final id in state.pinnedIds)
              if (id != sessionId) id,
          })
        : state.pinnedIds;
    if (next.length != state.sessions.length || hadSnippet || hadPin) {
      state = state.copyWith(
        sessions: List<SessionSummary>.unmodifiable(next),
        previewSnippets: nextSnippets,
        pinnedIds: nextPinned,
      );
      if (next.length != state.sessions.length || hadSnippet) {
        _scheduleCacheSave();
      }
      if (hadPin) {
        unawaited(_persistPinnedIds(_boundHostId, nextPinned));
      }
    }
    unawaited(removeCachedPreviewSnippet(_prefs, _boundHostId, sessionId));
    if (ref.read(activeSessionIdProvider) == sessionId) {
      ref.read(activeSessionIdProvider.notifier).select(null, hostId: _boundHostId);
    }
  }

  void _scheduleCacheSave() {
    if (ref.mounted) {
      _lastCachedSessions = state.sessions;
    }
    _cacheDirty = true;
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = Timer(_kCacheSaveDebounce, () {
      _cacheSaveTimer = null;
      unawaited(_flushCacheSave());
    });
  }

  Future<void> _flushCacheSave() async {
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = null;
    if (!_cacheDirty) return;
    _cacheDirty = false;
    final prefs = _prefs;
    if (prefs == null) return;
    await _writeSessionsCache(
      prefs,
      _boundHostId,
      sessions: _lastCachedSessions,
      lastActiveSessionId: _lastActiveSessionId,
    );
  }
}

final sessionsProvider = NotifierProvider<SessionsController, SessionsState>(SessionsController.new);
