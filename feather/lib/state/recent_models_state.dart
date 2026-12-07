import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'shared_prefs_provider.dart';

/// An immutable recently selected model entry persisted per host.
class RecentModelEntry {
  const RecentModelEntry({
    required this.provider,
    required this.model,
    this.reasoningEffort,
  });

  final String provider;
  final String model;
  final String? reasoningEffort;

  Map<String, Object?> toJson() => <String, Object?>{
    'provider': provider,
    'model': model,
    'reasoningEffort': ?reasoningEffort,
  };

  static RecentModelEntry? fromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final rawProvider = raw['provider'];
    final rawModel = raw['model'];
    if (rawProvider is! String || rawModel is! String) return null;
    final provider = rawProvider.trim();
    final model = rawModel.trim();
    if (provider.isEmpty || model.isEmpty) return null;
    final rawEffort = raw['reasoningEffort'];
    final effort = rawEffort is String && rawEffort.trim().isNotEmpty ? rawEffort.trim() : null;
    return RecentModelEntry(
      provider: provider,
      model: model,
      reasoningEffort: effort,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RecentModelEntry &&
      other.provider == provider &&
      other.model == model &&
      other.reasoningEffort == reasoningEffort;

  @override
  int get hashCode => Object.hash(provider, model, reasoningEffort);

  @override
  String toString() =>
      'RecentModelEntry(provider: $provider, model: $model, reasoningEffort: $reasoningEffort)';
}

/// Manages a per-host LRU list of recently selected models (max 6 per host),
/// persisted in [SharedPreferences] under `'feather.recent_models.v1.<hostId>'`.
class RecentModelsController extends Notifier<Map<String, List<RecentModelEntry>>> {
  static const String prefsKeyPrefix = 'feather.recent_models.v1.';
  static const int maxEntriesPerHost = 6;

  SharedPreferences? _prefs;
  Future<void> _writeChain = Future<void>.value();

  static String prefsKeyForHost(String hostId) => '$prefsKeyPrefix$hostId';

  @override
  Map<String, List<RecentModelEntry>> build() {
    _prefs = _tryWatchPrefs();
    final prefs = _prefs;
    if (prefs == null) {
      return const <String, List<RecentModelEntry>>{};
    }

    final hydrated = <String, List<RecentModelEntry>>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(prefsKeyPrefix)) continue;
      final hostId = key.substring(prefsKeyPrefix.length).trim();
      if (hostId.isEmpty) continue;
      final entries = _readHostEntries(prefs, key);
      if (entries.isNotEmpty) {
        hydrated[hostId] = entries;
      }
    }

    if (hydrated.isEmpty) {
      return const <String, List<RecentModelEntry>>{};
    }
    return Map<String, List<RecentModelEntry>>.unmodifiable(hydrated);
  }

  /// Returns the MRU-ordered recent models for [hostId] (empty list if none).
  List<RecentModelEntry> forHost(String hostId) {
    final normalizedHost = hostId.trim();
    if (normalizedHost.isEmpty) return const <RecentModelEntry>[];
    return state[normalizedHost] ?? const <RecentModelEntry>[];
  }

  /// Records a model selection for [hostId], deduplicating by `(provider, model)`
  /// and evicting entries beyond [maxEntriesPerHost].
  Future<void> record({
    required String hostId,
    required String provider,
    required String model,
    String? reasoningEffort,
  }) {
    final normalizedHost = hostId.trim();
    final normalizedProvider = provider.trim();
    final normalizedModel = model.trim();
    final trimmedEffort = reasoningEffort?.trim();
    final normalizedEffort =
        trimmedEffort != null && trimmedEffort.isNotEmpty ? trimmedEffort : null;

    if (normalizedHost.isEmpty || normalizedProvider.isEmpty || normalizedModel.isEmpty) {
      return Future<void>.value();
    }

    final entry = RecentModelEntry(
      provider: normalizedProvider,
      model: normalizedModel,
      reasoningEffort: normalizedEffort,
    );

    final existing = state[normalizedHost] ?? const <RecentModelEntry>[];
    final nextList = <RecentModelEntry>[
      entry,
      for (final item in existing)
        if (item.provider != normalizedProvider || item.model != normalizedModel) item,
    ];
    if (nextList.length > maxEntriesPerHost) {
      nextList.removeRange(maxEntriesPerHost, nextList.length);
    }
    final frozenList = List<RecentModelEntry>.unmodifiable(nextList);

    final nextState = Map<String, List<RecentModelEntry>>.of(state)
      ..[normalizedHost] = frozenList;
    state = Map<String, List<RecentModelEntry>>.unmodifiable(nextState);

    return _persistHost(normalizedHost, frozenList);
  }

  /// Clears all saved recent model entries for [hostId].
  Future<void> clearHost(String hostId) {
    final normalizedHost = hostId.trim();
    if (normalizedHost.isEmpty) return Future<void>.value();
    if (state.containsKey(normalizedHost)) {
      final nextState = Map<String, List<RecentModelEntry>>.of(state)..remove(normalizedHost);
      state = nextState.isEmpty
          ? const <String, List<RecentModelEntry>>{}
          : Map<String, List<RecentModelEntry>>.unmodifiable(nextState);
    }
    return _persistHost(normalizedHost, const <RecentModelEntry>[]);
  }

  SharedPreferences? _tryWatchPrefs() {
    try {
      return ref.watch(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  SharedPreferences? _tryReadPrefs() {
    try {
      return ref.read(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  static List<RecentModelEntry> _readHostEntries(SharedPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return const <RecentModelEntry>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<Object?>) return const <RecentModelEntry>[];
      final entries = <RecentModelEntry>[];
      final seen = <String>{};
      for (final item in decoded) {
        if (entries.length >= maxEntriesPerHost) break;
        final parsed = RecentModelEntry.fromJson(item);
        if (parsed == null) continue;
        final dedupKey = '${parsed.provider}\u0000${parsed.model}';
        if (!seen.add(dedupKey)) continue;
        entries.add(parsed);
      }
      if (entries.isEmpty) return const <RecentModelEntry>[];
      return List<RecentModelEntry>.unmodifiable(entries);
    } on Object {
      return const <RecentModelEntry>[];
    }
  }

  Future<void> _persistHost(String hostId, List<RecentModelEntry> entries) {
    final prefs = _prefs ?? _tryReadPrefs();
    if (prefs == null) return Future<void>.value();
    final key = prefsKeyForHost(hostId);
    final encoded = entries.isEmpty
        ? null
        : jsonEncode(<Map<String, Object?>>[for (final entry in entries) entry.toJson()]);

    final write = _writeChain.then((_) async {
      try {
        if (encoded == null) {
          await prefs.remove(key);
        } else {
          await prefs.setString(key, encoded);
        }
      } on Object {
        // Recent-models persistence is best-effort.
      }
    });
    _writeChain = write.catchError((Object _) {});
    return write;
  }
}

final recentModelsProvider =
    NotifierProvider<RecentModelsController, Map<String, List<RecentModelEntry>>>(
      RecentModelsController.new,
    );
