import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/feather_platform.dart';
import '../../core/runtime_contract.dart';
import '../../runtime/engine_hibernate.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/haptics.dart';
import '../../state/hosts_state.dart';
import '../../state/settings_state.dart';
import '../../state/update_checker.dart';
import '../../theme/feather_theme.dart';
import '../widgets/engine_logs_sheet.dart';
import '../widgets/feather_mark.dart';
import 'custom_provider_sheet.dart';
import 'diagnostics_page.dart';
import 'host_editor_dialog.dart';

void _showSettingsSnack(BuildContext context, String msg) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

bool _isTrustedGitHubHost(String rawHost) {
  final host = rawHost.toLowerCase();
  return host == 'github.com' ||
      host == 'objects.githubusercontent.com' ||
      host == 'release-assets.githubusercontent.com' ||
      host.endsWith('.github.com') ||
      host.endsWith('.githubusercontent.com');
}

Future<void> _openValidatedUrl(
  BuildContext context,
  String url, {
  bool requireGitHubHost = false,
}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    _showSettingsSnack(context, 'Blocked non-HTTPS or invalid URL.');
    return;
  }
  if (requireGitHubHost && !_isTrustedGitHubHost(uri.host)) {
    _showSettingsSnack(context, 'Blocked untrusted update host.');
    return;
  }
  try {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      _showSettingsSnack(context, 'Could not open link.');
    }
  } on Object {
    if (context.mounted) {
      _showSettingsSnack(context, 'Could not open link.');
    }
  }
}

/// Isolated API Keys & Providers section.
class ApiKeysAndProvidersSection extends ConsumerStatefulWidget {
  const ApiKeysAndProvidersSection({super.key});

  @override
  ConsumerState<ApiKeysAndProvidersSection> createState() => _ApiKeysAndProvidersSectionState();
}

class _ApiKeysAndProvidersSectionState extends ConsumerState<ApiKeysAndProvidersSection> {
  final TextEditingController _deepseekKeyController = TextEditingController();
  bool _obscureKey = true;
  bool _savingKey = false;
  bool _hasKeyInput = false;

  @override
  void initState() {
    super.initState();
    _deepseekKeyController.addListener(_onKeyChanged);
  }

  void _onKeyChanged() {
    final nextHasKey = _deepseekKeyController.text.trim().isNotEmpty;
    if (nextHasKey != _hasKeyInput) {
      setState(() => _hasKeyInput = nextHasKey);
    }
  }

  @override
  void dispose() {
    _deepseekKeyController.removeListener(_onKeyChanged);
    _deepseekKeyController.dispose();
    super.dispose();
  }

  Future<void> _saveDeepSeekKey() async {
    final key = _deepseekKeyController.text.trim();
    if (key.isEmpty || _savingKey) return;
    setState(() => _savingKey = true);
    try {
      await ref.read(settingsProvider.notifier).setDeepSeekApiKey(key);
      if (!mounted) return;
      _deepseekKeyController.clear();
      _showSettingsSnack(context, 'DeepSeek API key saved.');
    } catch (e) {
      if (mounted) _showSettingsSnack(context, 'Failed to save API key: $e');
    } finally {
      if (mounted) setState(() => _savingKey = false);
    }
  }

  Future<void> _clearDeepSeekKey() async {
    if (_savingKey) return;
    setState(() => _savingKey = true);
    try {
      await ref.read(settingsProvider.notifier).clearDeepSeekApiKey();
      if (!mounted) return;
      _showSettingsSnack(context, 'DeepSeek API key cleared.');
    } catch (e) {
      if (mounted) _showSettingsSnack(context, 'Failed to clear API key: $e');
    } finally {
      if (mounted) setState(() => _savingKey = false);
    }
  }

  Future<void> _confirmRemoveProvider(ProviderProfile profile) async {
    final c = context.featherColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove provider'),
        content: Text('Remove "${profile.label}" (${profile.route})?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref.read(settingsProvider.notifier).removeCustomProvider(profile.route);
      if (!mounted) return;
      _showSettingsSnack(context, 'Removed ${profile.label}.');
    } catch (e) {
      if (mounted) _showSettingsSnack(context, 'Could not remove provider: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final (
      deepseekKeyConfigured,
      deepseekKeyPreview,
      customProviders,
      loadingProviders,
      providerError,
    ) = ref.watch(
      settingsProvider.select(
        (s) => (
          s.deepseekKeyConfigured,
          s.deepseekKeyPreview,
          s.customProviders,
          s.loadingProviders,
          s.providerError,
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          title: 'API Keys & Providers',
          trailing: loadingProviders
              ? SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                )
              : null,
        ),
        _FlatCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'DeepSeek API Key',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _StatusTag(
                          label: deepseekKeyConfigured ? 'Configured' : 'Not set',
                          color: deepseekKeyConfigured ? c.success : c.inkMuted,
                        ),
                      ],
                    ),
                    if (deepseekKeyConfigured && (deepseekKeyPreview?.isNotEmpty ?? false)) ...[
                      const SizedBox(height: 4),
                      Text(
                        deepseekKeyPreview!,
                        style: FeatherStyle.mono(fontSize: 12, color: c.inkSecondary),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextField(
                      controller: _deepseekKeyController,
                      obscureText: _obscureKey,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: InputDecoration(
                        hintText: deepseekKeyConfigured ? 'Replace key (sk-...)' : 'sk-...',
                        fillColor: c.bg,
                        suffixIcon: IconButton(
                          tooltip: _obscureKey ? 'Show API key' : 'Hide API key',
                          onPressed: () => setState(() => _obscureKey = !_obscureKey),
                          icon: Icon(
                            _obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton(
                            onPressed: (_savingKey || !_hasKeyInput) ? null : _saveDeepSeekKey,
                            child: const Text('Save Key'),
                          ),
                        ),
                        if (deepseekKeyConfigured) ...[
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: _savingKey ? null : _clearDeepSeekKey,
                            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                            child: const Text('Clear'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              Divider(color: c.border, height: 1),
              for (var i = 0; i < customProviders.length; i++) ...[
                if (i > 0) Divider(color: c.border, height: 1),
                _ProviderRow(
                  profile: customProviders[i],
                  onEdit: () => unawaited(showCustomProviderSheet(context, existing: customProviders[i])),
                  onDelete: () => unawaited(_confirmRemoveProvider(customProviders[i])),
                ),
              ],
              if (customProviders.isNotEmpty) Divider(color: c.border, height: 1),
              InkWell(
                onTap: () => unawaited(showCustomProviderSheet(context)),
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(11)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Icon(Icons.add_rounded, size: 18, color: c.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Add Custom Provider',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.accent),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (providerError != null && providerError.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(providerError, style: TextStyle(fontSize: 12.5, color: c.danger)),
        ],
      ],
    );
  }
}

/// Isolated Local Engine section.
class LocalEngineSection extends ConsumerWidget {
  const LocalEngineSection({super.key});

  String _enginePhaseLabel(RuntimePhase phase, bool hibernated, {required bool isDesktop}) {
    if (hibernated && phase == RuntimePhase.installed) return 'Hibernated';
    return switch (phase) {
      RuntimePhase.notInstalled => isDesktop ? 'Not started' : 'Not installed',
      RuntimePhase.downloading => 'Downloading',
      RuntimePhase.extracting => 'Extracting',
      RuntimePhase.installed => 'Stopped',
      RuntimePhase.starting => 'Starting...',
      RuntimePhase.running => 'Running',
      RuntimePhase.stopping => 'Stopping...',
      RuntimePhase.error => 'Error',
    };
  }

  Color _enginePhaseColor(FeatherColors c, RuntimePhase phase, bool hibernated) {
    if (hibernated && phase == RuntimePhase.installed) return c.warning;
    return switch (phase) {
      RuntimePhase.running => c.success,
      RuntimePhase.downloading || RuntimePhase.extracting || RuntimePhase.starting => c.accent,
      RuntimePhase.error => c.danger,
      _ => c.inkMuted,
    };
  }

  Future<void> _confirmUninstall(BuildContext context, WidgetRef ref) async {
    final c = context.featherColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Uninstall local engine'),
        content: Text(
          'This removes the ${FeatherRuntimeRelease.approxInstallLabel} Linux, Node.js, and DSH runtime '
          'from app storage. You can download it again anytime.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Uninstall'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await ref.read(runtimeStatusProvider.notifier).uninstall();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final platform = ref.watch(featherPlatformProvider);
    if (!platform.supportsLocalRuntime) {
      return const SizedBox.shrink();
    }

    final c = context.featherColors;
    final runtime = ref.watch(runtimeStatusProvider);
    final hibernated = ref.watch(engineHibernatedProvider);
    final autoHibernate = ref.watch(settingsProvider.select((s) => s.autoHibernate));
    final isDesktop = platform.supportsDesktopLocalEngine;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeader(title: 'Local Engine'),
        _FlatCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            isDesktop ? 'Local DSH Engine' : 'On-Device Runtime',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _StatusTag(
                          label: _enginePhaseLabel(runtime.phase, hibernated, isDesktop: isDesktop),
                          color: _enginePhaseColor(c, runtime.phase, hibernated),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (runtime.v8HeapCapMb != null) _MonoMeta('V8 cap: ${runtime.v8HeapCapMb} MB'),
                        if (runtime.launchMethod != null) _MonoMeta('Backend: ${runtime.launchMethod}'),
                        if (runtime.dshVersion != null) _MonoMeta('DSH ${runtime.dshVersion}'),
                      ],
                    ),
                    if (!isDesktop &&
                        (runtime.phase == RuntimePhase.downloading ||
                            runtime.phase == RuntimePhase.extracting)) ...[
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: runtime.progress > 0 ? runtime.progress : null,
                          minHeight: 5,
                          backgroundColor: c.surfaceRaised,
                          color: c.accent,
                        ),
                      ),
                      if (runtime.detail != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          runtime.detail!,
                          style: FeatherStyle.mono(fontSize: 11.5, color: c.inkSecondary),
                        ),
                      ],
                    ],
                    if (runtime.errorMessage != null && runtime.errorMessage!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(runtime.errorMessage!, style: TextStyle(fontSize: 12.5, color: c.danger)),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (isDesktop) ...[
                          if ((runtime.phase == RuntimePhase.notInstalled ||
                                  runtime.phase == RuntimePhase.installed ||
                                  runtime.phase == RuntimePhase.error) &&
                              !runtime.phase.isBusy)
                            FilledButton(
                              onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).start()),
                              child: const Text('Start Local dsh'),
                            ),
                        ] else ...[
                          if (!(runtime.phase.isInstalled || runtime.runtimeVersion != null) && !runtime.phase.isBusy)
                            FilledButton(
                              onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).installAndStart()),
                              child: Text('Install Local Engine (${FeatherRuntimeRelease.approxInstallLabel})'),
                            ),
                          if (runtime.phase == RuntimePhase.installed ||
                              (runtime.phase == RuntimePhase.error && runtime.runtimeVersion != null))
                            FilledButton(
                              onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).start()),
                              child: const Text('Start'),
                            ),
                        ],
                        if (runtime.phase == RuntimePhase.running) ...[
                          OutlinedButton(
                            onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).stop()),
                            child: const Text('Stop'),
                          ),
                          OutlinedButton(
                            onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).restart()),
                            child: const Text('Restart'),
                          ),
                        ],
                        if (runtime.phase.isInstalled || runtime.phase == RuntimePhase.error)
                          OutlinedButton(
                            onPressed: () => unawaited(showEngineLogsSheet(context, ref)),
                            child: const Text('View Logs'),
                          ),
                        if (!isDesktop && (runtime.phase.isInstalled || runtime.runtimeVersion != null))
                          OutlinedButton(
                            onPressed: runtime.phase.isBusy ? null : () => unawaited(_confirmUninstall(context, ref)),
                            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                            child: Text('Uninstall (${FeatherRuntimeRelease.approxInstallLabel})'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Divider(color: c.border, height: 1),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Auto-Hibernate', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 2),
                          Text(
                            isDesktop
                                ? 'Pause local engine after 3 min idle to save memory'
                                : 'Pause local engine after 3 min idle to save battery',
                            style: TextStyle(fontSize: 12.5, color: c.inkSecondary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Switch(
                      value: autoHibernate,
                      onChanged: (value) {
                        unawaited(ref.read(settingsProvider.notifier).setAutoHibernate(value));
                        ref.read(engineHibernatedProvider.notifier).setEnabled(value);
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Isolated Hosts & SSH section.
class HostsAndSshSection extends ConsumerWidget {
  const HostsAndSshSection({super.key});

  Future<void> _addOrEditHost(BuildContext context, WidgetRef ref, [HostProfile? existing]) async {
    final saved = await showHostEditorSheet(context, existing: existing);
    if (saved == null || !context.mounted) return;
    try {
      await ref.read(hostsProvider.notifier).saveHost(saved);
    } on Object catch (e) {
      if (context.mounted) {
        _showSettingsSnack(context, 'Could not save host securely: $e');
      }
    }
  }

  Future<void> _confirmRemoveHost(BuildContext context, WidgetRef ref, HostProfile host) async {
    final c = context.featherColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete host'),
        content: Text('Remove "${host.name}" from saved hosts?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await ref.read(hostsProvider.notifier).removeHost(host.id);
    } on Object catch (e) {
      if (context.mounted) {
        _showSettingsSnack(context, 'Could not remove host: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final hostsState = ref.watch(hostsProvider);
    final visibleHosts = platform.supportsLocalRuntime
        ? hostsState.hosts
        : hostsState.hosts.where((h) => !h.isLocal).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeader(title: 'Hosts & SSH'),
        _FlatCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (visibleHosts.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    'No remote or SSH hosts configured yet.',
                    style: TextStyle(fontSize: 13, color: c.inkMuted),
                  ),
                ),
              for (var i = 0; i < visibleHosts.length; i++) ...[
                if (i > 0) Divider(color: c.border, height: 1),
                _HostRow(
                  host: visibleHosts[i],
                  platform: platform,
                  active: visibleHosts[i].id == hostsState.activeHostId,
                  onSelect: () {
                    final h = visibleHosts[i];
                    unawaited(ref.read(hostsProvider.notifier).selectHost(h.id));
                    ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(h.isLocal);
                  },
                  onEdit: visibleHosts[i].isLocal
                      ? null
                      : () => unawaited(_addOrEditHost(context, ref, visibleHosts[i])),
                  onDelete: visibleHosts[i].isLocal
                      ? null
                      : () => unawaited(_confirmRemoveHost(context, ref, visibleHosts[i])),
                ),
              ],
              Divider(color: c.border, height: 1),
              InkWell(
                onTap: () => unawaited(_addOrEditHost(context, ref)),
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(11)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Icon(Icons.add_rounded, size: 18, color: c.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Add Remote / SSH Host',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.accent),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Isolated Appearance & Haptics section.
class AppearanceSection extends ConsumerWidget {
  const AppearanceSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final (themeMode, hapticsEnabled) = ref.watch(
      settingsProvider.select((s) => (s.themeMode, s.hapticsEnabled)),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeader(title: 'Appearance'),
        _ThemeSegmentedSelector(
          mode: themeMode,
          onChanged: (mode) {
            FeatherHaptics.selection(hapticsEnabled);
            unawaited(ref.read(settingsProvider.notifier).setThemeMode(mode));
          },
        ),
        if (!platform.isDesktop) ...[
          const SizedBox(height: 10),
          _FlatCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Haptic Feedback', style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 2),
                        Text(
                          'Subtle tactile feedback on send, DeepThink, and toggles',
                          style: TextStyle(fontSize: 12.5, color: c.inkSecondary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Switch(
                    value: hapticsEnabled,
                    onChanged: (value) {
                      if (value) FeatherHaptics.selection(true);
                      unawaited(ref.read(settingsProvider.notifier).setHapticsEnabled(value));
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Isolated About & Updates section powered by [updateCheckerProvider].
class AboutSection extends ConsumerWidget {
  const AboutSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final updateState = ref.watch(updateCheckerProvider);
    final checking = updateState.checking;
    final info = updateState.info;
    final error = updateState.error;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeader(title: 'About'),
        _FlatCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const FeatherMark(size: 36),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('DSH Feather v$kFeatherAppVersion', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 2),
                          Text(
                            'Inspired by DeepSeek Harness',
                            style: TextStyle(fontSize: 13, color: c.inkSecondary),
                          ),
                        ],
                      ),
                    ),
                    _StatusTag(label: 'AGPL-3.0', color: c.inkSecondary),
                  ],
                ),
              ),
              Divider(color: c.border, height: 1),
              InkWell(
                onTap: checking
                    ? null
                    : () => unawaited(ref.read(updateCheckerProvider.notifier).check(force: true)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Check for Updates',
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink),
                            ),
                            if (checking) ...[
                              const SizedBox(height: 2),
                              Text(
                                'Checking GitHub Releases...',
                                style: TextStyle(fontSize: 12, color: c.inkMuted),
                              ),
                            ] else if (error != null && error.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                error,
                                style: TextStyle(fontSize: 12, color: c.danger),
                              ),
                            ] else if (info != null && !info.updateAvailable) ...[
                              const SizedBox(height: 2),
                              Text(
                                "You're on the latest version (v$kFeatherAppVersion)",
                                style: TextStyle(fontSize: 12, color: c.success),
                              ),
                            ] else if (info != null && info.updateAvailable) ...[
                              const SizedBox(height: 2),
                              Text(
                                'Update available: ${info.latestTag}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: c.accent,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (checking)
                        SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                        )
                      else
                        Icon(Icons.system_update_outlined, size: 18, color: c.inkMuted),
                    ],
                  ),
                ),
              ),
              if (info != null && info.updateAvailable)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton(
                      onPressed: () => unawaited(
                        _openValidatedUrl(
                          context,
                          info.downloadUrl ?? info.apkDownloadUrl ?? info.releaseUrl,
                          requireGitHubHost: true,
                        ),
                      ),
                      child: Text(
                        info.downloadLabel ?? (platform.isAndroid ? 'Download APK' : 'Download Update'),
                      ),
                    ),
                  ),
                ),
              Divider(color: c.border, height: 1),
              InkWell(
                onTap: () => unawaited(
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const DiagnosticsPage()),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Performance & Diagnostics',
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Runtime caches, syntax hit rate & SSH known hosts',
                              style: TextStyle(fontSize: 12, color: c.inkMuted),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 18, color: c.inkMuted),
                    ],
                  ),
                ),
              ),
              Divider(color: c.border, height: 1),
              _LinkRow(
                title: 'Website',
                subtitle: 'mjyoke1111.github.io/dsh-Go',
                onTap: () => unawaited(_openValidatedUrl(context, 'https://mjyoke1111.github.io/dsh-Go/')),
              ),
              Divider(color: c.border, height: 1),
              _LinkRow(
                title: 'DSH Feather Repository',
                subtitle: 'github.com/mjyoke1111/dsh-Go',
                onTap: () => unawaited(_openValidatedUrl(context, 'https://github.com/mjyoke1111/dsh-Go')),
              ),
              Divider(color: c.border, height: 1),
              _LinkRow(
                title: 'Upstream dsh-Go',
                subtitle: 'github.com/ccch1mneyyy/dsh-Go',
                onTap: () => unawaited(_openValidatedUrl(context, 'https://github.com/ccch1mneyyy/dsh-Go')),
              ),
              Divider(color: c.border, height: 1),
              _LinkRow(
                title: 'DeepSeek Harness',
                subtitle: 'github.com/deepseek-ai/deepseek-harness',
                onTap: () => unawaited(_openValidatedUrl(context, 'https://github.com/deepseek-ai/deepseek-harness')),
              ),
              Divider(color: c.border, height: 1),
              InkWell(
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'DSH Feather',
                  applicationVersion: 'v$kFeatherAppVersion',
                  applicationIcon: const Padding(
                    padding: EdgeInsets.only(top: 8, bottom: 4),
                    child: FeatherMark(size: 40),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Open Source Licenses',
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Third-party packages & JetBrains Mono font license',
                              style: TextStyle(fontSize: 12, color: c.inkMuted),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 18, color: c.inkMuted),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 8),
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.inkSecondary),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _FlatCard extends StatelessWidget {
  const _FlatCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border, width: 1),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: child,
      ),
    );
  }
}

class _StatusTag extends StatelessWidget {
  const _StatusTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}

class _MonoMeta extends StatelessWidget {
  const _MonoMeta(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Text(text, style: FeatherStyle.mono(fontSize: 11, height: 1.2, color: c.inkSecondary)),
    );
  }
}

class _ProviderRow extends StatelessWidget {
  const _ProviderRow({
    required this.profile,
    required this.onEdit,
    required this.onDelete,
  });

  final ProviderProfile profile;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final subtitleParts = [
      if (profile.api != null && profile.api!.isNotEmpty) profile.api!,
      '${profile.models.length} ${profile.models.length == 1 ? 'model' : 'models'}',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  profile.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitleParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FeatherStyle.mono(fontSize: 11.5, height: 1.3, color: c.inkMuted),
                ),
                if (profile.baseUrl != null && profile.baseUrl!.isNotEmpty)
                  Text(
                    profile.baseUrl!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.inkSecondary),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: onEdit,
            tooltip: 'Edit provider',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.edit_outlined, size: 18, color: c.inkSecondary),
          ),
          IconButton(
            onPressed: onDelete,
            tooltip: 'Remove provider',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.delete_outline_rounded, size: 19, color: c.inkMuted),
          ),
        ],
      ),
    );
  }
}

class _HostRow extends StatelessWidget {
  const _HostRow({
    required this.host,
    required this.platform,
    required this.active,
    required this.onSelect,
    this.onEdit,
    this.onDelete,
  });

  final HostProfile host;
  final FeatherPlatform platform;
  final bool active;
  final VoidCallback onSelect;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final icon = switch (host.kind) {
      HostKind.local => platform.isDesktop ? Icons.computer_rounded : Icons.smartphone_rounded,
      HostKind.directHttp => Icons.lan_outlined,
      HostKind.sshTunnel => Icons.terminal_rounded,
    };
    return InkWell(
      onTap: onSelect,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
        child: Row(
          children: [
            Icon(
              active ? Icons.check_circle_rounded : Icons.circle_outlined,
              size: 18,
              color: active ? c.accent : c.inkMuted,
            ),
            const SizedBox(width: 10),
            Icon(icon, size: 18, color: active ? c.accent : c.inkSecondary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    host.displayNameFor(platform),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: c.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    host.subtitleFor(platform),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: FeatherStyle.mono(fontSize: 11.5, height: 1.25, color: c.inkMuted),
                  ),
                ],
              ),
            ),
            if (onEdit != null)
              IconButton(
                onPressed: onEdit,
                tooltip: 'Edit host',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.edit_outlined, size: 18, color: c.inkSecondary),
              ),
            if (onDelete != null)
              IconButton(
                onPressed: onDelete,
                tooltip: 'Delete host',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.inkMuted),
              ),
          ],
        ),
      ),
    );
  }
}

class _ThemeSegmentedSelector extends StatelessWidget {
  const _ThemeSegmentedSelector({required this.mode, required this.onChanged});

  final ThemeMode mode;
  final ValueChanged<ThemeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    Widget option(String label, ThemeMode value) {
      final selected = mode == value;
      return Expanded(
        child: InkWell(
          onTap: () => onChanged(value),
          borderRadius: BorderRadius.circular(9),
          child: AnimatedContainer(
            duration: FeatherStyle.animFast,
            curve: FeatherStyle.animCurve,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: selected ? c.bg : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: selected ? c.border : Colors.transparent, width: 1),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? c.ink : c.inkSecondary,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Row(
        children: [
          option('System', ThemeMode.system),
          option('Light', ThemeMode.light),
          option('Dark', ThemeMode.dark),
        ],
      ),
    );
  }
}

class _LinkRow extends StatelessWidget {
  const _LinkRow({required this.title, required this.subtitle, required this.onTap});

  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: FeatherStyle.mono(fontSize: 11.5, color: c.inkMuted)),
                ],
              ),
            ),
            Icon(Icons.open_in_new_rounded, size: 16, color: c.inkMuted),
          ],
        ),
      ),
    );
  }
}
