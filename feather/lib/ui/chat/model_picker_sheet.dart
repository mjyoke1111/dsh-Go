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
  static const int _kCompactVirtualizeThreshold = 12;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _refreshing = false;
  bool _selecting = false;
  String? _selectingModelKey;
  String? _localError;

  ModelCatalog? _indexedCatalog;
  Map<String, ModelInfo> _modelByKey = const <String, ModelInfo>{};
  List<({String name, String lowerName, List<({ModelInfo model, String searchHaystack})> models})> _indexedGroups =
      const [];

  ModelCatalog? _entriesCatalog;
  String _entriesQuery = '';
  List<RecentModelEntry>? _entriesRecent;
  List<_ModelPickerEntry> _cachedEntries = const <_ModelPickerEntry>[];
  bool _hasFilteredGroups = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _ensureCatalogIndexed(ModelCatalog? catalog) {
    if (identical(catalog, _indexedCatalog)) return;
    _indexedCatalog = catalog;
    if (catalog == null) {
      _modelByKey = const <String, ModelInfo>{};
      _indexedGroups = const [];
      return;
    }
    final byKey = <String, ModelInfo>{};
    for (final m in catalog.models) {
      byKey['${m.provider}\u0000${m.id}'] = m;
    }
    _modelByKey = byKey;
    _indexedGroups = [
      for (final group in catalog.groups)
        (
          name: group.name,
          lowerName: group.name.toLowerCase(),
          models: [
            for (final m in group.models)
              (
                model: m,
                searchHaystack: '${m.name}\u0000${m.id}\u0000${m.provider}'.toLowerCase(),
              ),
          ],
        ),
    ];
  }

  void _ensureFilteredEntries(
    ModelCatalog? catalog,
    String query,
    List<RecentModelEntry> recentEntries,
  ) {
    if (identical(catalog, _entriesCatalog) &&
        query == _entriesQuery &&
        identical(recentEntries, _entriesRecent)) {
      return;
    }
    _entriesCatalog = catalog;
    _entriesQuery = query;
    _entriesRecent = recentEntries;

    if (catalog == null || catalog.groups.isEmpty) {
      _cachedEntries = const <_ModelPickerEntry>[];
      _hasFilteredGroups = false;
      return;
    }

    final entries = <_ModelPickerEntry>[];

    // 1. Recent models strip (shown only when filter query is empty).
    if (query.isEmpty && recentEntries.isNotEmpty) {
      final recentItems = <({RecentModelEntry entry, ModelInfo info})>[];
      for (final entry in recentEntries) {
        final info = _modelByKey['${entry.provider}\u0000${entry.model}'];
        if (info != null) {
          recentItems.add((entry: entry, info: info));
        }
      }
      if (recentItems.isNotEmpty) {
        entries.add(_RecentStripEntry(recentItems));
      }
    }

    // 2. Single-pass filtered provider groups flattened into virtualized rows.
    var matchedGroupCount = 0;
    for (final group in _indexedGroups) {
      final List<ModelInfo> matched;
      if (query.isEmpty || group.lowerName.contains(query)) {
        matched = [for (final m in group.models) m.model];
      } else {
        matched = <ModelInfo>[
          for (final m in group.models)
            if (m.searchHaystack.contains(query)) m.model,
        ];
      }
      if (matched.isEmpty) continue;
      matchedGroupCount++;
      entries.add(_GroupHeaderEntry(group.name));
      for (var i = 0; i < matched.length; i++) {
        entries.add(
          _ModelRowEntry(
            model: matched[i],
            isFirst: i == 0,
            isLast: i == matched.length - 1,
          ),
        );
      }
    }

    _hasFilteredGroups = matchedGroupCount > 0;
    if (!_hasFilteredGroups) {
      _cachedEntries = const <_ModelPickerEntry>[];
      return;
    }

    // 3. Provider failures & footer button.
    for (final failure in catalog.failures) {
      entries.add(_FailureEntry('${failure.name}: ${failure.message}'));
    }
    entries.add(const _ManageProvidersFooterEntry());
    _cachedEntries = entries;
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
    return _modelByKey['$provider\u0000$modelId'];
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
    final query = _searchQuery.trim().toLowerCase();
    _ensureCatalogIndexed(catalog);
    _ensureFilteredEntries(catalog, query, recentEntries);

    final activeProvider = currentProvider ?? catalog?.defaultSelection?.provider;
    final activeModelId = currentModel ?? catalog?.defaultSelection?.model;
    final activeEffort = currentReasoningEffort ?? catalog?.defaultSelection?.reasoningEffort;
    final selectedInfo = _activeModelInfo(catalog, currentProvider, currentModel);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final entries = _cachedEntries;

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
            else if (!_hasFilteredGroups)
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
                child: ListView.builder(
                  shrinkWrap: entries.length <= _kCompactVirtualizeThreshold,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  itemCount: entries.length,
                  itemBuilder: (context, index) => _buildEntry(
                    context,
                    c,
                    entries[index],
                    activeProvider: activeProvider,
                    activeModelId: activeModelId,
                    activeEffort: activeEffort,
                  ),
                ),
              ),
          ],
        ),
          ),
        );
      },
    );
  }

  Widget _buildEntry(
    BuildContext context,
    FeatherColors c,
    _ModelPickerEntry entry, {
    required String? activeProvider,
    required String? activeModelId,
    required String? activeEffort,
  }) {
    switch (entry) {
      case _RecentStripEntry(:final items):
        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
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
                  for (final item in items)
                    _RecentModelChip(
                      key: ValueKey<String>('recent_model_${item.info.provider}::${item.info.id}'),
                      label: item.info.name,
                      selected: item.info.provider == activeProvider && item.info.id == activeModelId,
                      switching: _selectingModelKey == '${item.info.provider}::${item.info.id}',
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
            ],
          ),
        );
      case _GroupHeaderEntry(:final name):
        return Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8, left: 2),
          child: Text(
            name,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.inkMuted,
              letterSpacing: 0.2,
            ),
          ),
        );
      case _ModelRowEntry(:final model, :final isFirst, :final isLast):
        final row = _ModelRow(
          model: model,
          selected: model.provider == activeProvider && model.id == activeModelId,
          switching: _selectingModelKey == '${model.provider}::${model.id}',
          onTap: _selecting
              ? null
              : () async {
                  final keptEffort = model.efforts.any((e) => e.id == activeEffort)
                      ? activeEffort
                      : model.defaultEffort;
                  final ok = await _select(
                    provider: model.provider,
                    model: model.id,
                    reasoningEffort: keptEffort,
                  );
                  if (ok && context.mounted && model.efforts.isEmpty) {
                    Navigator.of(context).pop();
                  }
                },
        );
        final Widget slice;
        if (isFirst && isLast) {
          slice = DecoratedBox(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border, width: 1),
            ),
            child: row,
          );
        } else if (!isFirst && !isLast) {
          final side = BorderSide(color: c.border, width: 1);
          slice = DecoratedBox(
            decoration: BoxDecoration(
              color: c.surface,
              border: Border(left: side, right: side, top: side),
            ),
            child: row,
          );
        } else {
          slice = CustomPaint(
            painter: _GroupEndSlicePainter(
              isTop: isFirst,
              fillColor: c.surface,
              borderColor: c.border,
            ),
            child: row,
          );
        }
        return isLast ? Padding(padding: const EdgeInsets.only(bottom: 12), child: slice) : slice;
      case _FailureEntry(:final message):
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            message,
            style: TextStyle(fontSize: 12, color: c.warning),
          ),
        );
      case _ManageProvidersFooterEntry():
        return Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              widget.onOpenSettings();
            },
            icon: const Icon(Icons.tune_rounded, size: 16),
            label: const Text('Manage API keys & custom providers'),
          ),
        );
    }
  }
}

sealed class _ModelPickerEntry {
  const _ModelPickerEntry();
}

class _RecentStripEntry extends _ModelPickerEntry {
  const _RecentStripEntry(this.items);

  final List<({RecentModelEntry entry, ModelInfo info})> items;
}

class _GroupHeaderEntry extends _ModelPickerEntry {
  const _GroupHeaderEntry(this.name);

  final String name;
}

class _ModelRowEntry extends _ModelPickerEntry {
  const _ModelRowEntry({
    required this.model,
    required this.isFirst,
    required this.isLast,
  });

  final ModelInfo model;
  final bool isFirst;
  final bool isLast;
}

class _FailureEntry extends _ModelPickerEntry {
  const _FailureEntry(this.message);

  final String message;
}

class _ManageProvidersFooterEntry extends _ModelPickerEntry {
  const _ManageProvidersFooterEntry();
}

/// Paints rounded top or bottom card ends for virtualized grouped rows without
/// triggering Flutter's uniform-border BoxDecoration assertion.
class _GroupEndSlicePainter extends CustomPainter {
  const _GroupEndSlicePainter({
    required this.isTop,
    required this.fillColor,
    required this.borderColor,
  });

  static const double _radius = 12.0;

  final bool isTop;
  final Color fillColor;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1.0 || size.height <= 1.0) return;
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndCorners(
      rect,
      topLeft: isTop ? const Radius.circular(_radius) : Radius.zero,
      topRight: isTop ? const Radius.circular(_radius) : Radius.zero,
      bottomLeft: isTop ? Radius.zero : const Radius.circular(_radius),
      bottomRight: isTop ? Radius.zero : const Radius.circular(_radius),
    );
    canvas.drawRRect(rrect, Paint()..color = fillColor);

    final stroke = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    final inset = rect.deflate(0.5);
    final r = math.max(0.0, math.min(_radius, math.min(inset.width, inset.height) / 2));
    final path = Path();
    if (isTop) {
      path
        ..moveTo(inset.left, rect.bottom)
        ..lineTo(inset.left, inset.top + r)
        ..arcToPoint(Offset(inset.left + r, inset.top), radius: Radius.circular(r))
        ..lineTo(inset.right - r, inset.top)
        ..arcToPoint(Offset(inset.right, inset.top + r), radius: Radius.circular(r))
        ..lineTo(inset.right, rect.bottom);
    } else {
      canvas.drawLine(Offset(inset.left, inset.top), Offset(inset.right, inset.top), stroke);
      path
        ..moveTo(inset.left, rect.top)
        ..lineTo(inset.left, inset.bottom - r)
        ..arcToPoint(Offset(inset.left + r, inset.bottom), radius: Radius.circular(r), clockwise: false)
        ..lineTo(inset.right - r, inset.bottom)
        ..arcToPoint(Offset(inset.right, inset.bottom - r), radius: Radius.circular(r), clockwise: false)
        ..lineTo(inset.right, rect.top);
    }
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(_GroupEndSlicePainter oldDelegate) =>
      oldDelegate.isTop != isTop ||
      oldDelegate.fillColor != fillColor ||
      oldDelegate.borderColor != borderColor;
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
