import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/direct_http_endpoint.dart';
import '../runtime/engine_hibernate.dart';
import '../runtime/runtime_controller.dart';
import 'chat_model_pairing.dart';
import 'chat_telemetry.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'recent_models_state.dart';
import 'sessions_state.dart';
import 'shared_prefs_provider.dart';
import 'transcript_export.dart';

export 'transcript_export.dart'
    show
        SessionTranscriptStats,
        computeSessionStats,
        formatTranscriptCodeBlocks,
        formatTranscriptJson,
        formatTranscriptMarkdown;

const String _kChatPreviewKeyPrefix = 'feather.cache.chat_preview.v1.';
const String _kChatPreviewSnippetsKeyPrefix = 'feather.cache.chat_snippets.v1.';
const int _kMaxPreviewItems = 12;
const int _kMaxPreviewTextChars = 4096;
const int _kMaxPreviewSnippetSessions = 40;
const int _kMaxPreviewSnippetPartChars = 180;
const int _kMaxPreviewSnippetTotalChars = 600;
const int _kMemoryCacheCapacity = 10;
const int _kMemoryCacheMaxBytes = 24 * 1024 * 1024;
const int _kRecentAttachmentsMaxBytes = 16 * 1024 * 1024;
const Duration _kPreviewSaveDebounce = Duration(milliseconds: 500);

final RegExp _kWhitespaceRunPattern = RegExp(r'\s+');
final RegExp _kPreviewSessionIdPattern = RegExp(r'"sessionId"\s*:\s*"([^"\\]+)"');

final Map<String, ({String? rawIndex, String? rawPreview, Map<String, String> snippets})> _previewSnippetsMemo = {};
final Map<String, ({String? lastRaw, LinkedHashMap<String, String> map})> _snippetWriteCache = {};
final Map<String, Future<void>> _previewIoChainByHost = <String, Future<void>>{};
final LinkedHashMap<String, int> _previewDeleteEpochBySession = LinkedHashMap<String, int>();
final Map<String, int> _pendingPreviewSavesByKey = <String, int>{};
int _previewDeleteEpochCounter = 0;
const int _kMaxTrackedDeleteEpochs = 1024;

String _previewSessionEpochKey(String hostId, String sessionId) => '$hostId\u0000$sessionId';

int _currentPreviewDeleteEpoch(String hostId, String sessionId) =>
    _previewDeleteEpochBySession[_previewSessionEpochKey(hostId, sessionId)] ?? 0;

void _retainPreviewDeleteEpoch(String hostId, String sessionId) {
  if (hostId.isEmpty || sessionId.isEmpty) return;
  final key = _previewSessionEpochKey(hostId, sessionId);
  _pendingPreviewSavesByKey[key] = (_pendingPreviewSavesByKey[key] ?? 0) + 1;
}

void _releasePreviewDeleteEpoch(String hostId, String sessionId) {
  if (hostId.isEmpty || sessionId.isEmpty) return;
  final key = _previewSessionEpochKey(hostId, sessionId);
  final remaining = (_pendingPreviewSavesByKey[key] ?? 0) - 1;
  if (remaining <= 0) {
    _pendingPreviewSavesByKey.remove(key);
    _prunePreviewDeleteEpochs();
  } else {
    _pendingPreviewSavesByKey[key] = remaining;
  }
}

void _prunePreviewDeleteEpochs() {
  if (_previewDeleteEpochBySession.length <= _kMaxTrackedDeleteEpochs) return;
  final keys = _previewDeleteEpochBySession.keys.toList(growable: false);
  for (final key in keys) {
    if (_previewDeleteEpochBySession.length <= _kMaxTrackedDeleteEpochs) break;
    if ((_pendingPreviewSavesByKey[key] ?? 0) > 0) continue;
    _previewDeleteEpochBySession.remove(key);
  }
}

/// Records monotonic delete/archive tombstones for [sessionIds] on [hostId].
///
/// Called before clearing `activeSessionIdProvider` so [ChatController] skips
/// stashing or re-persisting a deleted/archived session even when `prefs` is null.
void markPreviewSessionsDeleted(String hostId, Set<String> sessionIds) {
  if (hostId.isEmpty || sessionIds.isEmpty) return;
  for (final sessionId in sessionIds) {
    if (sessionId.isEmpty) continue;
    final key = _previewSessionEpochKey(hostId, sessionId);
    _previewDeleteEpochBySession.remove(key);
    _previewDeleteEpochBySession[key] = ++_previewDeleteEpochCounter;
  }
  _prunePreviewDeleteEpochs();
}

Future<void> _enqueuePreviewIo(String hostId, Future<void> Function() action) {
  final previous = _previewIoChainByHost[hostId] ?? Future<void>.value();
  final next = previous.catchError((Object _) {}).then((_) => action());
  final tracked = next.catchError((Object _) {});
  _previewIoChainByHost[hostId] = tracked;
  unawaited(
    tracked.whenComplete(() {
      if (identical(_previewIoChainByHost[hostId], tracked)) {
        _previewIoChainByHost.remove(hostId);
      }
    }),
  );
  return next;
}

bool _previewMayHaveUncachedSnippets(String rawPreview, Map<String, String> existing) {
  if (rawPreview.contains('"snippets"')) return true;
  final match = _kPreviewSessionIdPattern.firstMatch(rawPreview);
  if (match == null) return false;
  return !existing.containsKey(match.group(1)!);
}

String _normalizeSnippetText(String raw) => raw.replaceAll(_kWhitespaceRunPattern, ' ').trim();

String _safeClipSnippet(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  var cut = maxChars - 1;
  if (cut > 0 && text.codeUnitAt(cut - 1) >= 0xD800 && text.codeUnitAt(cut - 1) <= 0xDBFF) {
    cut--;
  }
  return '${text.substring(0, cut).trimRight()}…';
}

String _composeSnippetFromTexts(List<String> rawTexts) {
  final cleaned = <String>[];
  for (final raw in rawTexts) {
    final normalized = _normalizeSnippetText(raw);
    if (normalized.isNotEmpty) cleaned.add(normalized);
  }
  if (cleaned.isEmpty) return '';
  final recent = cleaned.length > 4 ? cleaned.sublist(cleaned.length - 4) : cleaned;
  final perPartCap = recent.length == 1
      ? _kMaxPreviewSnippetTotalChars
      : _kMaxPreviewSnippetPartChars;
  final parts = <String>[];
  var totalLen = 0;
  for (final text in recent) {
    final clipped = _safeClipSnippet(text, perPartCap);
    final addedLen = parts.isEmpty ? clipped.length : clipped.length + 3;
    if (totalLen + addedLen > _kMaxPreviewSnippetTotalChars && parts.isNotEmpty) {
      break;
    }
    parts.add(clipped);
    totalLen += addedLen;
  }
  return parts.join(' · ');
}

String _extractSnippetFromChatItems(List<ChatItem> items) {
  final primary = <String>[];
  final fallback = <String>[];
  for (final item in items) {
    switch (item) {
      case UserChatItem():
        if (item.text.trim().isNotEmpty) primary.add(item.text);
      case AssistantChatItem():
        if (item.text.trim().isNotEmpty) primary.add(item.text);
      case NoticeChatItem():
        if (item.text.trim().isNotEmpty) fallback.add(item.text);
      case ToolChatItem():
        break;
    }
  }
  return _composeSnippetFromTexts(primary.isNotEmpty ? primary : fallback);
}

String _extractSnippetFromRawPreviewItems(List<Object?> rawItems) {
  final primary = <String>[];
  final fallback = <String>[];
  for (final entry in rawItems) {
    if (entry is! Map<Object?, Object?>) continue;
    final kind = entry['kind'];
    final text = entry['text'];
    if (text is! String || text.trim().isEmpty) continue;
    if (kind == 'user' || kind == 'assistant') {
      primary.add(text);
    } else if (kind == 'notice') {
      fallback.add(text);
    }
  }
  return _composeSnippetFromTexts(primary.isNotEmpty ? primary : fallback);
}

/// Loads cached searchable preview snippets (`sessionId -> preview excerpt`)
/// for [hostId] from [SharedPreferences].
///
/// Reads the compact snippet index (`feather.cache.chat_snippets.v1.<hostId>`)
/// and only decodes the cold-start preview payload
/// (`feather.cache.chat_preview.v1.<hostId>`) when the snippet index is missing,
/// empty, or lacks the preview's session entry.
Map<String, String> loadCachedPreviewSnippets(SharedPreferences? prefs, String hostId) {
  if (prefs == null || hostId.isEmpty) return const <String, String>{};

  final rawIndex = prefs.getString('$_kChatPreviewSnippetsKeyPrefix$hostId');
  final rawPreview = prefs.getString('$_kChatPreviewKeyPrefix$hostId');
  final memo = _previewSnippetsMemo[hostId];
  if (memo != null && memo.rawIndex == rawIndex && memo.rawPreview == rawPreview) {
    return memo.snippets;
  }

  final result = <String, String>{};
  if (rawIndex != null && rawIndex.isNotEmpty) {
    try {
      final decoded = jsonDecode(rawIndex);
      if (decoded is Map<Object?, Object?>) {
        for (final entry in decoded.entries) {
          final key = entry.key;
          final value = entry.value;
          if (key is String && key.isNotEmpty && value is String) {
            final normalized = _normalizeSnippetText(value);
            if (normalized.isNotEmpty) {
              result[key] = normalized;
            }
          }
        }
      }
    } on Object {
      // Ignore malformed snippet index.
    }
  }

  final shouldDecodePreview =
      rawPreview != null &&
      rawPreview.isNotEmpty &&
      (result.isEmpty || _previewMayHaveUncachedSnippets(rawPreview, result));
  if (shouldDecodePreview) {
    try {
      final decoded = jsonDecode(rawPreview);
      if (decoded is Map<Object?, Object?>) {
        final nestedSnippets = decoded['snippets'];
        if (nestedSnippets is Map<Object?, Object?>) {
          for (final entry in nestedSnippets.entries) {
            final key = entry.key;
            final value = entry.value;
            if (key is String && key.isNotEmpty && value is String) {
              final normalized = _normalizeSnippetText(value);
              if (normalized.isNotEmpty) {
                result[key] = normalized;
              }
            }
          }
        }
        final sessionId = decoded['sessionId'];
        final rawItems = decoded['items'];
        if (sessionId is String && sessionId.isNotEmpty && rawItems is List<Object?>) {
          final snippet = _extractSnippetFromRawPreviewItems(rawItems);
          if (snippet.isNotEmpty) {
            result.remove(sessionId);
            result[sessionId] = snippet;
          }
        }
      }
    } on Object {
      // Ignore malformed cold-start preview payload.
    }
  }

  final frozen = result.isEmpty ? const <String, String>{} : Map<String, String>.unmodifiable(result);
  _previewSnippetsMemo[hostId] = (
    rawIndex: rawIndex,
    rawPreview: rawPreview,
    snippets: frozen,
  );
  return frozen;
}

Future<void> _writeCachedPreviewSnippet(
  SharedPreferences prefs,
  String hostId,
  String sessionId,
  String snippet,
) async {
  if (hostId.isEmpty || sessionId.isEmpty || snippet.isEmpty) return;
  final key = '$_kChatPreviewSnippetsKeyPrefix$hostId';
  final currentRaw = prefs.getString(key);
  final cached = _snippetWriteCache[hostId];

  final LinkedHashMap<String, String> map;
  if (cached != null && cached.lastRaw == currentRaw) {
    map = cached.map;
  } else {
    map = LinkedHashMap<String, String>();
    if (currentRaw != null && currentRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(currentRaw);
        if (decoded is Map<Object?, Object?>) {
          for (final entry in decoded.entries) {
            if (entry.key is String && entry.value is String) {
              map[entry.key as String] = entry.value as String;
            }
          }
        }
      } on Object {
        // Reset corrupted snippet index.
      }
    }
  }

  map.remove(sessionId);
  map[sessionId] = snippet;
  while (map.length > _kMaxPreviewSnippetSessions) {
    map.remove(map.keys.first);
  }
  final encoded = jsonEncode(map);
  _snippetWriteCache[hostId] = (lastRaw: encoded, map: map);
  _previewSnippetsMemo.remove(hostId);
  try {
    await prefs.setString(key, encoded);
  } on Object {
    _snippetWriteCache.remove(hostId);
    // Best-effort snippet index persistence.
  }
}

/// Removes a deleted or archived session's persisted preview snippet AND
/// cold-start preview payload (when its `sessionId` matches) for [hostId].
Future<void> removeCachedPreviewSnippet(
  SharedPreferences? prefs,
  String hostId,
  String sessionId,
) => removeCachedPreviewSnippets(
  prefs,
  hostId,
  sessionId.isEmpty ? const <String>{} : <String>{sessionId},
);

/// Atomically removes a batch of deleted or archived sessions' persisted
/// preview snippets and cold-start preview payload for [hostId] in a single
/// read-modify-write cycle (eliminating concurrent RMW races when multiple
/// sessions are archived together).
Future<void> removeCachedPreviewSnippets(
  SharedPreferences? prefs,
  String hostId,
  Set<String> sessionIds,
) {
  if (hostId.isEmpty || sessionIds.isEmpty) return Future<void>.value();
  final targetIds = Set<String>.unmodifiable(sessionIds);
  markPreviewSessionsDeleted(hostId, targetIds);
  _snippetWriteCache.remove(hostId);
  _previewSnippetsMemo.remove(hostId);
  if (prefs == null) return Future<void>.value();

  return _enqueuePreviewIo(hostId, () async {
    _snippetWriteCache.remove(hostId);
    _previewSnippetsMemo.remove(hostId);

    final key = '$_kChatPreviewSnippetsKeyPrefix$hostId';
    final raw = prefs.getString(key);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<Object?, Object?>) {
          var removed = false;
          final map = <String, String>{};
          for (final entry in decoded.entries) {
            final entryKey = entry.key;
            if (entryKey is String && targetIds.contains(entryKey)) {
              removed = true;
              continue;
            }
            if (entryKey is String && entry.value is String) {
              map[entryKey] = entry.value as String;
            }
          }
          if (removed) {
            if (map.isEmpty) {
              await prefs.remove(key);
            } else {
              await prefs.setString(key, jsonEncode(map));
            }
          }
        }
      } on Object {
        // Best-effort cleanup.
      }
    }

    final previewKey = '$_kChatPreviewKeyPrefix$hostId';
    final rawPreview = prefs.getString(previewKey);
    if (rawPreview != null && rawPreview.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPreview);
        if (decoded is Map<Object?, Object?>) {
          final activePreviewId = decoded['sessionId'];
          if (activePreviewId is String && targetIds.contains(activePreviewId)) {
            await prefs.remove(previewKey);
          } else if (decoded['snippets'] is Map<Object?, Object?>) {
            final rawNested = decoded['snippets'] as Map<Object?, Object?>;
            var removedNested = false;
            final nested = <String, Object?>{};
            for (final entry in rawNested.entries) {
              final k = entry.key;
              if (k is String && targetIds.contains(k)) {
                removedNested = true;
                continue;
              }
              if (k is String) {
                nested[k] = entry.value;
              }
            }
            if (removedNested) {
              final updated = <String, Object?>{
                for (final entry in decoded.entries)
                  if (entry.key is String) entry.key as String: entry.value,
              };
              if (nested.isEmpty) {
                updated.remove('snippets');
              } else {
                updated['snippets'] = nested;
              }
              await prefs.setString(previewKey, jsonEncode(updated));
            }
          }
        }
      } on Object {
        // Best-effort cleanup.
      }
    }
    _snippetWriteCache.remove(hostId);
    _previewSnippetsMemo.remove(hostId);
  });
}

final Random _uuidRandom = Random.secure();

String _uuidV4() {
  final bytes = List<int>.generate(16, (_) => _uuidRandom.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// Adaptive 120Hz burst-coalescing delay for live streaming deltas.
///
/// With dual-sliver isolation keeping active streaming O(1), small chats run at
/// 16 ms (60–120Hz cadence), medium chats (40–199 items) at 32 ms, and very long
/// conversations (>= 200 items) at 120 ms.
Duration computeChatCoalesceDelay(int itemCount) {
  if (itemCount >= 200) return const Duration(milliseconds: 120);
  if (itemCount >= 40) return const Duration(milliseconds: 32);
  return const Duration(milliseconds: 16);
}

/// Optimistic user prompt rendered at 0ms while the Host commits the durable
/// `UserChatItem` carrying the matching [requestId].
class PendingUserMessage {
  const PendingUserMessage({
    required this.requestId,
    required this.text,
    this.imageCount = 0,
    this.fileCount = 0,
    this.error,
    required this.createdAt,
  });

  final String requestId;
  final String text;
  final int imageCount;
  final int fileCount;
  final String? error;
  final DateTime createdAt;

  PendingUserMessage copyWith({
    String? error,
    bool clearError = false,
  }) {
    return PendingUserMessage(
      requestId: requestId,
      text: text,
      imageCount: imageCount,
      fileCount: fileCount,
      error: clearError ? null : (error ?? this.error),
      createdAt: createdAt,
    );
  }
}

class _PendingPayload {
  const _PendingPayload({
    required this.requestId,
    required this.text,
    required this.images,
    required this.files,
  });

  final String requestId;
  final String text;
  final List<PromptImage> images;
  final List<({String name, Uint8List bytes})> files;
}

class _CachedChat {
  const _CachedChat({
    required this.sessionId,
    required this.transcript,
    required this.title,
    required this.items,
    required this.settledItems,
    required this.todos,
    required this.hasMoreHistory,
    required this.lastUsage,
    required this.currentProvider,
    required this.currentModel,
    required this.currentReasoningEffort,
    required this.estimatedBytes,
  });

  final String sessionId;
  final ChatTranscript transcript;
  final String? title;
  final List<ChatItem> items;
  final List<ChatItem> settledItems;
  final List<TodoItem> todos;
  final bool hasMoreHistory;
  final TokenUsage? lastUsage;
  final String? currentProvider;
  final String? currentModel;
  final String? currentReasoningEffort;
  final int estimatedBytes;
}

class _PendingPreviewSave {
  const _PendingPreviewSave({
    required this.key,
    required this.hostId,
    required this.sessionId,
    required this.items,
    required this.snippet,
    required this.deleteEpoch,
    this.title,
    this.provider,
    this.model,
    this.reasoningEffort,
  });

  final String key;
  final String hostId;
  final String sessionId;
  final List<ChatItem> items;
  final String snippet;
  final int deleteEpoch;
  final String? title;
  final String? provider;
  final String? model;
  final String? reasoningEffort;
}

class _HydratedChatPreview {
  const _HydratedChatPreview({
    required this.sessionId,
    required this.items,
    this.title,
    this.provider,
    this.model,
    this.reasoningEffort,
  });

  final String sessionId;
  final List<ChatItem> items;
  final String? title;
  final String? provider;
  final String? model;
  final String? reasoningEffort;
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
    this.pendingMessages = const [],
    this.commandNotice,
    this.isCachedPreview = false,
    this._settledItems,
    this._liveDraftItems,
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
  final List<PendingUserMessage> pendingMessages;
  final String? commandNotice;
  final bool isCachedPreview;
  final List<ChatItem>? _settledItems;
  final List<ChatItem>? _liveDraftItems;

  /// Returns `true` when [item] is an active streaming tail item (assistant
  /// draft or streaming tool call) isolated from [settledItems].
  static bool isStreamingTailItem(ChatItem item) =>
      (item is AssistantChatItem && item.streaming) ||
      (item is ToolChatItem && item.status == ToolStatus.streaming);

  /// Active streaming assistant bubble, or `null` when none is streaming.
  AssistantChatItem? get liveStreamingItem {
    final drafts = _liveDraftItems;
    if (drafts != null) {
      for (var i = drafts.length - 1; i >= 0; i--) {
        final item = drafts[i];
        if (item is AssistantChatItem && item.streaming) return item;
      }
      return null;
    }
    for (var i = items.length - 1; i >= 0; i--) {
      final item = items[i];
      if (item is AssistantChatItem && item.streaming) return item;
      if (!isStreamingTailItem(item)) break;
    }
    return null;
  }

  /// Active streaming tool-call card, or `null` when none is streaming.
  ToolChatItem? get liveStreamingToolItem {
    final drafts = _liveDraftItems;
    if (drafts != null) {
      for (var i = drafts.length - 1; i >= 0; i--) {
        final item = drafts[i];
        if (item is ToolChatItem && item.status == ToolStatus.streaming) return item;
      }
      return null;
    }
    if (items.isEmpty) return null;
    final last = items.last;
    return last is ToolChatItem && last.status == ToolStatus.streaming ? last : null;
  }

  /// All active live-tail draft items isolated from [settledItems] (streaming
  /// assistant bubbles and streaming tool calls).
  List<ChatItem> get liveTailItems {
    final drafts = _liveDraftItems;
    if (drafts != null) return drafts;
    if (items.isEmpty) return const <ChatItem>[];
    var start = items.length;
    while (start > 0 && isStreamingTailItem(items[start - 1])) {
      start--;
    }
    if (start == items.length) return const <ChatItem>[];
    return List<ChatItem>.unmodifiable(items.sublist(start));
  }

  /// Stable list reference of all durable/settled items preceding the live tail.
  ///
  /// [ChatController] preserves exact list identity across streaming ticks
  /// (both assistant text/thinking deltas and streaming tool calls) via
  /// `ChatTranscript.durableItems` so settled message lists skip rebuilds.
  List<ChatItem> get settledItems {
    final precomputed = _settledItems;
    if (precomputed != null) return precomputed;
    if (items.isEmpty) return items;
    var end = items.length;
    while (end > 0 && isStreamingTailItem(items[end - 1])) {
      end--;
    }
    if (end == items.length) return items;
    if (end == 0) return const <ChatItem>[];
    return List<ChatItem>.unmodifiable(items.sublist(0, end));
  }

  ChatViewState copyWith({
    String? sessionId,
    bool clearSessionId = false,
    List<ChatItem>? items,
    List<ChatItem>? settledItems,
    List<ChatItem>? liveDraftItems,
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
    List<PendingUserMessage>? pendingMessages,
    String? commandNotice,
    bool clearCommandNotice = false,
    bool? isCachedPreview,
  }) {
    final nextItems = items ?? this.items;
    final List<ChatItem>? nextSettled;
    if (settledItems != null) {
      nextSettled = settledItems;
    } else if (items == null) {
      nextSettled = _settledItems;
    } else {
      nextSettled = null;
    }
    final List<ChatItem>? nextLiveDrafts;
    if (liveDraftItems != null) {
      nextLiveDrafts = liveDraftItems;
    } else if (items == null) {
      nextLiveDrafts = _liveDraftItems;
    } else {
      nextLiveDrafts = null;
    }

    return ChatViewState(
      sessionId: clearSessionId ? null : (sessionId ?? this.sessionId),
      items: nextItems,
      settledItems: nextSettled,
      liveDraftItems: nextLiveDrafts,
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
      pendingMessages: pendingMessages ?? this.pendingMessages,
      commandNotice: clearCommandNotice ? null : (commandNotice ?? this.commandNotice),
      isCachedPreview: isCachedPreview ?? this.isCachedPreview,
    );
  }
}

/// Manages the active session's transcript stream, in-memory LRU transcript cache,
/// cold-start SWR preview, optimistic 0ms message echo, adaptive burst coalescing,
/// approvals/questions, model selection, message branching/editing, and history pagination.
class ChatController extends Notifier<ChatViewState> {
  int _connectionGen = 0;
  int _watchGen = 0;
  DshClient? _boundClient;
  SharedPreferences? _prefs;
  String _boundHostId = HostProfile.localId;
  bool _isLocalHost = true;
  String? _boundSessionId;
  int _boundSessionDeleteEpoch = 0;
  final Set<String> _deletedSessionIds = <String>{};
  ChatTranscript? _transcript;
  StreamSubscription<DshEvent>? _watchSub;
  StreamSubscription<HostEvent>? _hostEventSub;
  Timer? _flushTimer;
  Timer? _previewSaveTimer;
  _PendingPreviewSave? _pendingPreviewSave;
  static const int _kMaxRecentAttachments = 8;
  static const int memoryCacheMaxBytes = _kMemoryCacheMaxBytes;
  static const int recentAttachmentsMaxBytes = _kRecentAttachmentsMaxBytes;

  bool _lastReportedRunning = false;
  bool _creatingSessionForSend = false;
  String? _createdSessionIdForSend;
  Completer<({String? sessionId, Object? error})>? _pendingCreateSession;
  int? _pendingCreateSessionConnGen;
  int _inFlightSends = 0;
  bool _syncingHostSession = false;
  TokenUsage? _currentTurnUsage;
  int? _activeTurnStartSeq;
  int? _activeTurnNumber;
  bool _forking = false;
  bool _regenerating = false;
  ChatTelemetryController? _cachedTelemetry;

  final LinkedHashMap<String, _CachedChat> _memoryCache = LinkedHashMap<String, _CachedChat>();
  int _memoryCacheBytes = 0;

  @visibleForTesting
  bool hasMemoryCacheEntryForTest(String sessionId) => _memoryCache.containsKey(sessionId);

  bool _isSessionDeleted(String sessionId) =>
      _deletedSessionIds.contains(sessionId) ||
      (sessionId == _boundSessionId &&
          _currentPreviewDeleteEpoch(_boundHostId, sessionId) != _boundSessionDeleteEpoch);
  final Map<String, _PendingPayload> _pendingPayloads = {};
  final LinkedHashMap<
    String,
    ({List<PromptImage> images, List<({String name, Uint8List bytes})> files, int estimatedBytes})
  >
  _recentSentAttachments = LinkedHashMap();
  int _recentSentAttachmentsBytes = 0;

  @override
  ChatViewState build() {
    final initialConn = ref.read(connectionProvider);
    final initialClient = initialConn.client;
    final initialHostId = initialConn.host.id;
    final initialIsLocal = initialConn.host.isLocal;
    final initialSessionId = ref.read(activeSessionIdProvider);

    _boundClient = initialClient;
    _prefs = _tryReadPrefs();
    _boundHostId = initialHostId;
    _isLocalHost = initialIsLocal;
    _boundSessionId = initialSessionId;
    _boundSessionDeleteEpoch = initialSessionId != null
        ? _currentPreviewDeleteEpoch(initialHostId, initialSessionId)
        : 0;

    ref.listen<({String hostId, DshClient? client, bool isLocal})>(
      connectionProvider.select(
        (c) => (hostId: c.host.id, client: c.client, isLocal: c.host.isLocal),
      ),
      (previous, next) {
        final hostChanged = previous != null && previous.hostId != next.hostId;
        final previousIsLocal = _isLocalHost;
        if (!hostChanged && identical(next.client, _boundClient)) {
          _isLocalHost = next.isLocal;
          return;
        }
        _onConnectionChanged(
          next.client,
          hostId: next.hostId,
          isLocalHost: next.isLocal,
          previousIsLocal: previousIsLocal,
          hostChanged: hostChanged,
        );
      },
    );

    ref.listen<String?>(
      activeSessionIdProvider,
      (previous, next) {
        if (_syncingHostSession) return;
        if (previous == next && next == _boundSessionId) return;
        _onSessionChanged(next);
      },
    );

    // Keep memory cache in sync when sessions are permanently deleted or archived.
    ref.listen<List<SessionSummary>>(
      sessionsProvider.select((s) => s.sessions),
      (previous, next) {
        final liveIds = {for (final s in next) s.sessionId};
        for (final id in liveIds) {
          _deletedSessionIds.remove(id);
        }
        if (previous == null || previous.isEmpty) return;
        for (final prev in previous) {
          if (!liveIds.contains(prev.sessionId)) {
            _deletedSessionIds.add(prev.sessionId);
            _removeMemoryCacheEntry(prev.sessionId);
            if (_pendingPreviewSave?.sessionId == prev.sessionId) {
              _cancelPendingPreviewSave();
            }
          }
        }
      },
    );

    ref.onDispose(() {
      _connectionGen++;
      _watchGen++;
      _cachedTelemetry = null;
      _completePendingCreateSession(null, null);
      unawaited(_flushPreviewSaveNow());
      _cleanupWatch();
      _cleanupHostEvents();
      if (_lastReportedRunning) {
        _syncRunningActivity(false, isLocalHost: _isLocalHost);
      }
    });

    final preview = initialSessionId != null
        ? _readChatPreview(initialHostId, expectedSessionId: initialSessionId)
        : null;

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

    if (preview != null && preview.items.isNotEmpty) {
      return ChatViewState(
        sessionId: initialSessionId,
        items: preview.items,
        settledItems: preview.items,
        title: preview.title,
        currentProvider: preview.provider,
        currentModel: preview.model,
        currentReasoningEffort: preview.reasoningEffort,
        isCachedPreview: true,
      );
    }

    return ChatViewState(sessionId: initialSessionId);
  }

  /// Number of session transcripts currently retained in the in-memory LRU cache.
  int get memoryCacheCount => _memoryCache.length;

  /// Estimated retained bytes in the in-memory transcript LRU cache (capped at 24 MiB).
  int get memoryCacheBytes => _memoryCacheBytes;

  /// Estimated retained bytes in the recent-sent attachments cache (capped at 16 MiB).
  int get recentSentAttachmentsBytes => _recentSentAttachmentsBytes;

  /// Drops all in-memory cached transcripts (e.g. under Android memory pressure).
  void clearMemoryCache() {
    _memoryCache.clear();
    _memoryCacheBytes = 0;
    _recentSentAttachments.clear();
    _recentSentAttachmentsBytes = 0;
  }

  /// Flushes any pending debounced chat preview & snippet disk writes immediately.
  Future<void> flushCacheNow() => _flushPreviewSaveNow();

  void clearCommandNotice() {
    if (state.commandNotice == null) return;
    state = state.copyWith(clearCommandNotice: true);
  }

  /// Dismisses the active chat error banner and clears any failed-prompt banner CTA.
  void dismissError() {
    if (state.error == null && state.lastFailedPrompt == null) return;
    state = state.copyWith(clearError: true, clearLastFailedPrompt: true);
  }

  void dismissPendingMessage(String requestId) {
    _pendingPayloads.remove(requestId);
    final next = [
      for (final msg in state.pendingMessages)
        if (msg.requestId != requestId) msg,
    ];
    if (next.length == state.pendingMessages.length) return;
    state = state.copyWith(
      pendingMessages: List<PendingUserMessage>.unmodifiable(next),
      clearError: next.every((m) => m.error == null),
    );
  }

  Future<void> retryPendingMessage(String requestId) async {
    final payload = _pendingPayloads[requestId];
    PendingUserMessage? existing;
    for (final msg in state.pendingMessages) {
      if (msg.requestId == requestId) {
        existing = msg;
        break;
      }
    }
    if (payload == null && existing == null) return;

    await sendMessage(
      payload?.text ?? existing!.text,
      images: payload?.images ?? const [],
      files: payload?.files ?? const [],
      retryRequestId: requestId,
    );
  }

  void _completePendingCreateSession(String? sessionId, Object? error) {
    final pending = _pendingCreateSession;
    _pendingCreateSession = null;
    _pendingCreateSessionConnGen = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete((sessionId: sessionId, error: error));
    }
  }

  void _onConnectionChanged(
    DshClient? client, {
    required String hostId,
    required bool isLocalHost,
    required bool previousIsLocal,
    required bool hostChanged,
  }) {
    final connGen = ++_connectionGen;
    final previousSessionId = _boundSessionId;
    _watchGen++;
    _creatingSessionForSend = false;
    _createdSessionIdForSend = null;
    _completePendingCreateSession(null, null);
    _inFlightSends = 0;
    _currentTurnUsage = null;
    _activeTurnStartSeq = null;
    _activeTurnNumber = null;
    final previousWasDeleted = previousSessionId != null && _isSessionDeleted(previousSessionId);
    if (!hostChanged && !previousWasDeleted) {
      _stashCurrentSessionToMemoryCache();
    } else if (previousWasDeleted) {
      _removeMemoryCacheEntry(previousSessionId);
      if (_pendingPreviewSave?.sessionId == previousSessionId) {
        _cancelPendingPreviewSave();
      }
    }
    unawaited(_flushPreviewSaveNow());
    _cleanupWatch();
    _cleanupHostEvents();
    _boundClient = client;
    _boundHostId = hostId;
    _isLocalHost = isLocalHost;

    if (hostChanged) {
      _memoryCache.clear();
      _memoryCacheBytes = 0;
      _deletedSessionIds.clear();
      _pendingPayloads.clear();
      _recentSentAttachments.clear();
      _recentSentAttachmentsBytes = 0;
    }

    if (_lastReportedRunning) {
      _syncRunningActivity(false, isLocalHost: previousIsLocal);
    }
    _telemetry()?.reset();

    if (hostChanged) {
      final activeNotifier = ref.read(activeSessionIdProvider.notifier);
      if (activeNotifier.ownerHostId != hostId) {
        _syncingHostSession = true;
        try {
          activeNotifier.syncToHost(hostId);
        } finally {
          _syncingHostSession = false;
        }
      }
    }

    final activeNotifier = ref.read(activeSessionIdProvider.notifier);
    final sessionId = (hostChanged && activeNotifier.ownerHostId != hostId)
        ? null
        : ref.read(activeSessionIdProvider);
    _boundSessionId = sessionId;
    _boundSessionDeleteEpoch = sessionId != null
        ? _currentPreviewDeleteEpoch(hostId, sessionId)
        : 0;

    final preservedPending =
        (!hostChanged && sessionId == previousSessionId)
        ? state.pendingMessages
        : const <PendingUserMessage>[];

    // On same-host reconnect (e.g. tunnel auto-recovery), reuse warm memory cache
    // so the conversation stays visible while the fresh watch resumes cleanly.
    final cached = (!hostChanged && sessionId != null) ? _takeCachedSession(sessionId) : null;
    if (cached != null) {
      final restoredItems = _settledOnlyItems(cached.settledItems);
      state = ChatViewState(
        sessionId: sessionId,
        items: restoredItems,
        settledItems: restoredItems,
        running: false,
        title: cached.title,
        todos: cached.todos,
        hasMoreHistory: cached.hasMoreHistory,
        lastUsage: cached.lastUsage,
        currentProvider: cached.currentProvider ?? state.currentProvider,
        currentModel: cached.currentModel ?? state.currentModel,
        currentReasoningEffort: cached.currentReasoningEffort ?? state.currentReasoningEffort,
        catalog: state.catalog,
        pendingMessages: preservedPending,
      );
    } else {
      final preview = sessionId != null
          ? _readChatPreview(hostId, expectedSessionId: sessionId)
          : null;
      if (preview != null && preview.items.isNotEmpty) {
        state = ChatViewState(
          sessionId: sessionId,
          items: preview.items,
          settledItems: preview.items,
          title: preview.title,
          currentProvider: preview.provider,
          currentModel: preview.model,
          currentReasoningEffort: preview.reasoningEffort,
          pendingMessages: preservedPending,
          isCachedPreview: true,
        );
      } else {
        state = ChatViewState(
          sessionId: sessionId,
          pendingMessages: preservedPending,
        );
      }
    }

    if (client == null) return;

    _subscribeHostEvents(client, connGen);
    unawaited(_loadCatalog(client, connGen));
    if (sessionId != null) {
      _startWatch(
        client,
        sessionId,
        ++_watchGen,
        existingTranscript: cached?.transcript,
        resumeFromSeq: (cached != null && cached.transcript.cursor >= 0)
            ? cached.transcript.cursor
            : null,
      );
    }
  }

  void _onSessionChanged(String? sessionId) {
    // Guard against cross-host session/follow leaks during a host switch if
    // activeSessionIdProvider updates before ChatController's connection listener.
    if (sessionId != null) {
      final connHostId = ref.read(connectionProvider.exists)
          ? ref.read(connectionProvider).host.id
          : _boundHostId;
      final activeOwner = ref.read(activeSessionIdProvider.notifier).ownerHostId;
      if (connHostId != _boundHostId || activeOwner != _boundHostId) {
        return;
      }
    }

    final previousSessionId = _boundSessionId;
    final previousWasDeleted = previousSessionId != null && _isSessionDeleted(previousSessionId);
    if (previousSessionId != null && previousSessionId != sessionId) {
      if (previousWasDeleted) {
        _removeMemoryCacheEntry(previousSessionId);
        if (_pendingPreviewSave?.sessionId == previousSessionId) {
          _cancelPendingPreviewSave();
        }
      } else {
        _stashCurrentSessionToMemoryCache();
        if (!state.isCachedPreview && state.items.isNotEmpty) {
          _schedulePreviewSave();
        }
      }
    }

    _boundSessionId = sessionId;
    _boundSessionDeleteEpoch = sessionId != null
        ? _currentPreviewDeleteEpoch(_boundHostId, sessionId)
        : 0;
    if (sessionId != null) {
      _deletedSessionIds.remove(sessionId);
    }
    final watchGen = ++_watchGen;
    _cleanupWatch();

    if (_lastReportedRunning) {
      _syncRunningActivity(false, isLocalHost: _isLocalHost);
    }

    final preserveOptimisticSend =
        _creatingSessionForSend &&
        sessionId != null &&
        _createdSessionIdForSend == sessionId;
    _creatingSessionForSend = false;
    _createdSessionIdForSend = null;
    _currentTurnUsage = null;
    _activeTurnStartSeq = null;
    _activeTurnNumber = null;
    if (!preserveOptimisticSend) {
      _completePendingCreateSession(null, null);
      _inFlightSends = 0;
      _pendingPayloads.clear();
      _telemetry()?.reset();
    }

    final defaultSelection = state.catalog?.defaultSelection;
    final cached = sessionId != null ? _takeCachedSession(sessionId) : null;

    if (cached != null) {
      // 0ms instant switch from warm in-memory LRU transcript cache.
      final restoredItems = _settledOnlyItems(cached.settledItems);
      state = ChatViewState(
        sessionId: sessionId,
        items: restoredItems,
        settledItems: restoredItems,
        running: false,
        title: cached.title,
        todos: cached.todos,
        hasMoreHistory: cached.hasMoreHistory,
        lastUsage: cached.lastUsage,
        catalog: state.catalog,
        currentProvider: cached.currentProvider ?? defaultSelection?.provider,
        currentModel: cached.currentModel ?? defaultSelection?.model,
        currentReasoningEffort: cached.currentReasoningEffort ?? defaultSelection?.reasoningEffort,
        pendingMessages: preserveOptimisticSend ? state.pendingMessages : const [],
        sending: preserveOptimisticSend ? state.sending : false,
        isCachedPreview: false,
      );
    } else {
      final preview = (!preserveOptimisticSend && sessionId != null)
          ? _readChatPreview(_boundHostId, expectedSessionId: sessionId)
          : null;
      if (preview != null && preview.items.isNotEmpty) {
        state = ChatViewState(
          sessionId: sessionId,
          items: preview.items,
          settledItems: preview.items,
          title: preview.title,
          catalog: state.catalog,
          currentProvider: preview.provider ?? defaultSelection?.provider,
          currentModel: preview.model ?? defaultSelection?.model,
          currentReasoningEffort: preview.reasoningEffort ?? defaultSelection?.reasoningEffort,
          isCachedPreview: true,
        );
      } else {
        state = ChatViewState(
          sessionId: sessionId,
          sending: preserveOptimisticSend ? state.sending : false,
          pendingMessages: preserveOptimisticSend ? state.pendingMessages : const [],
          catalog: state.catalog,
          currentProvider: preserveOptimisticSend ? state.currentProvider : defaultSelection?.provider,
          currentModel: preserveOptimisticSend ? state.currentModel : defaultSelection?.model,
          currentReasoningEffort: preserveOptimisticSend
              ? state.currentReasoningEffort
              : defaultSelection?.reasoningEffort,
        );
      }
    }

    final client = _boundClient ?? ref.read(connectionProvider).client;
    if (client != null && sessionId != null) {
      _startWatch(
        client,
        sessionId,
        watchGen,
        existingTranscript: cached?.transcript,
        resumeFromSeq: (cached != null && cached.transcript.cursor >= 0)
            ? cached.transcript.cursor
            : null,
      );
    }
  }

  void _removeMemoryCacheEntry(String sessionId) {
    final removed = _memoryCache.remove(sessionId);
    if (removed != null) {
      _memoryCacheBytes = (_memoryCacheBytes - removed.estimatedBytes).clamp(0, 1 << 62);
    }
  }

  static int _estimateCachedChatBytes(List<ChatItem> items, {int logEventCount = 0}) {
    var total = 4096 + logEventCount * 256;
    for (final item in items) {
      switch (item) {
        case UserChatItem():
          total += 256 + item.text.length * 4 + item.images.length * 256 + item.files.length * 256;
        case AssistantChatItem():
          total += 320 + item.text.length * 4 + item.reasoning.length * 4;
        case ToolChatItem():
          var resultChars = 0;
          for (final part in item.resultParts) {
            switch (part) {
              case TextPart(:final text):
                resultChars += text.length;
              case ReasoningPart(:final text):
                resultChars += text.length;
              case ToolCallPart(:final name, :final arguments):
                resultChars += name.length + arguments.length;
              case ImagePart() || FilePart() || UnknownPart():
                resultChars += 64;
            }
          }
          total += 384 + item.name.length * 4 + item.arguments.length * 4 + resultChars * 4;
        case NoticeChatItem():
          total += 192 + item.text.length * 4;
      }
    }
    return total;
  }

  void _stashCurrentSessionToMemoryCache() {
    final sid = _boundSessionId;
    final transcript = _transcript;
    if (sid == null || transcript == null || transcript.cursor < 0 || state.isCachedPreview) {
      return;
    }
    final settled = _settledOnlyItems(state.settledItems);
    final estimatedBytes = _estimateCachedChatBytes(settled, logEventCount: transcript.events.length);
    _removeMemoryCacheEntry(sid);
    // Enforce hard 24 MiB ceiling so a single gigantic transcript never busts LMK budget.
    if (estimatedBytes > _kMemoryCacheMaxBytes) {
      return;
    }
    _memoryCache[sid] = _CachedChat(
      sessionId: sid,
      transcript: transcript,
      title: state.title,
      items: settled,
      settledItems: settled,
      todos: state.todos,
      hasMoreHistory: state.hasMoreHistory,
      lastUsage: state.lastUsage,
      currentProvider: state.currentProvider,
      currentModel: state.currentModel,
      currentReasoningEffort: state.currentReasoningEffort,
      estimatedBytes: estimatedBytes,
    );
    _memoryCacheBytes += estimatedBytes;
    while (_memoryCache.length > _kMemoryCacheCapacity ||
        (_memoryCache.length > 1 && _memoryCacheBytes > _kMemoryCacheMaxBytes)) {
      _removeMemoryCacheEntry(_memoryCache.keys.first);
    }
    if (_memoryCacheBytes > _kMemoryCacheMaxBytes && _memoryCache.isNotEmpty) {
      _removeMemoryCacheEntry(_memoryCache.keys.first);
    }
  }

  static List<ChatItem> _settledOnlyItems(List<ChatItem> items) {
    var end = items.length;
    while (end > 0) {
      if (ChatViewState.isStreamingTailItem(items[end - 1])) {
        end--;
      } else {
        break;
      }
    }
    if (end == items.length) return items;
    if (end == 0) return const <ChatItem>[];
    return List<ChatItem>.unmodifiable(items.sublist(0, end));
  }

  _CachedChat? _takeCachedSession(String sessionId) {
    final cached = _memoryCache.remove(sessionId);
    if (cached != null) {
      _memoryCacheBytes = (_memoryCacheBytes - cached.estimatedBytes).clamp(0, 1 << 62);
    }
    return cached;
  }

  void _subscribeHostEvents(DshClient client, int connGen) {
    _hostEventSub = client.mux.hostEvents.listen(
      (event) {
        if (!ref.mounted || connGen != _connectionGen) return;
        if (event is SessionRemovedEvent) {
          _deletedSessionIds.add(event.sessionId);
          markPreviewSessionsDeleted(_boundHostId, <String>{event.sessionId});
          _removeMemoryCacheEntry(event.sessionId);
          if (_pendingPreviewSave?.sessionId == event.sessionId) {
            _cancelPendingPreviewSave();
          }
        } else if (event is CredentialUpdatedEvent ||
            (event is SettingsUpdatedEvent && event.namespace == piAiSettingsNs)) {
          unawaited(_loadCatalog(client, connGen));
        }
      },
      onError: (Object _) {},
    );
  }

  void _startWatch(
    DshClient client,
    String sessionId,
    int watchGen, {
    ChatTranscript? existingTranscript,
    int? resumeFromSeq,
  }) {
    existingTranscript?.clearPendingHostRequests();
    final transcript = existingTranscript ?? ChatTranscript();
    _transcript = transcript;
    _watchSub = client
        .watch(
          sessionId,
          options: WatchOptions(
            assistantStream: true,
            resumeFromSeq: resumeFromSeq,
          ),
        )
        .listen(
          (event) {
            if (!ref.mounted || watchGen != _watchGen) return;
            _onWatchEvent(event, transcript, sessionId);
          },
          onError: (Object error, StackTrace _) {
            if (!ref.mounted || watchGen != _watchGen) return;
            final hadPendingDeltaFlush = _flushTimer?.isActive ?? false;
            _flushTimer?.cancel();
            _flushTimer = null;
            if (hadPendingDeltaFlush && identical(_transcript, transcript)) {
              _publishTranscript(transcript, sessionId, deltaOnly: true);
            }
            if (_lastReportedRunning) {
              _syncRunningActivity(false, isLocalHost: _isLocalHost);
            }
            _telemetry()?.onTurnEnded();
            state = state.copyWith(
              running: false,
              error: formatFeatherError(error),
            );
          },
          onDone: () {
            if (!ref.mounted || watchGen != _watchGen) return;
            final hadPendingDeltaFlush = _flushTimer?.isActive ?? false;
            _flushTimer?.cancel();
            _flushTimer = null;
            if (hadPendingDeltaFlush && identical(_transcript, transcript)) {
              _publishTranscript(transcript, sessionId, deltaOnly: true);
            }
            if (_lastReportedRunning) {
              _syncRunningActivity(false, isLocalHost: _isLocalHost);
            }
            _telemetry()?.onTurnEnded();
            if (state.running) {
              state = state.copyWith(running: false);
            }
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
    final wasRunning = transcript.running;
    final applied = transcript.apply(event);
    final visualChanged = applied && transcript.lastApplyChangedView;

    // Feed isolated telemetry provider without triggering ChatViewState rebuilds,
    // binding TokenUsage strictly to the active turn (never borrowing prior turns).
    if (event is SessionSnapshotEvent) {
      _currentTurnUsage = null;
      _activeTurnStartSeq = null;
      _activeTurnNumber = null;
      for (var i = event.events.length - 1; i >= 0; i--) {
        final e = event.events[i];
        if (e is TurnEndedEvent) break;
        if (e is TurnStartedEvent) {
          _activeTurnStartSeq = e.seq;
          _activeTurnNumber = e.turn;
          break;
        }
      }
      if ((event.activeAttempt != null || transcript.running) &&
          !(ref.mounted && ref.read(chatTelemetryProvider).active)) {
        _telemetry()?.onJoinedMidStream();
      }
    } else if (event is TurnStartedEvent) {
      _currentTurnUsage = null;
      _activeTurnStartSeq = event.seq;
      _activeTurnNumber = event.turn;
      if (!(ref.mounted && ref.read(chatTelemetryProvider).active)) {
        _telemetry()?.onTurnStarted();
      }
    } else if (event is AssistantChunkEvent) {
      final chunk = event.chunk;
      if (chunk is TextDeltaChunk) {
        _telemetry()?.onChunkDelta(chunk.text.length);
      } else if (chunk is ReasoningDeltaChunk) {
        _telemetry()?.onChunkDelta(chunk.text.length);
      } else if (chunk is UsageChunk) {
        _currentTurnUsage = chunk.usage;
      }
    } else if (event is AssistantMessageEvent) {
      if (event.usage != null) {
        _currentTurnUsage = event.usage;
      }
    } else if (event is TurnEndedEvent) {
      final turnStartSeq = _activeTurnNumber == event.turn ? _activeTurnStartSeq : null;
      final turnUsage =
          _extractTurnUsage(transcript, event.turn, turnStartSeq: turnStartSeq) ??
          _currentTurnUsage;
      _currentTurnUsage = null;
      _activeTurnStartSeq = null;
      _activeTurnNumber = null;
      _telemetry()?.onTurnEnded(usage: turnUsage);
    }

    if (event is SessionErrorEvent) {
      _flushTimer?.cancel();
      _flushTimer = null;
      final turnUsage = _currentTurnUsage;
      _currentTurnUsage = null;
      _activeTurnStartSeq = null;
      _activeTurnNumber = null;
      _telemetry()?.onTurnEnded(usage: turnUsage);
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
      if (!visualChanged) return;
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
    // and durable messages appear without artificial latency. Never drop pending
    // buffered deltas when a no-op non-delta event arrives while _flushTimer is active.
    final hadPendingDeltaFlush = _flushTimer?.isActive ?? false;
    _flushTimer?.cancel();
    _flushTimer = null;
    if (visualChanged || modelUpdate != null || event is SessionSnapshotEvent) {
      _publishTranscript(
        transcript,
        sessionId,
        modelSelection: modelUpdate,
        clearError: event is SessionSnapshotEvent,
      );
    } else if (hadPendingDeltaFlush) {
      _publishTranscript(transcript, sessionId, deltaOnly: true);
    }

    // Persist lightweight SWR preview on turn completion or fresh snapshot.
    final nowRunning = transcript.running;
    if (event is TurnEndedEvent || (wasRunning && !nowRunning) || event is SessionSnapshotEvent) {
      if (wasRunning && !nowRunning && event is! TurnEndedEvent) {
        final turnUsage = _currentTurnUsage;
        _currentTurnUsage = null;
        _activeTurnStartSeq = null;
        _activeTurnNumber = null;
        _telemetry()?.onTurnEnded(usage: turnUsage);
      }
      if (transcript.items.isNotEmpty) {
        _schedulePreviewSave();
      }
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

    final durable = transcript.durableItems;
    final liveDrafts = transcript.liveDraftItems;
    // O(1) zero-copy views: `transcript.items` is either `durable` or an
    // immutable `_ConcatListView(durable, liveDrafts)`, and `durable` keeps
    // identical object identity across streaming text AND tool-call ticks.
    final items = transcript.items;
    final settledItems = identical(state.settledItems, durable)
        ? state.settledItems
        : durable;

    // Hot path for live streaming text/thinking/tool-call deltas: reuse
    // unchanged secondary slices AND settledItems by identical reference in O(1)
    // so Riverpod `.select(...)` subscribers skip rebuilds completely.
    if (deltaOnly && modelSelection == null && error == null && !clearError && !state.isCachedPreview) {
      state = state.copyWith(
        sessionId: sessionId,
        items: items,
        settledItems: settledItems,
        liveDraftItems: liveDrafts,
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
    final nextPending = _reconcilePendingMessages(state.pendingMessages, items);

    state = state.copyWith(
      sessionId: sessionId,
      items: items,
      settledItems: settledItems,
      liveDraftItems: liveDrafts,
      running: running,
      title: transcript.title,
      clearTitle: transcript.title == null,
      pendingApprovals: nextApprovals,
      pendingQuestions: nextQuestions,
      hasMoreHistory: transcript.hasMoreHistory,
      todos: todos,
      lastUsage: lastUsage,
      clearLastUsage: lastUsage == null,
      pendingMessages: nextPending,
      currentProvider: modelSelection?.provider ?? state.currentProvider,
      currentModel: modelSelection?.model ?? state.currentModel,
      currentReasoningEffort: modelSelection != null
          ? modelSelection.reasoningEffort
          : state.currentReasoningEffort,
      clearReasoningEffort: modelSelection != null && modelSelection.reasoningEffort == null,
      error: error,
      clearError: clearError,
      isCachedPreview: false,
    );
  }

  List<PendingUserMessage> _reconcilePendingMessages(
    List<PendingUserMessage> pending,
    List<ChatItem> items,
  ) {
    if (pending.isEmpty) return pending;

    var oldestPending = pending.first.createdAt;
    for (var i = 1; i < pending.length; i++) {
      final created = pending[i].createdAt;
      if (created.isBefore(oldestPending)) {
        oldestPending = created;
      }
    }
    final cutoffTime = oldestPending.subtract(const Duration(seconds: 60));

    final committedRequestIds = <String>{};
    final recentUnkeyedUsers = <UserChatItem>[];
    const minTailScan = 20;
    const hardTailCap = 60;
    var scanned = 0;
    var passedCutoff = false;
    for (var i = items.length - 1; i >= 0; i--) {
      final item = items[i];
      final itemTime = switch (item) {
        UserChatItem(:final time) => time,
        AssistantChatItem(:final time) => time,
        _ => null,
      };
      if (itemTime != null && itemTime.isBefore(cutoffTime)) {
        passedCutoff = true;
      }
      if (scanned >= hardTailCap || (scanned >= minTailScan && passedCutoff)) {
        break;
      }
      scanned++;
      if (item is! UserChatItem) continue;
      if (item.requestId != null && item.requestId!.isNotEmpty) {
        committedRequestIds.add(item.requestId!);
      } else {
        recentUnkeyedUsers.add(item);
      }
    }

    var changed = false;
    final remaining = <PendingUserMessage>[];
    for (final msg in pending) {
      if (committedRequestIds.contains(msg.requestId)) {
        final payload = _pendingPayloads.remove(msg.requestId);
        if (payload != null) _rememberRecentAttachments(payload);
        changed = true;
        continue;
      }
      // Fallback for legacy hosts that do not echo `requestId` on user/message.
      if (msg.error == null && recentUnkeyedUsers.isNotEmpty) {
        final msgText = msg.text.trim();
        final matchedIndex = recentUnkeyedUsers.indexWhere(
          (u) =>
              u.text.trim() == msgText &&
              u.time.difference(msg.createdAt).inSeconds.abs() <= 30,
        );
        if (matchedIndex >= 0) {
          recentUnkeyedUsers.removeAt(matchedIndex);
          final payload = _pendingPayloads.remove(msg.requestId);
          if (payload != null) _rememberRecentAttachments(payload);
          changed = true;
          continue;
        }
      }
      remaining.add(msg);
    }

    if (!changed) return pending;
    return remaining.isEmpty
        ? const <PendingUserMessage>[]
        : List<PendingUserMessage>.unmodifiable(remaining);
  }

  static bool _sameTodoList(List<TodoItem> current, List<TodoItem>? incoming) {
    if (incoming == null || incoming.isEmpty) return current.isEmpty;
    if (identical(current, incoming)) return true;
    if (current.length != incoming.length) return false;
    for (var i = 0; i < current.length; i++) {
      final a = current[i];
      final b = incoming[i];
      if (!identical(a, b) && (a.status != b.status || a.content != b.content)) {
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

  static int _estimatePayloadAttachmentBytes(_PendingPayload payload) {
    var total = 0;
    for (final img in payload.images) {
      total += img.base64Data.length + img.mediaType.length + (img.name?.length ?? 0) + 64;
    }
    for (final file in payload.files) {
      total += file.bytes.length + file.name.length + 64;
    }
    return total;
  }

  void _rememberRecentAttachments(_PendingPayload payload) {
    if (payload.images.isEmpty && payload.files.isEmpty) return;
    final prev = _recentSentAttachments.remove(payload.requestId);
    if (prev != null) {
      _recentSentAttachmentsBytes =
          (_recentSentAttachmentsBytes - prev.estimatedBytes).clamp(0, 1 << 62);
    }
    final estimatedBytes = _estimatePayloadAttachmentBytes(payload);
    if (estimatedBytes > _kRecentAttachmentsMaxBytes) {
      return;
    }
    _recentSentAttachments[payload.requestId] = (
      images: List<PromptImage>.unmodifiable(payload.images),
      files: List<({String name, Uint8List bytes})>.unmodifiable(payload.files),
      estimatedBytes: estimatedBytes,
    );
    _recentSentAttachmentsBytes += estimatedBytes;
    while (_recentSentAttachments.length > _kMaxRecentAttachments ||
        _recentSentAttachmentsBytes > _kRecentAttachmentsMaxBytes) {
      if (_recentSentAttachments.isEmpty) break;
      final evicted = _recentSentAttachments.remove(_recentSentAttachments.keys.first);
      if (evicted != null) {
        _recentSentAttachmentsBytes =
            (_recentSentAttachmentsBytes - evicted.estimatedBytes).clamp(0, 1 << 62);
      }
    }
  }

  void _syncRunningActivity(bool running, {required bool isLocalHost}) {
    _lastReportedRunning = running;
    if (!isLocalHost) return;
    try {
      unawaited(ref.read(runtimeStatusProvider.notifier).setTurnRunning(running));
    } on Object {
      // Ignore if runtimeStatusProvider is unavailable during teardown.
    }
    try {
      ref.read(engineHibernatedProvider.notifier).onTurnActivityChanged(running);
    } on Object {
      // Ignore if auto-hibernate provider is not active in isolated tests.
    }
  }

  ChatTelemetryController? _telemetry() {
    if (!ref.mounted) return null;
    final cached = _cachedTelemetry;
    if (cached != null) return cached;
    try {
      return _cachedTelemetry = ref.read(chatTelemetryProvider.notifier);
    } on Object {
      return null;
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

  void _failPreservedPendingIfSameHost({
    required String? requestId,
    required String sendHostId,
    required String? expectedSessionId,
    required String trimmedPrompt,
    required String message,
  }) {
    if (!ref.mounted || requestId == null || _boundHostId != sendHostId) return;
    if (expectedSessionId != null && state.sessionId != expectedSessionId) return;
    if (!state.pendingMessages.any((m) => m.requestId == requestId)) return;

    final updatedPending = List<PendingUserMessage>.unmodifiable([
      for (final msg in state.pendingMessages)
        if (msg.requestId == requestId) msg.copyWith(error: message) else msg,
    ]);
    state = state.copyWith(
      pendingMessages: updatedPending,
      error: message,
      lastFailedPrompt: trimmedPrompt.isNotEmpty ? trimmedPrompt : null,
      clearLastFailedPrompt: trimmedPrompt.isEmpty,
    );
  }

  Future<void> sendMessage(
    String text, {
    List<PromptImage> images = const [],
    List<({String name, Uint8List bytes})> files = const [],
    String? retryRequestId,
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

    final connGen = _connectionGen;
    final sendHostId = _boundHostId;
    final hadSession = (state.sessionId ?? ref.read(activeSessionIdProvider)) != null;
    final pendingProvider = state.currentProvider;
    final pendingModel = state.currentModel;
    final pendingEffort = state.currentReasoningEffort;
    final defaultSelection = state.catalog?.defaultSelection;
    final isSlashCommand = trimmed.startsWith('/') && images.isEmpty && files.isEmpty;

    _inFlightSends++;
    var decrementedInFlight = false;
    void finishSendCounter() {
      if (decrementedInFlight) return;
      decrementedInFlight = true;
      if (connGen == _connectionGen && _inFlightSends > 0) {
        _inFlightSends--;
      }
    }

    String? requestId;
    if (!isSlashCommand) {
      requestId = retryRequestId ?? _uuidV4();
      final pendingEntry = PendingUserMessage(
        requestId: requestId,
        text: trimmed.isEmpty ? '' : text,
        imageCount: images.length,
        fileCount: files.length,
        createdAt: DateTime.now(),
      );
      _pendingPayloads[requestId] = _PendingPayload(
        requestId: requestId,
        text: text,
        images: images,
        files: files,
      );

      final updatedPending = <PendingUserMessage>[
        for (final existing in state.pendingMessages)
          if (existing.requestId != requestId) existing,
        pendingEntry,
      ];

      // 0ms optimistic instant echo before any network round-trip.
      state = state.copyWith(
        sending: true,
        pendingMessages: List<PendingUserMessage>.unmodifiable(updatedPending),
        clearError: true,
        clearLastFailedPrompt: true,
        clearCommandNotice: true,
      );
      _currentTurnUsage = null;
      _telemetry()?.onTurnStarted();
    } else {
      state = state.copyWith(
        sending: true,
        clearError: true,
        clearLastFailedPrompt: true,
        clearCommandNotice: true,
      );
    }

    var activeWatchGen = _watchGen;
    String? sid = state.sessionId ?? ref.read(activeSessionIdProvider);

    try {
      if (sid == null) {
        final existingCreate = _pendingCreateSession;
        if (existingCreate != null && _pendingCreateSessionConnGen == connGen) {
          // Another send on this blank chat is already creating the session;
          // attach to that exact session instead of creating a duplicate.
          final outcome = await existingCreate.future;
          if (!ref.mounted) return;
          if (connGen != _connectionGen) {
            _failPreservedPendingIfSameHost(
              requestId: requestId,
              sendHostId: sendHostId,
              expectedSessionId: sid,
              trimmedPrompt: trimmed,
              message: 'Connection was reset before the message was sent.',
            );
            return;
          }
          if (outcome.error != null) {
            throw outcome.error!;
          }
          final joinedSid = outcome.sessionId;
          if (joinedSid == null || joinedSid.isEmpty || _boundSessionId != joinedSid) {
            _failPreservedPendingIfSameHost(
              requestId: requestId,
              sendHostId: sendHostId,
              expectedSessionId: sid,
              trimmedPrompt: trimmed,
              message: 'Session changed before the message was sent.',
            );
            return;
          }
          sid = joinedSid;
          activeWatchGen = _watchGen;
        } else {
          final createWatchGen = activeWatchGen;
          final createCompleter = Completer<({String? sessionId, Object? error})>();
          _pendingCreateSession = createCompleter;
          _pendingCreateSessionConnGen = connGen;
          _creatingSessionForSend = true;
          String? handoffSessionId;
          Object? createFailure;
          try {
            final String createdSessionId;
            String? effectiveCwd;
            try {
              if (ref.read(connectionProvider).host.isLocal) {
                try {
                  final localDir = ref.read(runtimeStatusProvider).workspaceDir;
                  if (localDir != null && localDir.isNotEmpty) {
                    effectiveCwd = localDir;
                  }
                } on Object {
                  // Ignore if runtimeStatusProvider is unavailable in isolated tests.
                }
              }
              final created = await client.createSession(cwd: effectiveCwd);
              if (!ref.mounted) return;
              if (connGen != _connectionGen) {
                _failPreservedPendingIfSameHost(
                  requestId: requestId,
                  sendHostId: sendHostId,
                  expectedSessionId: sid,
                  trimmedPrompt: trimmed,
                  message: 'Connection was reset before the message was sent.',
                );
                return;
              }
              if (created.sessionId.isEmpty) {
                throw StateError('Failed to create a new session.');
              }
              // If an unrelated session switch occurred while creating the session,
              // abandon this optimistic send without disturbing the target session.
              if (createWatchGen != _watchGen || _boundSessionId != null) {
                _upsertCreatedSessionLocally(
                  sessionId: created.sessionId,
                  cwd: effectiveCwd,
                  hostId: sendHostId,
                );
                _failPreservedPendingIfSameHost(
                  requestId: requestId,
                  sendHostId: sendHostId,
                  expectedSessionId: sid,
                  trimmedPrompt: trimmed,
                  message: 'Session changed before the message was sent.',
                );
                return;
              }
              createdSessionId = created.sessionId;
              handoffSessionId = createdSessionId;
              _createdSessionIdForSend = createdSessionId;
              ref.read(activeSessionIdProvider.notifier).select(createdSessionId, hostId: _boundHostId);
            } finally {
              if (handoffSessionId != null && _createdSessionIdForSend == handoffSessionId) {
                _createdSessionIdForSend = null;
              }
              if (createWatchGen == _watchGen || handoffSessionId != null) {
                _creatingSessionForSend = false;
              }
            }
            sid = createdSessionId;
            _upsertCreatedSessionLocally(
              sessionId: createdSessionId,
              cwd: effectiveCwd,
              hostId: sendHostId,
            );
            if (!ref.mounted) return;
            if (connGen != _connectionGen || _boundSessionId != sid) {
              _failPreservedPendingIfSameHost(
                requestId: requestId,
                sendHostId: sendHostId,
                expectedSessionId: sid,
                trimmedPrompt: trimmed,
                message: 'Connection was reset before the message was sent.',
              );
              return;
            }
            activeWatchGen = _watchGen;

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
                if (!ref.mounted) return;
                if (connGen != _connectionGen ||
                    activeWatchGen != _watchGen ||
                    _boundSessionId != sid) {
                  _failPreservedPendingIfSameHost(
                    requestId: requestId,
                    sendHostId: sendHostId,
                    expectedSessionId: sid,
                    trimmedPrompt: trimmed,
                    message: 'Connection was reset before the message was sent.',
                  );
                  return;
                }
              }
            }
          } on Object catch (error) {
            createFailure = error;
            rethrow;
          } finally {
            if (createWatchGen == _watchGen || handoffSessionId != null || createFailure != null) {
              _creatingSessionForSend = false;
            }
            if (identical(_pendingCreateSession, createCompleter)) {
              _pendingCreateSession = null;
              _pendingCreateSessionConnGen = null;
            }
            if (!createCompleter.isCompleted) {
              createCompleter.complete((sessionId: handoffSessionId, error: createFailure));
            }
          }
        }
      }

      final activeSid = sid;
      if (isSlashCommand) {
        final result = await client.executeCommand(activeSid, trimmed);
        if (!ref.mounted || connGen != _connectionGen || activeWatchGen != _watchGen) return;
        finishSendCounter();
        final resultText = result.text?.trim();
        state = state.copyWith(
          sending: _inFlightSends > 0,
          error: result.success
              ? null
              : (resultText != null && resultText.isNotEmpty ? resultText : 'Command failed: $trimmed'),
          clearError: result.success,
          commandNotice: result.success && resultText != null && resultText.isNotEmpty ? resultText : null,
          clearCommandNotice: !(result.success && resultText != null && resultText.isNotEmpty),
          lastFailedPrompt: result.success ? null : trimmed,
          clearLastFailedPrompt: result.success,
        );
        return;
      }

      final receiptIds = <String>[];
      final workspacePaths = <String>[];
      if (files.isNotEmpty) {
        final useReceiptUpload =
            client.carrier is DshHttpCarrier ||
            client.supportsEndpoint('fileUploads/upload') ||
            !client.supportsWorkspaceUpload;

        if (useReceiptUpload) {
          final receipts = await Future.wait([
            for (final file in files) client.uploadFile(activeSid, file.bytes, name: file.name),
          ]);
          if (!ref.mounted) return;
          if (connGen != _connectionGen || activeWatchGen != _watchGen) {
            _failPreservedPendingIfSameHost(
              requestId: requestId,
              sendHostId: sendHostId,
              expectedSessionId: activeSid,
              trimmedPrompt: trimmed,
              message: 'Connection was reset before the message was sent.',
            );
            return;
          }
          receiptIds.addAll(receipts.map((r) => r.receiptId));
        } else {
          final uploaded = await Future.wait([
            for (final file in files) client.uploadWorkspaceFile(activeSid, file.bytes, name: file.name),
          ]);
          if (!ref.mounted) return;
          if (connGen != _connectionGen || activeWatchGen != _watchGen) {
            _failPreservedPendingIfSameHost(
              requestId: requestId,
              sendHostId: sendHostId,
              expectedSessionId: activeSid,
              trimmedPrompt: trimmed,
              message: 'Connection was reset before the message was sent.',
            );
            return;
          }
          workspacePaths.addAll(uploaded.map((u) => u.path));
        }
      }

      var promptText = trimmed.isEmpty ? '' : text;
      if (workspacePaths.isNotEmpty) {
        final listing = workspacePaths.map((p) => '[Attached file: $p]').join('\n');
        promptText = promptText.isEmpty ? listing : '$promptText\n\n$listing';
      }

      await client.prompt(
        activeSid,
        promptText,
        images: images,
        fileReceiptIds: receiptIds,
        requestId: requestId,
      );
      if (!ref.mounted || connGen != _connectionGen || activeWatchGen != _watchGen) return;
      finishSendCounter();
      state = state.copyWith(sending: _inFlightSends > 0);
    } on Object catch (error) {
      finishSendCounter();
      if (!ref.mounted) return;
      final sameContext = connGen == _connectionGen && activeWatchGen == _watchGen;
      final sameHostPreservedPending =
          !sameContext &&
          requestId != null &&
          _boundHostId == sendHostId &&
          (sid == null || state.sessionId == sid) &&
          state.pendingMessages.any((m) => m.requestId == requestId);
      if (!sameContext && !sameHostPreservedPending) return;

      final formatted = formatFeatherError(error);
      List<PendingUserMessage> updatedPending = state.pendingMessages;
      if (requestId != null) {
        updatedPending = List<PendingUserMessage>.unmodifiable([
          for (final msg in state.pendingMessages)
            if (msg.requestId == requestId) msg.copyWith(error: formatted) else msg,
        ]);
        if (sameContext) {
          _currentTurnUsage = null;
          _telemetry()?.onTurnEnded();
        }
      }
      state = state.copyWith(
        sending: sameContext ? (_inFlightSends > 0) : state.sending,
        pendingMessages: updatedPending,
        error: formatted,
        lastFailedPrompt: trimmed.isNotEmpty ? trimmed : null,
        clearLastFailedPrompt: trimmed.isEmpty,
      );
    } finally {
      finishSendCounter();
      if (ref.mounted && connGen == _connectionGen && _inFlightSends == 0 && state.sending) {
        state = state.copyWith(sending: false);
      }
    }
  }

  Future<void> cancelTurn() async {
    final client = ref.read(connectionProvider).client;
    final sid = state.sessionId ?? ref.read(activeSessionIdProvider);
    if (client == null || sid == null) return;
    final connGen = _connectionGen;
    final watchGen = _watchGen;

    try {
      await client.cancel(sid);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen && watchGen == _watchGen) {
        state = state.copyWith(error: formatFeatherError(error));
      }
    }
  }

  Future<void> respondApproval(ApprovalRequest req, ApprovalDecision decision) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;
    final connGen = _connectionGen;
    final watchGen = _watchGen;

    try {
      await client.respondApproval(req, decision);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen && watchGen == _watchGen) {
        state = state.copyWith(error: formatFeatherError(error));
      }
    }
  }

  Future<void> answerQuestion(UserQuestionRequest req, List<QuestionAnswer> answers) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;
    final connGen = _connectionGen;
    final watchGen = _watchGen;

    try {
      await client.answerQuestion(req, answers);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen && watchGen == _watchGen) {
        state = state.copyWith(error: formatFeatherError(error));
      }
    }
  }

  Future<void> rejectQuestion(UserQuestionRequest req) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;
    final connGen = _connectionGen;
    final watchGen = _watchGen;

    try {
      await client.rejectQuestion(req);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen && watchGen == _watchGen) {
        state = state.copyWith(error: formatFeatherError(error));
      }
    }
  }

  /// Forks just before the latest user prompt and resends it to generate a fresh reply,
  /// preserving image/file attachments when available.
  Future<void> regenerateLastTurn() async {
    if (state.running || state.sending || _forking || _regenerating) return;
    UserChatItem? lastUser;
    for (final item in state.items.reversed) {
      if (item is UserChatItem) {
        lastUser = item;
        break;
      }
    }
    if (lastUser == null) return;

    _regenerating = true;
    var handedOffToEdit = false;
    try {
      final cachedAttachments = lastUser.requestId != null
          ? _recentSentAttachments[lastUser.requestId!]
          : null;
      var preservedImages = cachedAttachments?.images ?? const <PromptImage>[];
      final preservedFiles =
          cachedAttachments?.files ?? const <({String name, Uint8List bytes})>[];

      if (preservedImages.isEmpty && lastUser.images.isNotEmpty) {
        final client = ref.read(connectionProvider).client;
        final sid = state.sessionId;
        if (client != null && sid != null) {
          final connGen = _connectionGen;
          final watchGen = _watchGen;
          final fetchedImages = await Future.wait<PromptImage?>(<Future<PromptImage?>>[
            for (final image in lastUser.images)
              client.attachment(sid, image).then<PromptImage?>(
                (fetched) => PromptImage.fromBytes(
                  fetched.bytes,
                  mediaType: fetched.attachment.mediaType,
                  name: fetched.attachment.name ?? image.name,
                ),
                onError: (Object _) => null,
              ),
          ]);
          if (!ref.mounted || connGen != _connectionGen || watchGen != _watchGen) return;
          preservedImages = <PromptImage>[
            for (final image in fetchedImages) ?image,
          ];
        }
      }

      final promptText = lastUser.text.trim();
      if (promptText.isEmpty && preservedImages.isEmpty && preservedFiles.isEmpty) {
        state = state.copyWith(error: 'Cannot regenerate an attachment-only message.');
        return;
      }
      _regenerating = false;
      handedOffToEdit = true;
      await editAndResend(
        lastUser,
        lastUser.text,
        images: preservedImages,
        files: preservedFiles,
      );
    } finally {
      if (!handedOffToEdit) _regenerating = false;
    }
  }

  /// Forks the session immediately before [item] and sends [newText] (plus any
  /// optional preserved attachments) on the fork.
  ///
  /// Returns `true` when the fork/reset and resend succeeded, or `false` if
  /// blocked, disconnected, or failed.
  Future<bool> editAndResend(
    UserChatItem item,
    String newText, {
    List<PromptImage> images = const [],
    List<({String name, Uint8List bytes})> files = const [],
  }) async {
    final trimmed = newText.trim();
    if ((trimmed.isEmpty && images.isEmpty && files.isEmpty) ||
        state.running ||
        state.sending ||
        _forking ||
        _regenerating) {
      return false;
    }

    final client = ref.read(connectionProvider).client;
    final sid = state.sessionId;
    final transcript = _transcript;
    if (client == null || sid == null || transcript == null) {
      state = state.copyWith(error: 'Connect to a host before editing a message.');
      return false;
    }

    final connGen = _connectionGen;
    final watchGen = _watchGen;
    final savedProvider = state.currentProvider;
    final savedModel = state.currentModel;
    final savedEffort = state.currentReasoningEffort;
    final sourceTitle = state.title;
    final cutSeq = forkPointBeforePrompt(transcript.events, item.seq);

    state = state.copyWith(clearError: true);
    _forking = true;
    var sendAfterFork = false;

    try {
      if (cutSeq != null) {
        final outcome = await client.forkAt(
          sid,
          cutSeq,
          sourceTitle: sourceTitle,
          bumpTitle: false,
        );
        if (!ref.mounted || connGen != _connectionGen || watchGen != _watchGen) return false;
        ref.read(activeSessionIdProvider.notifier).select(outcome.sessionId, hostId: _boundHostId);
        _upsertForkedSessionLocally(
          sessionId: outcome.sessionId,
          sourceSessionId: sid,
          title: outcome.title ?? sourceTitle,
          hostId: _boundHostId,
        );
        sendAfterFork = true;
      } else {
        // First prompt in the session with no preceding durable event: start fresh
        // preserving the active model selection.
        UserChatItem? firstUser;
        for (final entry in state.items) {
          if (entry is UserChatItem) {
            firstUser = entry;
            break;
          }
        }
        if (firstUser != null && firstUser.seq == item.seq && !state.hasMoreHistory) {
          ref.read(activeSessionIdProvider.notifier).select(null, hostId: _boundHostId);
          if (!ref.mounted || connGen != _connectionGen) return false;
          state = state.copyWith(
            currentProvider: savedProvider,
            currentModel: savedModel,
            currentReasoningEffort: savedEffort,
            clearReasoningEffort: savedEffort == null,
          );
          sendAfterFork = true;
        } else {
          state = state.copyWith(error: 'Load older history before editing this earlier message.');
        }
      }
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen && watchGen == _watchGen) {
        state = state.copyWith(error: formatFeatherError(error));
      }
    } finally {
      _forking = false;
    }

    if (!sendAfterFork) return false;
    await sendMessage(newText, images: images, files: files);
    return ref.mounted && state.error == null;
  }

  /// Creates a new forked chat session branching immediately after [item].
  Future<String?> branchFromItem(ChatItem item) async {
    if (_forking || _regenerating) return null;
    final client = ref.read(connectionProvider).client;
    final sid = state.sessionId;
    final transcript = _transcript;
    if (client == null || sid == null || transcript == null) {
      state = state.copyWith(error: 'Connect to a host before branching.');
      return null;
    }

    final int? cutSeq = switch (item) {
      final AssistantChatItem a when a.seq != null =>
        forkPointAfterReply(transcript.eventsFrom(a.seq!), a.seq!) ?? a.seq,
      final UserChatItem u => u.seq,
      final ToolChatItem t => t.seq,
      final NoticeChatItem n => n.seq,
      _ => null,
    };

    if (cutSeq == null) {
      state = state.copyWith(error: 'Wait for this message to finish before branching.');
      return null;
    }

    final connGen = _connectionGen;
    final watchGen = _watchGen;
    final sourceTitle = state.title;
    state = state.copyWith(clearError: true);
    _forking = true;

    try {
      final outcome = await client.forkAt(
        sid,
        cutSeq,
        sourceTitle: sourceTitle,
        bumpTitle: true,
      );
      if (!ref.mounted || connGen != _connectionGen || watchGen != _watchGen) return null;
      ref.read(activeSessionIdProvider.notifier).select(outcome.sessionId, hostId: _boundHostId);
      _upsertForkedSessionLocally(
        sessionId: outcome.sessionId,
        sourceSessionId: sid,
        title: outcome.title ?? sourceTitle,
        hostId: _boundHostId,
      );
      return outcome.sessionId;
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen && watchGen == _watchGen) {
        state = state.copyWith(error: formatFeatherError(error));
      }
      return null;
    } finally {
      _forking = false;
    }
  }

  /// Fetches user-invocable slash skills from the connected host for the active session.
  Future<List<SkillInfo>> fetchAvailableSkills() async {
    final client = ref.read(connectionProvider).client;
    final sid = state.sessionId ?? ref.read(activeSessionIdProvider);
    if (client == null || sid == null) return const [];
    final connGen = _connectionGen;

    try {
      final skills = await client.listSkills(sid);
      if (!ref.mounted || connGen != _connectionGen) return const [];
      return skills;
    } on Object {
      return const [];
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
    final connGen = _connectionGen;
    final watchGen = _watchGen;

    state = state.copyWith(
      currentProvider: provider,
      currentModel: model,
      currentReasoningEffort: reasoningEffort,
      clearReasoningEffort: reasoningEffort == null,
      clearError: true,
    );

    final conn = ref.read(connectionProvider);
    final client = conn.client;
    final hostId = conn.host.id.isNotEmpty ? conn.host.id : _boundHostId;
    final sid = state.sessionId ?? ref.read(activeSessionIdProvider);
    if (client == null || sid == null) {
      if (client != null) {
        unawaited(
          ref.read(recentModelsProvider.notifier).record(
            hostId: hostId,
            provider: provider,
            model: model,
            reasoningEffort: reasoningEffort,
          ),
        );
      }
      return;
    }

    try {
      final selected = await client.setModel(
        sid,
        provider: provider,
        model: model,
        reasoningEffort: reasoningEffort,
      );
      if (!ref.mounted || connGen != _connectionGen || watchGen != _watchGen) return;
      state = state.copyWith(
        currentProvider: selected.provider,
        currentModel: selected.model,
        currentReasoningEffort: selected.reasoningEffort,
        clearReasoningEffort: selected.reasoningEffort == null,
        clearError: true,
      );
      unawaited(
        ref.read(recentModelsProvider.notifier).record(
          hostId: hostId,
          provider: selected.provider,
          model: selected.model,
          reasoningEffort: selected.reasoningEffort,
        ),
      );
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen && watchGen == _watchGen) {
        state = state.copyWith(
          currentProvider: previousProvider,
          currentModel: previousModel,
          currentReasoningEffort: previousEffort,
          clearReasoningEffort: previousEffort == null,
          error: formatFeatherError(error),
        );
      }
      rethrow;
    }
  }

  Future<void> refreshModels() async {
    final client = ref.read(connectionProvider).client;
    if (client == null) return;
    final connGen = _connectionGen;

    try {
      final catalog = await client.listModels();
      if (!ref.mounted || connGen != _connectionGen) return;
      final defaultSelection = catalog.defaultSelection;
      state = state.copyWith(
        catalog: catalog,
        currentProvider: state.currentProvider ?? defaultSelection?.provider,
        currentModel: state.currentModel ?? defaultSelection?.model,
        currentReasoningEffort: state.currentReasoningEffort ?? defaultSelection?.reasoningEffort,
        clearError: true,
      );
    } on Object catch (error) {
      if (ref.mounted && connGen == _connectionGen) {
        state = state.copyWith(error: formatFeatherError(error));
      }
      rethrow;
    }
  }

  bool get canToggleDeepThink => canToggleDeepThinkFor(
    catalog: state.catalog,
    currentProvider: state.currentProvider,
    currentModel: state.currentModel,
    currentReasoningEffort: state.currentReasoningEffort,
  );

  bool get isDeepThinkActive => isDeepThinkActiveFor(
    catalog: state.catalog,
    currentProvider: state.currentProvider,
    currentModel: state.currentModel,
    currentReasoningEffort: state.currentReasoningEffort,
  );

  Future<void> toggleDeepThink() async {
    final target = computeDeepThinkToggleTarget(
      catalog: state.catalog,
      currentProvider: state.currentProvider,
      currentModel: state.currentModel,
      currentReasoningEffort: state.currentReasoningEffort,
    );
    if (target == null) return;
    await _selectModelSafely(
      provider: target.provider,
      model: target.model,
      reasoningEffort: target.reasoningEffort,
    );
  }

  String exportMarkdown() => formatTranscriptMarkdown(
    title: state.title,
    items: state.items,
  );

  SessionTranscriptStats computeStats() => computeSessionStats(state.items);

  String exportJson({SessionTranscriptStats? stats}) => formatTranscriptJson(
    state.items,
    title: state.title,
    sessionId: state.sessionId,
    stats: stats,
  );

  String exportCodeBlocks() => formatTranscriptCodeBlocks(state.items);

  Future<void> retryLastFailedPrompt() async {
    PendingUserMessage? latestFailed;
    for (final msg in state.pendingMessages.reversed) {
      if (msg.error != null) {
        latestFailed = msg;
        break;
      }
    }
    if (latestFailed != null) {
      await retryPendingMessage(latestFailed.requestId);
      return;
    }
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

    final connGen = _connectionGen;
    final watchGen = _watchGen;
    state = state.copyWith(loadingHistory: true, clearError: true);
    try {
      final page = await client.history(
        sid,
        throughSeq: through,
        beforeSeq: oldest,
        maxMessages: 200,
        turnWindow: const TurnWindow(50, 2),
      );
      if (!ref.mounted ||
          connGen != _connectionGen ||
          watchGen != _watchGen ||
          !identical(_transcript, transcript)) {
        return;
      }
      transcript.prependHistory(page);
      final items = transcript.items;
      final settledItems = transcript.durableItems;
      final liveDrafts = transcript.liveDraftItems;
      final todos = List<TodoItem>.unmodifiable(transcript.todos ?? const <TodoItem>[]);
      final lastUsage = _extractLastUsage(items);
      state = state.copyWith(
        items: items,
        settledItems: settledItems,
        liveDraftItems: liveDrafts,
        todos: todos,
        lastUsage: lastUsage,
        clearLastUsage: lastUsage == null,
        hasMoreHistory: transcript.hasMoreHistory,
        loadingHistory: false,
      );
    } on Object catch (error) {
      if (!ref.mounted || connGen != _connectionGen || watchGen != _watchGen) return;
      state = state.copyWith(loadingHistory: false, error: formatFeatherError(error));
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

  void _upsertCreatedSessionLocally({
    required String sessionId,
    required String? cwd,
    required String hostId,
  }) {
    try {
      ref.read(sessionsProvider.notifier).upsertLocalSession(
        SessionSummary(
          sessionId: sessionId,
          updatedAt: DateTime.now(),
          running: false,
          blank: true,
          agentAvailable: true,
          cwd: cwd,
        ),
        hostId: hostId,
      );
    } on Object {
      // Ignore when sessionsProvider is unavailable in isolated unit tests.
    }
  }

  void _upsertForkedSessionLocally({
    required String sessionId,
    required String sourceSessionId,
    required String? title,
    required String hostId,
  }) {
    try {
      String? inheritedCwd;
      if (ref.read(sessionsProvider.exists)) {
        for (final existing in ref.read(sessionsProvider).sessions) {
          if (existing.sessionId == sourceSessionId) {
            inheritedCwd = existing.cwd;
            break;
          }
        }
      }
      final trimmedTitle = title?.trim();
      final projections = (trimmedTitle != null && trimmedTitle.isNotEmpty)
          ? SessionProjections(0, <String, Object?>{'title': trimmedTitle})
          : SessionProjections.empty;
      ref.read(sessionsProvider.notifier).upsertLocalSession(
        SessionSummary(
          sessionId: sessionId,
          updatedAt: DateTime.now(),
          running: false,
          blank: false,
          agentAvailable: true,
          cwd: inheritedCwd,
          projections: projections,
        ),
        hostId: hostId,
      );
    } on Object {
      try {
        unawaited(ref.read(sessionsProvider.notifier).refresh());
      } on Object {
        // Ignore when sessionsProvider is unavailable in isolated unit tests.
      }
    }
  }

  // Persistent SWR Cold-Start Chat Preview (feather.cache.chat_preview.v1.<hostId>)

  SharedPreferences? _tryReadPrefs() {
    try {
      return ref.read(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  void _schedulePreviewSave() {
    if (!ref.mounted || state.isCachedPreview || state.sessionId == null || state.items.isEmpty) {
      return;
    }
    final sid = state.sessionId!;
    if (_isSessionDeleted(sid)) {
      if (_pendingPreviewSave?.sessionId == sid) {
        _cancelPendingPreviewSave();
      }
      return;
    }
    if (_pendingPreviewSave != null && _pendingPreviewSave!.sessionId != sid) {
      unawaited(_flushPreviewSaveNow());
    } else if (_pendingPreviewSave != null) {
      _releasePreviewDeleteEpoch(_pendingPreviewSave!.hostId, _pendingPreviewSave!.sessionId);
      _pendingPreviewSave = null;
    }
    final startIndex = state.items.length > _kMaxPreviewItems
        ? state.items.length - _kMaxPreviewItems
        : 0;
    final slice = List<ChatItem>.of(state.items.sublist(startIndex), growable: false);
    final snippet = _extractSnippetFromChatItems(slice);
    // Defer heavy item encoding + jsonEncode until the 500ms debounce timer fires.
    _retainPreviewDeleteEpoch(_boundHostId, sid);
    _pendingPreviewSave = _PendingPreviewSave(
      key: '$_kChatPreviewKeyPrefix$_boundHostId',
      hostId: _boundHostId,
      sessionId: sid,
      items: slice,
      snippet: snippet,
      deleteEpoch: _currentPreviewDeleteEpoch(_boundHostId, sid),
      title: state.title,
      provider: state.currentProvider,
      model: state.currentModel,
      reasoningEffort: state.currentReasoningEffort,
    );
    if (snippet.isNotEmpty) {
      try {
        ref.read(sessionsProvider.notifier).updatePreviewSnippet(sid, snippet);
      } on Object {
        // Ignore when sessionsProvider is not active in isolated unit tests.
      }
    }
    _previewSaveTimer?.cancel();
    _previewSaveTimer = Timer(_kPreviewSaveDebounce, () {
      _previewSaveTimer = null;
      unawaited(_flushPreviewSaveNow());
    });
  }

  void _cancelPendingPreviewSave() {
    _previewSaveTimer?.cancel();
    _previewSaveTimer = null;
    final pending = _pendingPreviewSave;
    _pendingPreviewSave = null;
    if (pending != null) {
      _releasePreviewDeleteEpoch(pending.hostId, pending.sessionId);
    }
  }

  Future<void> _flushPreviewSaveNow() {
    _previewSaveTimer?.cancel();
    _previewSaveTimer = null;
    final pending = _pendingPreviewSave;
    _pendingPreviewSave = null;
    if (pending == null) return Future<void>.value();
    final prefs = _prefs;
    if (prefs == null) {
      _releasePreviewDeleteEpoch(pending.hostId, pending.sessionId);
      return Future<void>.value();
    }
    return _enqueuePreviewIo(pending.hostId, () async {
      try {
        if (_currentPreviewDeleteEpoch(pending.hostId, pending.sessionId) != pending.deleteEpoch) {
          return;
        }
        final payload = <String, Object?>{
          'v': 1,
          'sessionId': pending.sessionId,
          if (pending.title != null && pending.title!.isNotEmpty) 'title': pending.title,
          'provider': ?pending.provider,
          'model': ?pending.model,
          'reasoningEffort': ?pending.reasoningEffort,
          'items': [for (final item in pending.items) _encodePreviewItem(item)],
        };
        try {
          await prefs.setString(pending.key, jsonEncode(payload));
        } on Object {
          // Best-effort preview persistence.
        }
        if (pending.snippet.isNotEmpty) {
          if (_currentPreviewDeleteEpoch(pending.hostId, pending.sessionId) != pending.deleteEpoch) {
            return;
          }
          await _writeCachedPreviewSnippet(prefs, pending.hostId, pending.sessionId, pending.snippet);
        }
      } finally {
        _releasePreviewDeleteEpoch(pending.hostId, pending.sessionId);
      }
    });
  }

  _HydratedChatPreview? _readChatPreview(
    String hostId, {
    required String expectedSessionId,
  }) {
    final prefs = _prefs;
    if (prefs == null || hostId.isEmpty) return null;
    final raw = prefs.getString('$_kChatPreviewKeyPrefix$hostId');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      if (decoded['sessionId'] != expectedSessionId) return null;
      final rawItems = decoded['items'];
      if (rawItems is! List<Object?> || rawItems.isEmpty) return null;

      final items = <ChatItem>[];
      for (final entry in rawItems) {
        if (items.length >= _kMaxPreviewItems) break;
        final parsed = _decodePreviewItem(entry);
        if (parsed != null) items.add(parsed);
      }
      if (items.isEmpty) return null;

      return _HydratedChatPreview(
        sessionId: expectedSessionId,
        items: List<ChatItem>.unmodifiable(items),
        title: decoded['title'] is String ? decoded['title'] as String : null,
        provider: decoded['provider'] is String ? decoded['provider'] as String : null,
        model: decoded['model'] is String ? decoded['model'] as String : null,
        reasoningEffort: decoded['reasoningEffort'] is String
            ? decoded['reasoningEffort'] as String
            : null,
      );
    } on Object {
      return null;
    }
  }

  static String _capPreviewText(String text) {
    if (text.length <= _kMaxPreviewTextChars) return text;
    var cut = _kMaxPreviewTextChars;
    if (cut > 0 && text.codeUnitAt(cut - 1) >= 0xD800 && text.codeUnitAt(cut - 1) <= 0xDBFF) {
      cut--;
    }
    return '${text.substring(0, cut)}…';
  }

  static Map<String, Object?> _encodePreviewItem(ChatItem item) {
    switch (item) {
      case UserChatItem():
        return {
          'kind': 'user',
          'seq': item.seq,
          'timeMs': item.time.millisecondsSinceEpoch,
          'text': _capPreviewText(item.text),
          if (item.requestId != null) 'requestId': item.requestId,
          // Store only attachment names/metadata — never base64 image/file blobs.
          if (item.images.isNotEmpty)
            'images': [
              for (final img in item.images)
                {
                  'attachmentId': img.attachmentId,
                  'mediaType': img.mediaType,
                  if (img.name != null) 'name': img.name,
                },
            ],
          if (item.files.isNotEmpty)
            'files': [
              for (final file in item.files)
                {
                  if (file.attachmentId != null) 'attachmentId': file.attachmentId,
                  if (file.name != null) 'name': file.name,
                  if (file.bytes != null) 'bytes': file.bytes,
                },
            ],
        };
      case AssistantChatItem():
        return {
          'kind': 'assistant',
          'id': item.id,
          if (item.rowKey != null) 'rowKey': item.rowKey,
          if (item.seq != null) 'seq': item.seq,
          if (item.time != null) 'timeMs': item.time!.millisecondsSinceEpoch,
          'text': _capPreviewText(item.text),
          'reasoning': _capPreviewText(item.reasoning),
          if (item.interrupted) 'interrupted': true,
          if (item.model != null) 'model': item.model,
        };
      case ToolChatItem():
        return {
          'kind': 'tool',
          'callId': item.callId,
          'name': item.name,
          'arguments': _capPreviewText(item.arguments),
          'status': item.status.name,
          if (item.seq != null) 'seq': item.seq,
          if (item.resultText.isNotEmpty) 'resultText': _capPreviewText(item.resultText),
        };
      case NoticeChatItem():
        return {
          'kind': 'notice',
          'seq': item.seq,
          'noticeKind': item.kind,
          'text': _capPreviewText(item.text),
        };
    }
  }

  static ChatItem? _decodePreviewItem(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final kind = raw['kind'];
    switch (kind) {
      case 'user':
        final seq = raw['seq'] is num ? (raw['seq'] as num).toInt() : 0;
        final timeMs = raw['timeMs'] is num ? (raw['timeMs'] as num).toInt() : 0;
        final text = raw['text'] is String ? raw['text'] as String : '';
        final rawImages = raw['images'];
        final images = <ImageAttachment>[
          if (rawImages is List<Object?>)
            for (final img in rawImages)
              if (img is Map<Object?, Object?>)
                ImageAttachment(
                  attachmentId: img['attachmentId'] is String ? img['attachmentId'] as String : '',
                  mediaType: img['mediaType'] is String ? img['mediaType'] as String : 'image/png',
                  name: img['name'] is String ? img['name'] as String : null,
                ),
        ];
        final rawFiles = raw['files'];
        final files = <FileAttachment>[
          if (rawFiles is List<Object?>)
            for (final f in rawFiles)
              if (f is Map<Object?, Object?>)
                FileAttachment(
                  attachmentId: f['attachmentId'] is String ? f['attachmentId'] as String : null,
                  name: f['name'] is String ? f['name'] as String : null,
                  bytes: f['bytes'] is num ? (f['bytes'] as num).toInt() : null,
                ),
        ];
        return UserChatItem(
          seq: seq,
          time: DateTime.fromMillisecondsSinceEpoch(timeMs),
          text: text,
          images: List<ImageAttachment>.unmodifiable(images),
          files: List<FileAttachment>.unmodifiable(files),
          requestId: raw['requestId'] is String ? raw['requestId'] as String : null,
        );
      case 'assistant':
        final id = raw['id'] is String && (raw['id'] as String).isNotEmpty
            ? raw['id'] as String
            : 'preview_a';
        final seq = raw['seq'] is num ? (raw['seq'] as num).toInt() : null;
        final timeMs = raw['timeMs'] is num ? (raw['timeMs'] as num).toInt() : null;
        return AssistantChatItem(
          id: id,
          rowKey: raw['rowKey'] is String ? raw['rowKey'] as String : null,
          seq: seq,
          time: timeMs != null ? DateTime.fromMillisecondsSinceEpoch(timeMs) : null,
          text: raw['text'] is String ? raw['text'] as String : '',
          reasoning: raw['reasoning'] is String ? raw['reasoning'] as String : '',
          streaming: false,
          interrupted: raw['interrupted'] == true,
          model: raw['model'] is String ? raw['model'] as String : null,
        );
      case 'tool':
        final callId = raw['callId'] is String ? raw['callId'] as String : '';
        final name = raw['name'] is String ? raw['name'] as String : 'tool';
        final statusName = raw['status'] is String ? raw['status'] as String : 'succeeded';
        var status = ToolStatus.succeeded;
        for (final candidate in ToolStatus.values) {
          if (candidate.name == statusName) {
            status = candidate;
            break;
          }
        }
        final resultText = raw['resultText'] is String ? raw['resultText'] as String : '';
        return ToolChatItem(
          callId: callId,
          name: name,
          arguments: raw['arguments'] is String ? raw['arguments'] as String : '',
          status: status == ToolStatus.streaming || status == ToolStatus.running
              ? ToolStatus.succeeded
              : status,
          seq: raw['seq'] is num ? (raw['seq'] as num).toInt() : null,
          resultParts: resultText.isNotEmpty ? [TextPart(resultText)] : const [],
        );
      case 'notice':
        return NoticeChatItem(
          seq: raw['seq'] is num ? (raw['seq'] as num).toInt() : 0,
          kind: raw['noticeKind'] is String ? raw['noticeKind'] as String : 'info',
          text: raw['text'] is String ? raw['text'] as String : '',
        );
      default:
        return null;
    }
  }

  static TokenUsage? _extractTurnUsage(
    ChatTranscript transcript,
    int turn, {
    int? turnStartSeq,
  }) {
    var input = 0;
    var output = 0;
    var found = false;

    void scanFrom(int startSeq) {
      for (final event in transcript.eventsFrom(startSeq)) {
        if (event is AssistantMessageEvent && event.turn == turn && event.usage != null) {
          input += event.usage!.inputTokens;
          output += event.usage!.outputTokens;
          found = true;
        } else if (event is TurnEndedEvent && event.turn == turn) {
          break;
        }
      }
    }

    // Fast path 1: O(log E + |turn|) using the tracked TurnStartedEvent seq.
    if (turnStartSeq != null) {
      scanFrom(turnStartSeq);
      return found ? TokenUsage(inputTokens: input, outputTokens: output) : null;
    }

    // Fast path 2: scan backwards from the end of incremental TurnTraces to
    // locate the turn boundary without walking from seq 0.
    final turns = transcript.turns;
    for (var i = turns.length - 1; i >= 0; i--) {
      final trace = turns[i];
      if (trace.turn == turn) {
        scanFrom(trace.startSeq);
        return found ? TokenUsage(inputTokens: input, outputTokens: output) : null;
      }
      if (trace.turn < turn) break;
    }

    // Rare fallback when no TurnStartedEvent exists in the loaded event window.
    for (final event in transcript.events) {
      if (event is AssistantMessageEvent && event.turn == turn && event.usage != null) {
        input += event.usage!.inputTokens;
        output += event.usage!.outputTokens;
        found = true;
      }
    }
    if (!found) return null;
    return TokenUsage(inputTokens: input, outputTokens: output);
  }

  static TokenUsage? _extractLastUsage(List<ChatItem> items) {
    for (final item in items.reversed) {
      if (item is AssistantChatItem && item.usage != null) {
        return item.usage;
      }
    }
    return null;
  }
}

final chatProvider = NotifierProvider<ChatController, ChatViewState>(ChatController.new);
