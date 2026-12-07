import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';

/// Opens the modal bottom sheet for configuring or editing a custom `llm-pi-ai` provider.
Future<void> showCustomProviderSheet(
  BuildContext context, {
  ProviderProfile? existing,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => CustomProviderSheet(existing: existing),
  );
}

class CustomProviderSheet extends ConsumerStatefulWidget {
  const CustomProviderSheet({super.key, this.existing});

  final ProviderProfile? existing;

  @override
  ConsumerState<CustomProviderSheet> createState() => _CustomProviderSheetState();
}

class _CustomProviderSheetState extends ConsumerState<CustomProviderSheet> {
  final TextEditingController _routeController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _manualModelController = TextEditingController();

  ProviderApi _api = ProviderApi.openaiCompletions;
  bool _obscureApiKey = true;
  bool _discovering = false;
  bool _saving = false;
  String? _error;

  List<DiscoveredModel> _discovered = const [];
  final Map<String, ProviderModelSpec> _selectedModels = {};

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    _syncFromExisting(widget.existing);
  }

  @override
  void didUpdateWidget(CustomProviderSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.existing != oldWidget.existing) {
      _syncFromExisting(widget.existing);
    }
  }

  void _syncFromExisting(ProviderProfile? existing) {
    _routeController.text = existing?.route ?? '';
    _nameController.text = existing?.displayName ?? '';
    _baseUrlController.text = existing?.baseUrl ?? '';
    _apiKeyController.clear();
    _manualModelController.clear();
    _api = ProviderApi.fromWire(existing?.api) ?? ProviderApi.openaiCompletions;
    _discovered = const [];
    _error = null;
    _selectedModels.clear();
    if (existing != null) {
      for (final model in existing.models) {
        _selectedModels[model.id] = model;
      }
    }
  }

  @override
  void dispose() {
    _routeController.dispose();
    _nameController.dispose();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _manualModelController.dispose();
    super.dispose();
  }

  Future<void> _fetchModels() async {
    final baseUrl = _baseUrlController.text.trim();
    if (baseUrl.isEmpty) {
      setState(() => _error = 'Enter a Base URL before fetching models.');
      return;
    }
    setState(() {
      _discovering = true;
      _error = null;
    });
    try {
      final apiKey = _apiKeyController.text.trim();
      final found = await ref.read(settingsProvider.notifier).discoverModels(
        api: _api,
        baseUrl: baseUrl,
        apiKey: apiKey.isEmpty ? null : apiKey,
      );
      if (!mounted) return;
      setState(() {
        _discovered = found;
        if (found.isEmpty) {
          _error = 'Endpoint returned no models. Add model IDs manually below.';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Fetch failed: $e');
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  void _addManualModel() {
    final id = _manualModelController.text.trim();
    if (id.isEmpty) return;
    setState(() {
      _selectedModels[id] = ProviderModelSpec(id: id);
      _manualModelController.clear();
      _error = null;
    });
  }

  Future<void> _save() async {
    final route = _routeController.text.trim().toLowerCase();
    final name = _nameController.text.trim();
    final baseUrl = _baseUrlController.text.trim();
    final apiKey = _apiKeyController.text.trim();

    if (!providerRoutePattern.hasMatch(route)) {
      setState(() => _error = 'Route must be lowercase letters, digits, and single hyphens (e.g. openrouter).');
      return;
    }
    if (baseUrl.isEmpty) {
      setState(() => _error = 'Enter a Base URL.');
      return;
    }
    if (_selectedModels.isEmpty) {
      setState(() => _error = 'Select or add at least one model.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final existing = widget.existing;
      final existingKeyEnv = existing?.apiKeyEnv?.trim();
      final effectiveApiKeyEnv = apiKey.isNotEmpty
          ? ((existingKeyEnv != null && existingKeyEnv.isNotEmpty)
                ? existingKeyEnv
                : deriveProviderKeyRef(route))
          : existingKeyEnv;
      final profile = ProviderProfile(
        route: route,
        displayName: name.isEmpty ? null : name,
        api: _api.wire,
        baseUrl: baseUrl,
        apiKeyEnv: effectiveApiKeyEnv,
        models: _selectedModels.values.toList(growable: false),
        headers: existing?.headers ?? const {},
        modelOverrides: existing?.modelOverrides ?? const {},
        defaultContextWindow: existing?.defaultContextWindow,
        defaultMaxTokens: existing?.defaultMaxTokens,
        defaultInput: existing?.defaultInput,
      );
      await ref.read(settingsProvider.notifier).saveCustomProvider(
        profile: profile,
        apiKey: apiKey.isEmpty ? null : apiKey,
      );
      if (!mounted) return;
      final nav = Navigator.of(context);
      if (nav.canPop()) nav.pop();
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not save provider: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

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
        final preferredMax = math.min(usableHeight * 0.92, screenHeight * 0.88);
        final sheetMaxHeight = math.min(
          usableHeight,
          math.max(math.min(180.0, usableHeight), preferredMax),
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
                      _isEditing ? 'Edit Custom Provider' : 'Add Custom Provider',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                  ),
                ],
              ),
            ),
            Divider(color: c.border, height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _routeController,
                            enabled: !_isEditing,
                            autocorrect: false,
                            decoration: const InputDecoration(
                              labelText: 'Route ID',
                              hintText: 'openrouter',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _nameController,
                            decoration: const InputDecoration(
                              labelText: 'Display name',
                              hintText: 'OpenRouter',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<ProviderApi>(
                      initialValue: _api,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Protocol'),
                      items: const [
                        DropdownMenuItem(
                          value: ProviderApi.openaiCompletions,
                          child: Text('openai-completions', overflow: TextOverflow.ellipsis),
                        ),
                        DropdownMenuItem(
                          value: ProviderApi.openaiResponses,
                          child: Text('openai-responses', overflow: TextOverflow.ellipsis),
                        ),
                        DropdownMenuItem(
                          value: ProviderApi.anthropicMessages,
                          child: Text('anthropic-messages', overflow: TextOverflow.ellipsis),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) setState(() => _api = value);
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _baseUrlController,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Base URL',
                        hintText: 'https://api.openai.com/v1',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _apiKeyController,
                      obscureText: _obscureApiKey,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: InputDecoration(
                        labelText: _isEditing ? 'API Key (leave blank to keep existing)' : 'API Key (optional)',
                        hintText: _isEditing ? 'Stored key preserved if left blank' : 'Optional provider API key',
                        suffixIcon: IconButton(
                          tooltip: _obscureApiKey ? 'Show API key' : 'Hide API key',
                          onPressed: () => setState(() => _obscureApiKey = !_obscureApiKey),
                          icon: Icon(
                            _obscureApiKey ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _discovering ? null : _fetchModels,
                          icon: _discovering
                              ? SizedBox.square(
                                  dimension: 14,
                                  child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                                )
                              : const Icon(Icons.cloud_download_outlined, size: 16),
                          label: const Text('Fetch Models'),
                        ),
                        Text(
                          '${_selectedModels.length} selected',
                          style: TextStyle(fontSize: 12.5, color: c.inkSecondary),
                        ),
                      ],
                    ),
                    if (_discovered.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        height: math.min(160.0, _discovered.length * 44.0),
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border, width: 1),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(9),
                          child: ListView.separated(
                            primary: false,
                            itemCount: _discovered.length,
                            separatorBuilder: (_, _) => Divider(color: c.border, height: 1),
                            itemBuilder: (ctx, idx) {
                              final m = _discovered[idx];
                              final checked = _selectedModels.containsKey(m.id);
                              return InkWell(
                                onTap: () => setState(() {
                                  if (checked) {
                                    _selectedModels.remove(m.id);
                                  } else {
                                    _selectedModels[m.id] = m.toSpec();
                                  }
                                }),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  child: Row(
                                    children: [
                                      Icon(
                                        checked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                                        size: 18,
                                        color: checked ? c.accent : c.inkMuted,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          m.id,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: FeatherStyle.mono(fontSize: 12, color: c.ink),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _manualModelController,
                            autocorrect: false,
                            onSubmitted: (_) => _addManualModel(),
                            decoration: const InputDecoration(
                              labelText: 'Manual model ID',
                              hintText: 'e.g. deepseek/deepseek-r1',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: _addManualModel,
                          child: const Text('Add'),
                        ),
                      ],
                    ),
                    if (_selectedModels.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final id in _selectedModels.keys)
                            Container(
                              padding: const EdgeInsets.fromLTRB(9, 4, 5, 4),
                              decoration: BoxDecoration(
                                color: c.surface,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: c.border, width: 1),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      id,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: FeatherStyle.mono(fontSize: 11.5, color: c.ink),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Tooltip(
                                    message: 'Remove $id',
                                    child: Semantics(
                                      button: true,
                                      label: 'Remove $id',
                                      child: InkWell(
                                        onTap: () => setState(() => _selectedModels.remove(id)),
                                        borderRadius: BorderRadius.circular(10),
                                        child: Padding(
                                          padding: const EdgeInsets.all(2),
                                          child: Icon(Icons.close_rounded, size: 14, color: c.inkMuted),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(_error!, style: TextStyle(fontSize: 12.5, color: c.danger)),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: Theme.of(context).colorScheme.onPrimary,
                              ),
                            )
                          : Text(_isEditing ? 'Save Changes' : 'Save Provider'),
                    ),
                  ],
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
}
