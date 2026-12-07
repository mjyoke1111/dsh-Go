import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'shared_prefs_provider.dart';

/// Storage key used for unsent composer drafts on the blank "New Chat" canvas.
const String kNewSessionDraftKey = '__new__';

/// Persists unsent composer drafts per session in [SharedPreferences] with
/// 300ms debounced writes and strict entry/byte bounds (50 entries / 16 KB).
class DraftsController extends Notifier<Map<String, String>> {
  static const String prefsKey = 'feather.drafts.v1';
  static const int maxEntries = 50;
  static const int maxTotalBytes = 16 * 1024;
  static const Duration saveDebounce = Duration(milliseconds: 300);

  final LinkedHashMap<String, String> _ordered = LinkedHashMap<String, String>();
  SharedPreferences? _prefs;
  Timer? _saveTimer;
  bool _dirty = false;

  @override
  Map<String, String> build() {
    _ordered.clear();
    _saveTimer?.cancel();
    _saveTimer = null;
    _dirty = false;

    _prefs = _tryWatchPrefs();
    final raw = _prefs?.getString(prefsKey);
    if (raw != null && raw.isNotEmpty) {
      _hydrateFromJson(raw);
    }

    ref.onDispose(() {
      _saveTimer?.cancel();
      _saveTimer = null;
      if (_dirty) {
        unawaited(_persistNow());
      }
    });

    return Map<String, String>.unmodifiable(_ordered);
  }

  /// Returns the saved draft for [sessionId] (or [kNewSessionDraftKey] when null/empty),
  /// optionally scoped to [hostId].
  String draftFor(String? sessionId, {String? hostId}) =>
      state[_storageKey(sessionId, hostId: hostId)] ?? '';

  /// Returns `true` when [sessionId] has a non-whitespace draft saved,
  /// optionally scoped to [hostId].
  bool hasDraft(String? sessionId, {String? hostId}) {
    final value = state[_storageKey(sessionId, hostId: hostId)];
    return value != null && value.trim().isNotEmpty;
  }

  /// Updates the draft for [sessionId] (optionally scoped to [hostId]) and
  /// schedules a debounced persistence write.
  void setDraft(String? sessionId, String text, {String? hostId}) {
    final key = _storageKey(sessionId, hostId: hostId);
    if (text.isEmpty) {
      clearDraft(sessionId, hostId: hostId);
      return;
    }

    final bounded = _boundDraftValue(key, text);
    if (bounded.isEmpty) {
      clearDraft(sessionId, hostId: hostId);
      return;
    }
    if (_ordered[key] == bounded) return;

    // Move updated key to the MRU tail so LRU eviction keeps recent drafts.
    _ordered.remove(key);
    _ordered[key] = bounded;
    _enforceBounds(protectedKey: key);

    state = Map<String, String>.unmodifiable(_ordered);
    _scheduleSave();
  }

  /// Removes any saved draft for [sessionId] (optionally scoped to [hostId]).
  void clearDraft(String? sessionId, {String? hostId}) {
    final key = _storageKey(sessionId, hostId: hostId);
    if (!_ordered.containsKey(key)) return;
    _ordered.remove(key);
    state = Map<String, String>.unmodifiable(_ordered);
    _scheduleSave();
  }

  /// Flushes any pending debounced draft changes to [SharedPreferences] immediately.
  Future<void> flushNow() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_dirty) return;
    await _persistNow();
  }

  SharedPreferences? _tryWatchPrefs() {
    try {
      return ref.watch(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  void _hydrateFromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || key.isEmpty || value is! String || value.isEmpty) {
          continue;
        }
        final bounded = _boundDraftValue(key, value);
        if (bounded.isNotEmpty) {
          _ordered[key] = bounded;
        }
      }
      _enforceBounds();
    } on Object {
      _ordered.clear();
    }
  }

  void _scheduleSave() {
    _dirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(saveDebounce, () {
      _saveTimer = null;
      unawaited(_persistNow());
    });
  }

  Future<void> _persistNow() async {
    _dirty = false;
    final prefs = _prefs;
    if (prefs == null) return;
    try {
      if (_ordered.isEmpty) {
        await prefs.remove(prefsKey);
      } else {
        await prefs.setString(prefsKey, jsonEncode(_ordered));
      }
    } on Object {
      // Best-effort persistence; drafts remain in memory.
    }
  }

  void _enforceBounds({String? protectedKey}) {
    while (_ordered.length > maxEntries) {
      final evictKey = _oldestEvictableKey(protectedKey);
      if (evictKey == null) break;
      _ordered.remove(evictKey);
    }
    while (_ordered.length > 1 && _encodedUtf8Length(_ordered) > maxTotalBytes) {
      final evictKey = _oldestEvictableKey(protectedKey);
      if (evictKey == null) break;
      _ordered.remove(evictKey);
    }
    if (_ordered.length == 1 && _encodedUtf8Length(_ordered) > maxTotalBytes) {
      final soleKey = _ordered.keys.first;
      final trimmed = _truncateForJsonLimit(soleKey, _ordered[soleKey]!, maxTotalBytes);
      if (trimmed.isEmpty) {
        _ordered.remove(soleKey);
      } else {
        _ordered[soleKey] = trimmed;
      }
    }
  }

  String? _oldestEvictableKey(String? protectedKey) {
    for (final key in _ordered.keys) {
      if (key != protectedKey) return key;
    }
    return null;
  }

  static int _encodedUtf8Length(Map<String, String> map) {
    if (map.isEmpty) return 2;
    return utf8.encode(jsonEncode(map)).length;
  }

  static String _boundDraftValue(String key, String text) {
    final rawBounded = _truncateUtf8(text, maxTotalBytes - 128);
    return _truncateForJsonLimit(key, rawBounded, maxTotalBytes);
  }

  static String _truncateForJsonLimit(String key, String value, int maxJsonBytes) {
    if (_encodedUtf8Length(<String, String>{key: value}) <= maxJsonBytes) {
      return value;
    }
    var lo = 0;
    var hi = value.length;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      var safeMid = mid;
      if (safeMid > 0 &&
          safeMid < value.length &&
          value.codeUnitAt(safeMid - 1) >= 0xD800 &&
          value.codeUnitAt(safeMid - 1) <= 0xDBFF) {
        safeMid--;
      }
      if (safeMid <= lo) {
        // Advance past a surrogate pair only if both units fit.
        if (mid < value.length &&
            _encodedUtf8Length(<String, String>{key: value.substring(0, mid + 1)}) <= maxJsonBytes) {
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
        continue;
      }
      final candidate = value.substring(0, safeMid);
      if (_encodedUtf8Length(<String, String>{key: candidate}) <= maxJsonBytes) {
        lo = safeMid;
      } else {
        hi = safeMid - 1;
      }
    }
    if (lo <= 0) return '';
    var finalEnd = lo;
    if (finalEnd < value.length &&
        value.codeUnitAt(finalEnd - 1) >= 0xD800 &&
        value.codeUnitAt(finalEnd - 1) <= 0xDBFF) {
      finalEnd--;
    }
    return value.substring(0, finalEnd);
  }

  static String _truncateUtf8(String value, int maxBytes) {
    if (maxBytes <= 0) return '';
    final encoded = utf8.encode(value);
    if (encoded.length <= maxBytes) return value;
    // Slice conservatively on UTF-8 bytes and decode with malformed replacement stripped.
    var end = maxBytes;
    while (end > 0 && (encoded[end] & 0xC0) == 0x80) {
      end--;
    }
    return utf8.decode(encoded.sublist(0, end), allowMalformed: true);
  }

  static String _normalizeKey(String? sessionId) =>
      (sessionId == null || sessionId.isEmpty) ? kNewSessionDraftKey : sessionId;

  static String _storageKey(String? sessionId, {String? hostId}) {
    final base = _normalizeKey(sessionId);
    final trimmedHost = hostId?.trim();
    if (trimmedHost == null || trimmedHost.isEmpty) return base;
    return '$trimmedHost::$base';
  }
}

final draftsProvider = NotifierProvider<DraftsController, Map<String, String>>(
  DraftsController.new,
);
