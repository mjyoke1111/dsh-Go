import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'shared_prefs_provider.dart';

/// [SharedPreferences] key storing user-created custom prompt templates.
const String kTemplatesPrefsKey = 'feather.templates.v1';

/// A reusable prompt template available on the empty chat canvas and `/templates`.
class PromptTemplate {
  const PromptTemplate({
    required this.id,
    required this.title,
    required this.prompt,
    this.builtIn = false,
  });

  final String id;
  final String title;
  final String prompt;
  final bool builtIn;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'prompt': prompt,
  };

  static PromptTemplate? fromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final id = raw['id'];
    final title = raw['title'];
    final prompt = raw['prompt'];
    if (id is! String ||
        title is! String ||
        prompt is! String) {
      return null;
    }
    final cleanId = id.trim();
    final cleanTitle = title.trim();
    final cleanPrompt = prompt.trim();
    if (cleanId.isEmpty || cleanTitle.isEmpty || cleanPrompt.isEmpty) {
      return null;
    }
    return PromptTemplate(
      id: cleanId,
      title: cleanTitle,
      prompt: cleanPrompt,
      builtIn: false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PromptTemplate &&
      other.id == id &&
      other.title == title &&
      other.prompt == prompt &&
      other.builtIn == builtIn;

  @override
  int get hashCode => Object.hash(id, title, prompt, builtIn);

  @override
  String toString() => 'PromptTemplate($id, "$title", builtIn: $builtIn)';
}

/// Curated built-in prompt templates shipped with DSH Feather.
const List<PromptTemplate> kBuiltInPromptTemplates = <PromptTemplate>[
  PromptTemplate(
    id: 'builtin_debug',
    title: 'Debug & Root Cause',
    prompt:
        'Investigate this issue systematically, identify the root cause with concrete evidence, '
        'and propose the minimal verified fix:\n\n',
    builtIn: true,
  ),
  PromptTemplate(
    id: 'builtin_review',
    title: 'Code Review',
    prompt:
        'Review the following code for correctness, edge cases, security issues, performance '
        'bottlenecks, and maintainability:\n\n',
    builtIn: true,
  ),
  PromptTemplate(
    id: 'builtin_perf',
    title: 'Optimize Performance',
    prompt:
        'Analyze the hot paths, memory allocations, and latency bottlenecks here, then '
        'recommend concrete optimizations with trade-offs:\n\n',
    builtIn: true,
  ),
  PromptTemplate(
    id: 'builtin_arch',
    title: 'Explain Architecture',
    prompt:
        'Explain the high-level architecture, key abstractions, data flow, and design '
        'trade-offs of this codebase or module:\n\n',
    builtIn: true,
  ),
  PromptTemplate(
    id: 'builtin_summary',
    title: 'Summarize & Action Items',
    prompt:
        'Summarize the key points concisely and list concrete, prioritized action items:\n\n',
    builtIn: true,
  ),
];

/// Riverpod controller managing built-in + persisted custom prompt templates.
class TemplatesController extends Notifier<List<PromptTemplate>> {
  static const String prefsKey = kTemplatesPrefsKey;
  static const int maxCustomTemplates = 50;

  static int _idSequence = 0;

  SharedPreferences? _prefs;

  @override
  List<PromptTemplate> build() {
    _prefs = _tryWatchPrefs();
    final custom = _readCustomTemplates(_prefs);
    return _combine(custom);
  }

  /// Adds a custom prompt template and persists it to [SharedPreferences].
  ///
  /// Returns the created [PromptTemplate], or `null` if [title] or [prompt] is blank.
  Future<PromptTemplate?> addTemplate(String title, String prompt) async {
    final trimmedTitle = title.trim();
    final trimmedPrompt = prompt.trim();
    if (trimmedTitle.isEmpty || trimmedPrompt.isEmpty) return null;

    final created = PromptTemplate(
      id: 'custom_${DateTime.now().microsecondsSinceEpoch}_${++_idSequence}',
      title: trimmedTitle,
      prompt: trimmedPrompt,
      builtIn: false,
    );

    final custom = [
      for (final template in state)
        if (!template.builtIn) template,
      created,
    ];
    final bounded = custom.length > maxCustomTemplates
        ? custom.sublist(custom.length - maxCustomTemplates)
        : custom;

    state = _combine(bounded);
    await _persistCustomTemplates(bounded);
    return created;
  }

  /// Removes a custom template by [id]. Built-in templates are preserved.
  Future<void> removeTemplate(String id) async {
    final existingCustom = [
      for (final template in state)
        if (!template.builtIn) template,
    ];
    final remaining = [
      for (final template in existingCustom)
        if (template.id != id) template,
    ];
    if (remaining.length == existingCustom.length) return;

    state = _combine(remaining);
    await _persistCustomTemplates(remaining);
  }

  /// Clears all user-created custom templates and restores only [kBuiltInPromptTemplates].
  Future<void> resetDefaults() async {
    state = kBuiltInPromptTemplates;
    final prefs = _prefs ?? _tryReadPrefs();
    if (prefs == null) return;
    try {
      await prefs.remove(prefsKey);
    } on Object {
      // Persistence is best-effort.
    }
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

  static List<PromptTemplate> _combine(List<PromptTemplate> custom) {
    if (custom.isEmpty) return kBuiltInPromptTemplates;
    return List<PromptTemplate>.unmodifiable(<PromptTemplate>[
      ...kBuiltInPromptTemplates,
      ...custom,
    ]);
  }

  static List<PromptTemplate> _readCustomTemplates(SharedPreferences? prefs) {
    if (prefs == null) return const [];
    final raw = prefs.getString(prefsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<Object?>) return const [];
      final seenIds = {for (final builtIn in kBuiltInPromptTemplates) builtIn.id};
      final custom = <PromptTemplate>[];
      for (final item in decoded) {
        if (custom.length >= maxCustomTemplates) break;
        final parsed = PromptTemplate.fromJson(item);
        if (parsed == null || !seenIds.add(parsed.id)) continue;
        custom.add(parsed);
      }
      return custom;
    } on Object {
      return const [];
    }
  }

  Future<void> _persistCustomTemplates(List<PromptTemplate> custom) async {
    final prefs = _prefs ?? _tryReadPrefs();
    if (prefs == null) return;
    try {
      if (custom.isEmpty) {
        await prefs.remove(prefsKey);
      } else {
        await prefs.setString(
          prefsKey,
          jsonEncode([for (final template in custom) template.toJson()]),
        );
      }
    } on Object {
      // Persistence is best-effort; in-memory state stays updated.
    }
  }
}

final templatesProvider = NotifierProvider<TemplatesController, List<PromptTemplate>>(
  TemplatesController.new,
);
