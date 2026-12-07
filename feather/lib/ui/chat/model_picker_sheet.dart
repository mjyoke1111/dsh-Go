import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/recent_models_state.dart';
import '../../theme/feather_theme.dart';

/// Opens the clean model and reasoning effort picker sheet.
Future<void> showModelPickerSheet(
  BuildContext context, {
  required VoidCallback onOpenSettings,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => ModelPickerSheet(onOpenSettings: onOpenSettings),
  );
}

class ModelPickerSheet extends ConsumerStatefulWidget {
  const ModelPickerSheet({super.key, required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  @override
  ConsumerState<ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends ConsumerState<ModelPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _refreshing = false;
  bool _selecting = false;
  String? _selectingModelKey;
  String? _localError;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _localError = null;
    });
    try {
      await ref.read(chatProvider.notifier).refreshModels();
    } catch (e) {
      if (mounted) setState(() => _localError = '$e');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<bool> _select({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    if (_selecting) return false;
    setState(() {
      _selecting = true;
      _selectingModelKey = '$provider::$model';
      _localError = null;
    });
    try {
      await ref.read(chatProvider.notifier).selectModel(
        provider: provider,
        model: model,
        reasoningEffort: reasoningEffort,
      );
      return true;
    } catch (e) {
      if (mounted) setState(() => _localError = '$e');
      return false;
    } finally {
      if (mounted) {
        setState(() {
          _selecting = false;
          _selectingModelKey = null;
        });
      }
    }
  }

  ModelInfo? _activeModelInfo(
    ModelCatalog? catalog,
    String? currentProvider,
    String? currentModel,
  ) {
    if (catalog == null) return null;
    final provider = currentProvider ?? catalog.defaultSelection?.provider;
    final modelId = currentModel ?? catalog.defaultSelection?.model;
    if (provider == null || modelId == null) return null;
    for (final m in catalog.models) {
      if (m.provider == provider && m.id == modelId) return m;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final (catalog, currentProvider, currentModel, currentReasoningEffort) = ref.watch(
      chatProvider.select(
        (s) => (s.catalog, s.currentProvider, s.currentModel, s.currentReasoningEffort),
      ),
    );
    final isConnected = ref.watch(connectionProvider.select((c) => c.isConnected));
    final activeHostId = ref.watch(hostsProvider.select((h) => h.activeHostId));
    final recentEntries = ref.watch(
      recentModelsProvider.select((map) => map[activeHostId] ?? const <RecentModelEntry>[]),
    );
    final activeProvider = currentProvider ?? catalog?.defaultSelection?.provider;
    final activeModelId = currentModel ?? catalog?.defaultSelection?.model;
    final activeEffort = currentReasoningEffort ?? catalog?.defaultSelection?.reasoningEffort;
    final selectedInfo = _activeModelInfo(catalog, currentProvider, currentModel);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    final query = _searchQuery.trim().toLowerCase();
    final recentItems = <({RecentModelEntry entry, ModelInfo info})>[];
    if (catalog != null && query.isEmpty && recentEntries.isNotEmpty) {
      final modelByKey = <String, ModelInfo>{
        for (final m in catalog.models) '${m.provider}\u0000${m.id}': m,
      };
      for (final entry in recentEntries) {
        final info = modelByKey['${entry.provider}\u0000${entry.model}'];
        if (info != null) {
          recentItems.add((entry: entry, info: info));
        }
      }
    }
    final filteredGroups = catalog == null
        ? const <({String name, List<ModelInfo> models})>[]
        : [
            for (final group in catalog.groups)
              if (query.isEmpty || group.name.toLowerCase().contains(query))
                (name: group.name, models: group.models)
              else ...[
                if (group.models.any(
                  (m) =>
                      m.name.toLowerCase().contains(query) ||
                      m.id.toLowerCase().contains(query) ||
                      m.provider.toLowerCase().contains(query),
                ))
                  (
                    name: group.name,
                    models: [
                      for (final m in group.models)
                        if (m.name.toLowerCase().contains(query) ||
                            m.id.toLowerCase().contains(query) ||
                            m.provider.toLowerCase().contains(query))
                          m,
                    ],
                  ),
              ],
          ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final ancestorConsumedInset =
            constraints.hasBoundedHeight && constraints.maxHeight <= screenHeight - bottomInset + 1.0;
        final effectiveBottomInset = ancestorConsumedInset
            ? 0.0
            : (constraints.hasBoundedHeight
                ? math.min(bottomInset, math.max(0.0, constraints.maxHeight))
                : bottomInset);
        final usableHeight = constraints.hasBoundedHeight
            ? math.max(0.0, constraints.maxHeight - effectiveBottomInset)
            : math.max(0.0, screenHeight - bottomInset);
        final preferredMax = math.min(usableHeight * 0.85, screenHeight * 0.8);
        final sheetMaxHeight = math.min(
          usableHeight,
          math.max(math.min(160.0, usableHeight), preferredMax),
        );

        return Padding(
          padding: EdgeInsets.only(bottom: effectiveBottomInset),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: sheetMaxHeight),
            child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Model',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  if (_selecting) ...[
                    SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (isConnected)
                    IconButton(
                      onPressed: _refreshing ? null : _refresh,
                      tooltip: 'Refresh models',
                      icon: _refreshing
                          ? SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                            )
                          : Icon(Icons.refresh_rounded, size: 20, color: c.inkSecondary),
                    ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: 'Close',
                    icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                  ),
                ],
              ),
            ),
            Divider(color: c.border, height: 1),
            if (_localError != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: c.danger.withValues(alpha: 0.08),
                child: Text(_localError!, style: TextStyle(fontSize: 12.5, color: c.danger)),
              ),
            if (catalog != null && catalog.groups.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: TextField(
                  controller: _searchController,
                  onChanged: (value) => setState(() => _searchQuery = value),
                  style: TextStyle(fontSize: 13.5, color: c.ink),
                  decoration: InputDecoration(
                    hintText: 'Filter models...',
                    fillColor: c.surface,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    prefixIcon: Icon(Icons.search_rounded, size: 17, color: c.inkMuted),
                    prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    suffixIcon: _searchQuery.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear filter',
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                            icon: Icon(Icons.close_rounded, size: 16, color: c.inkMuted),
                          ),
                  ),
                ),
              ),
              Divider(color: c.border, height: 1),
            ],
            if (selectedInfo != null && selectedInfo.efforts.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.psychology_alt_outlined, size: 15, color: c.accent),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'DeepThink / Reasoning',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.ink),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final effort in selectedInfo.efforts)
                          _EffortChip(
                            label: effort.name,
                            selected: (activeEffort ?? selectedInfo.defaultEffort) == effort.id,
                            onTap: _selecting
                                ? null
                                : () => unawaited(
                                    _select(
                                      provider: selectedInfo.provider,
                                      model: selectedInfo.id,
                                      reasoningEffort: effort.id,
                                    ),
                                  ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Divider(color: c.border, height: 1),
            ],
            if (catalog == null || catalog.groups.isEmpty)
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.key_outlined, size: 28, color: c.inkMuted),
                      const SizedBox(height: 10),
                      Text(
                        isConnected ? 'No models available' : 'Engine not connected',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        isConnected
                            ? 'Add your DeepSeek API key or a custom provider in Settings to enable models.'
                            : 'Start the local engine or connect to a remote host first.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, height: 1.45, color: c.inkSecondary),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onOpenSettings();
                        },
                        child: const Text('Open Settings → API Keys'),
                      ),
                    ],
                  ),
                ),
              )
            else if (filteredGroups.isEmpty)
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.search_off_rounded, size: 26, color: c.inkMuted),
                      const SizedBox(height: 8),
                      Text(
                        'No models matching "${_searchQuery.trim()}"',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, color: c.inkSecondary),
                      ),
                      const SizedBox(height: 10),
                      TextButton(
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                        child: const Text('Clear filter'),
                      ),
                    ],
                  ),
                ),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  children: [
                    if (recentItems.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 8, left: 2),
                        child: Text(
                          'Recent',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: c.inkMuted,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final item in recentItems)
                            _RecentModelChip(
                              key: ValueKey<String>('recent_model_${item.info.provider}::${item.info.id}'),
                              label: item.info.name,
                              selected: item.info.provider == activeProvider &&
                                  item.info.id == activeModelId,
                              switching: _selectingModelKey ==
                                  '${item.info.provider}::${item.info.id}',
                              onTap: _selecting
                                  ? null
                                  : () async {
                                      final target = item.info;
                                      final preferredEffort = item.entry.reasoningEffort;
                                      final resolvedEffort =
                                          (preferredEffort != null &&
                                              target.efforts.any((e) => e.id == preferredEffort))
                                          ? preferredEffort
                                          : (target.efforts.any((e) => e.id == activeEffort)
                                              ? activeEffort
                                              : target.defaultEffort);
                                      final ok = await _select(
                                        provider: target.provider,
                                        model: target.id,
                                        reasoningEffort: resolvedEffort,
                                      );
                                      if (ok && context.mounted && target.efforts.isEmpty) {
                                        unawaited(Navigator.of(context).maybePop());
                                      }
                                    },
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                    ],
                    for (final group in filteredGroups) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 8, left: 2),
                        child: Text(
                          group.name,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: c.inkMuted,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: c.border, width: 1),
                        ),
                        child: Column(
                          children: [
                            for (var i = 0; i < group.models.length; i++) ...[
                              if (i > 0) Divider(color: c.border, height: 1),
                              _ModelRow(
                                model: group.models[i],
                                selected: group.models[i].provider == activeProvider &&
                                    group.models[i].id == activeModelId,
                                switching: _selectingModelKey ==
                                    '${group.models[i].provider}::${group.models[i].id}',
                                onTap: _selecting
                                    ? null
                                    : () async {
                                        final target = group.models[i];
                                        final keptEffort = target.efforts.any((e) => e.id == activeEffort)
                                            ? activeEffort
                                            : target.defaultEffort;
                                        final ok = await _select(
                                          provider: target.provider,
                                          model: target.id,
                                          reasoningEffort: keptEffort,
                                        );
                                        if (ok && context.mounted && target.efforts.isEmpty) {
                                          Navigator.of(context).pop();
                                        }
                                      },
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (catalog.failures.isNotEmpty) ...[
                      for (final failure in catalog.failures)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '${failure.name}: ${failure.message}',
                            style: TextStyle(fontSize: 12, color: c.warning),
                          ),
                        ),
                    ],
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onOpenSettings();
                        },
                        icon: const Icon(Icons.tune_rounded, size: 16),
                        label: const Text('Manage API keys & custom providers'),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
          ),
        );
      },
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({
    required this.model,
    required this.selected,
    required this.onTap,
    this.switching = false,
  });

  final ModelInfo model;
  final bool selected;
  final VoidCallback? onTap;
  final bool switching;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final showId = model.name.trim() != model.id.trim();

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          model.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                            color: selected ? c.accent : c.ink,
                          ),
                        ),
                      ),
                      if (model.efforts.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.psychology_alt_outlined, size: 14, color: c.inkMuted),
                      ],
                    ],
                  ),
                  if (showId || (model.description?.isNotEmpty ?? false)) ...[
                    const SizedBox(height: 2),
                    Text(
                      showId ? model.id : model.description!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FeatherStyle.mono(fontSize: 11.5, height: 1.3, color: c.inkMuted),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (switching)
              SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
              )
            else
              Icon(
                selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                size: 18,
                color: selected ? c.accent : c.inkMuted,
              ),
          ],
        ),
      ),
    );
  }
}

class _RecentModelChip extends StatelessWidget {
  const _RecentModelChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.switching = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final bool switching;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Recent model $label',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: FeatherStyle.animFast,
          curve: FeatherStyle.animCurve,
          constraints: const BoxConstraints(maxWidth: 240),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          decoration: BoxDecoration(
            color: selected ? c.accentSoft : c.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: selected ? c.accent : c.border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (switching)
                SizedBox.square(
                  dimension: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: c.accent),
                )
              else
                Icon(
                  selected ? Icons.check_rounded : Icons.history_rounded,
                  size: 13.5,
                  color: selected ? c.accent : c.inkMuted,
                ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? c.accent : c.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EffortChip extends StatelessWidget {
  const _EffortChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: FeatherStyle.animFast,
        curve: FeatherStyle.animCurve,
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : c.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? c.accent : c.border, width: 1),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? c.accent : c.inkSecondary,
          ),
        ),
      ),
    );
  }
}
