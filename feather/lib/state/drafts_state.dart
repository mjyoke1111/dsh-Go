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
  final Map<String, int> _entryBytes = <String, int>{};
  final Set<String> _nonEmptyKeys = <String>{};
  Set<String> _nonEmptyKeysSnapshot = const <String>{};
  int _totalEntryBytes = 0;
  SharedPreferences? _prefs;
  Timer? _saveTimer;
  bool _dirty = false;

  /// Cached unmodifiable set of storage keys currently holding a non-whitespace
  /// draft. Only produces a new instance when a key enters or leaves the set.
  Set<String> get nonEmptyKeys => _nonEmptyKeysSnapshot;

  /// Computes the canonical storage key used for [sessionId] and optional [hostId].
  static String storageKeyFor(String? sessionId, {String? hostId}) =>
      _storageKey(sessionId, hostId: hostId);

  int get _totalJsonBytes => _ordered.isEmpty ? 2 : 2 + _totalEntryBytes + (_ordered.length - 1);

  @override
  Map<String, String> build() {
    _ordered.clear();
    _entryBytes.clear();
    _nonEmptyKeys.clear();
    _nonEmptyKeysSnapshot = const <String>{};
    _totalEntryBytes = 0;
    _saveTimer?.cancel();
    _saveTimer = null;
    _dirty = false;

    _prefs = _tryWatchPrefs();
    final raw = _prefs?.getString(prefsKey);
    if (raw != null && raw.isNotEmpty) {
      _hydrateFromJson(raw);
    }
    _syncNonEmptyKeysSnapshot();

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

    // Move updated key to the MRU tail so LRU eviction keeps recent drafts,
    // updating per-key UTF-8 JSON byte accounting in O(1) without re-encoding
    // unrelated drafts.
    _removeEntry(key);
    _insertEntry(key, bounded);
    _enforceBounds(protectedKey: key);
    _syncNonEmptyKeysSnapshot();

    state = Map<String, String>.unmodifiable(_ordered);
    _scheduleSave();
  }

  /// Removes any saved draft for [sessionId] (optionally scoped to [hostId]).
  void clearDraft(String? sessionId, {String? hostId}) {
    final key = _storageKey(sessionId, hostId: hostId);
    if (!_ordered.containsKey(key)) return;
    _removeEntry(key);
    _syncNonEmptyKeysSnapshot();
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
      if (decoded is! Map<Object?, Object?>) return;
      for (final entry in decoded.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || key.isEmpty || value is! String || value.isEmpty) {
          continue;
        }
        final bounded = _boundDraftValue(key, value);
        if (bounded.isNotEmpty) {
          _removeEntry(key);
          _insertEntry(key, bounded);
        }
      }
      _enforceBounds();
    } on Object {
      _ordered.clear();
      _entryBytes.clear();
      _nonEmptyKeys.clear();
      _totalEntryBytes = 0;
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
        var encoded = jsonEncode(_ordered);
        if (utf8.encode(encoded).length > maxTotalBytes) {
          _enforceExactJsonBounds();
          if (_ordered.isEmpty) {
            await prefs.remove(prefsKey);
            return;
          }
          encoded = jsonEncode(_ordered);
        }
        await prefs.setString(prefsKey, encoded);
      }
    } on Object {
      // Best-effort persistence; drafts remain in memory.
    }
  }

  void _insertEntry(String key, String value) {
    final bytes = _entryJsonUtf8Bytes(key, value);
    _ordered[key] = value;
    _entryBytes[key] = bytes;
    _totalEntryBytes += bytes;
    if (value.trim().isNotEmpty) {
      _nonEmptyKeys.add(key);
    } else {
      _nonEmptyKeys.remove(key);
    }
  }

  void _removeEntry(String key) {
    if (_ordered.remove(key) != null) {
      final prevBytes = _entryBytes.remove(key);
      if (prevBytes != null) {
        _totalEntryBytes -= prevBytes;
      }
      _nonEmptyKeys.remove(key);
    }
  }

  void _syncNonEmptyKeysSnapshot() {
    if (_nonEmptyKeys.length == _nonEmptyKeysSnapshot.length &&
        _nonEmptyKeys.every(_nonEmptyKeysSnapshot.contains)) {
      return;
    }
    _nonEmptyKeysSnapshot = _nonEmptyKeys.isEmpty
        ? const <String>{}
        : Set<String>.unmodifiable(_nonEmptyKeys);
  }

  void _enforceBounds({String? protectedKey}) {
    while (_ordered.length > maxEntries) {
      final evictKey = _oldestEvictableKey(protectedKey);
      if (evictKey == null) break;
      _removeEntry(evictKey);
    }
    while (_ordered.length > 1 && _totalJsonBytes > maxTotalBytes) {
      final evictKey = _oldestEvictableKey(protectedKey);
      if (evictKey == null) break;
      _removeEntry(evictKey);
    }
    if (_ordered.length == 1 && _totalJsonBytes > maxTotalBytes) {
      final soleKey = _ordered.keys.first;
      final trimmed = _truncateForJsonLimit(soleKey, _ordered[soleKey]!, maxTotalBytes);
      _removeEntry(soleKey);
      if (trimmed.isNotEmpty) {
        _insertEntry(soleKey, trimmed);
      }
    }
  }

  void _enforceExactJsonBounds() {
    while (_ordered.length > 1 && _encodedUtf8Length(_ordered) > maxTotalBytes) {
      _removeEntry(_ordered.keys.first);
    }
    if (_ordered.length == 1 && _encodedUtf8Length(_ordered) > maxTotalBytes) {
      final soleKey = _ordered.keys.first;
      final trimmed = _truncateForJsonLimit(soleKey, _ordered[soleKey]!, maxTotalBytes);
      _removeEntry(soleKey);
      if (trimmed.isNotEmpty) {
        _insertEntry(soleKey, trimmed);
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

  /// Exact UTF-8 byte length of `"key":"value"` as produced by `jsonEncode`.
  static int _entryJsonUtf8Bytes(String key, String value) =>
      _jsonStringUtf8Bytes(key) + 1 + _jsonStringUtf8Bytes(value);

  /// Exact UTF-8 byte length of `jsonEncode(value)` without allocating a String
  /// or `Uint8List`.
  static int _jsonStringUtf8Bytes(String value) {
    final len = value.length;
    var bytes = 2; // opening + closing quotes
    for (var i = 0; i < len; i++) {
      final unit = value.codeUnitAt(i);
      if (unit < 0x80) {
        if (unit == 0x22 ||
            unit == 0x5C ||
            unit == 0x08 ||
            unit == 0x09 ||
            unit == 0x0A ||
            unit == 0x0C ||
            unit == 0x0D) {
          bytes += 2;
        } else if (unit < 0x20) {
          bytes += 6; // \u00XX
        } else {
          bytes += 1;
        }
      } else if (unit < 0x800) {
        bytes += 2;
      } else if (unit >= 0xD800 && unit <= 0xDBFF) {
        if (i + 1 < len) {
          final next = value.codeUnitAt(i + 1);
          if (next >= 0xDC00 && next <= 0xDFFF) {
            bytes += 4;
            i++;
            continue;
          }
        }
        bytes += 3; // lone surrogate encoded as U+FFFD
      } else {
        bytes += 3;
      }
    }
    return bytes;
  }

  static String _boundDraftValue(String key, String text) {
    // O(1) fast path: worst-case UTF-8 expansion is 3 bytes/codeUnit and
    // worst-case JSON escape expansion is 6 bytes/codeUnit (\u00XX).
    const maxRawUtf8 = maxTotalBytes - 128;
    if (text.length * 3 <= maxRawUtf8 &&
        (key.length + text.length) * 6 + 7 <= maxTotalBytes) {
      return text;
    }
    final rawBounded = _truncateUtf8(text, maxRawUtf8);
    return _truncateForJsonLimit(key, rawBounded, maxTotalBytes);
  }

  static String _truncateForJsonLimit(String key, String value, int maxJsonBytes) {
    final keyOverhead = 2 + _jsonStringUtf8Bytes(key) + 1; // {"key":...}
    final maxValueJsonBytes = maxJsonBytes - keyOverhead;
    if (maxValueJsonBytes < 2) return '';
    if (_jsonStringUtf8Bytes(value) <= maxValueJsonBytes) {
      return value;
    }

    // Linear scan over UTF-16 code units finds the exact longest valid prefix
    // fitting in maxValueJsonBytes with zero intermediate allocations.
    final len = value.length;
    var used = 2; // opening + closing quotes
    var end = 0;
    while (end < len) {
      final unit = value.codeUnitAt(end);
      int charBytes;
      var advance = 1;
      if (unit < 0x80) {
        if (unit == 0x22 ||
            unit == 0x5C ||
            unit == 0x08 ||
            unit == 0x09 ||
            unit == 0x0A ||
            unit == 0x0C ||
            unit == 0x0D) {
          charBytes = 2;
        } else if (unit < 0x20) {
          charBytes = 6;
        } else {
          charBytes = 1;
        }
      } else if (unit < 0x800) {
        charBytes = 2;
      } else if (unit >= 0xD800 && unit <= 0xDBFF) {
        if (end + 1 < len) {
          final next = value.codeUnitAt(end + 1);
          if (next >= 0xDC00 && next <= 0xDFFF) {
            charBytes = 4;
            advance = 2;
          } else {
            charBytes = 3;
          }
        } else {
          charBytes = 3;
        }
      } else {
        charBytes = 3;
      }
      if (used + charBytes > maxValueJsonBytes) break;
      used += charBytes;
      end += advance;
    }
    if (end <= 0) return '';
    return value.substring(0, end);
  }

  static String _truncateUtf8(String value, int maxBytes) {
    if (maxBytes <= 0) return '';
    final len = value.length;
    var used = 0;
    var end = 0;
    while (end < len) {
      final unit = value.codeUnitAt(end);
      int charBytes;
      var advance = 1;
      if (unit < 0x80) {
        charBytes = 1;
      } else if (unit < 0x800) {
        charBytes = 2;
      } else if (unit >= 0xD800 && unit <= 0xDBFF) {
        if (end + 1 < len) {
          final next = value.codeUnitAt(end + 1);
          if (next >= 0xDC00 && next <= 0xDFFF) {
            charBytes = 4;
            advance = 2;
          } else {
            charBytes = 3;
          }
        } else {
          charBytes = 3;
        }
      } else {
        charBytes = 3;
      }
      if (used + charBytes > maxBytes) break;
      used += charBytes;
      end += advance;
    }
    if (end >= len) return value;
    return value.substring(0, end);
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

/// Lightweight presence-only draft key set that notifies listeners ONLY when a
/// session draft transitions between empty/whitespace-only and non-empty,
/// avoiding sidebar rebuilds on intra-draft keystrokes.
class DraftKeysController extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    ref.read(draftsProvider);
    final initial = ref.read(draftsProvider.notifier).nonEmptyKeys;

    ref.listen<Map<String, String>>(draftsProvider, (_, _) {
      final nextKeys = ref.read(draftsProvider.notifier).nonEmptyKeys;
      if (!identical(state, nextKeys)) {
        state = nextKeys;
      }
    });

    return initial;
  }

  /// Returns whether [sessionId] (optionally scoped to [hostId]) currently has
  /// a non-whitespace saved draft.
  bool hasDraft(String? sessionId, {String? hostId}) =>
      state.contains(DraftsController.storageKeyFor(sessionId, hostId: hostId));
}

final draftKeysProvider = NotifierProvider<DraftKeysController, Set<String>>(
  DraftKeysController.new,
);
