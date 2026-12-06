import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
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
  bool _refreshing = false;
  bool _selecting = false;
  String? _localError;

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
      if (mounted) setState(() => _selecting = false);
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
    final activeProvider = currentProvider ?? catalog?.defaultSelection?.provider;
    final activeModelId = currentModel ?? catalog?.defaultSelection?.model;
    final activeEffort = currentReasoningEffort ?? catalog?.defaultSelection?.reasoningEffort;
    final selectedInfo = _activeModelInfo(catalog, currentProvider, currentModel);

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
            child: Row(
              children: [
                Text('Model', style: Theme.of(context).textTheme.titleMedium),
                const Spacer(),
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
                      Text(
                        'DeepThink / Reasoning',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.ink),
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
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.key_outlined, size: 28, color: c.inkMuted),
                  const SizedBox(height: 10),
                  Text(
                    isConnected ? 'No models available' : 'Engine not connected',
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
            )
          else
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                children: [
                  for (final group in catalog.groups) ...[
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
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({required this.model, required this.selected, required this.onTap});

  final ModelInfo model;
  final bool selected;
  final VoidCallback? onTap;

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
            Icon(
              selected ? Icons.check_circle_rounded : Icons.circle_outlined,
              size: 18,
              color: selected ? c.accent : c.border,
            ),
          ],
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
