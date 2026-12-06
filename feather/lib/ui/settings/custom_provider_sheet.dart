import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';

/// Opens the modal bottom sheet for configuring a custom `llm-pi-ai` provider.
Future<void> showCustomProviderSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const CustomProviderSheet(),
  );
}

class CustomProviderSheet extends ConsumerStatefulWidget {
  const CustomProviderSheet({super.key});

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
  bool _discovering = false;
  bool _saving = false;
  String? _error;

  List<DiscoveredModel> _discovered = const [];
  final Map<String, ProviderModelSpec> _selectedModels = {};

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
      final profile = ProviderProfile(
        route: route,
        displayName: name.isEmpty ? null : name,
        api: _api.wire,
        baseUrl: baseUrl,
        apiKeyEnv: apiKey.isEmpty ? null : deriveProviderKeyRef(route),
        models: _selectedModels.values.toList(growable: false),
      );
      await ref.read(settingsProvider.notifier).saveCustomProvider(
        profile: profile,
        apiKey: apiKey.isEmpty ? null : apiKey,
      );
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not save provider: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
              child: Row(
                children: [
                  Text('Add Custom Provider', style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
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
                      decoration: const InputDecoration(labelText: 'Protocol'),
                      items: const [
                        DropdownMenuItem(
                          value: ProviderApi.openaiCompletions,
                          child: Text('openai-completions'),
                        ),
                        DropdownMenuItem(
                          value: ProviderApi.openaiResponses,
                          child: Text('openai-responses'),
                        ),
                        DropdownMenuItem(
                          value: ProviderApi.anthropicMessages,
                          child: Text('anthropic-messages'),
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
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: const InputDecoration(
                        labelText: 'API Key (optional)',
                        hintText: 'sk-...',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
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
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '${_selectedModels.length} selected',
                            textAlign: TextAlign.end,
                            style: TextStyle(fontSize: 12.5, color: c.inkSecondary),
                          ),
                        ),
                      ],
                    ),
                    if (_discovered.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 160),
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border, width: 1),
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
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
                                  Text(id, style: FeatherStyle.mono(fontSize: 11.5, color: c.ink)),
                                  const SizedBox(width: 4),
                                  InkWell(
                                    onTap: () => setState(() => _selectedModels.remove(id)),
                                    child: Icon(Icons.close_rounded, size: 14, color: c.inkMuted),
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
                          : const Text('Save Provider'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
