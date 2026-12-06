import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/runtime_contract.dart';
import '../../runtime/engine_hibernate.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/hosts_state.dart';
import '../../state/settings_state.dart';
import '../../state/update_checker.dart';
import '../../theme/feather_theme.dart';
import '../widgets/feather_mark.dart';
import 'host_editor_dialog.dart';

/// Single unified Settings page for DSH Feather with 5 flat, crisp sections:
/// API Keys & Providers, Local Engine, Hosts & SSH, Appearance, and About.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final TextEditingController _deepseekKeyController = TextEditingController();
  bool _obscureKey = true;
  bool _savingKey = false;
  bool _checkingUpdates = false;
  FeatherUpdateInfo? _updateInfo;
  String? _updateError;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(settingsProvider.notifier).refreshProviders());
      unawaited(ref.read(runtimeStatusProvider.notifier).refresh());
    });
  }

  @override
  void dispose() {
    _deepseekKeyController.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _saveDeepSeekKey() async {
    final key = _deepseekKeyController.text.trim();
    if (key.isEmpty || _savingKey) return;
    setState(() => _savingKey = true);
    try {
      await ref.read(settingsProvider.notifier).setDeepSeekApiKey(key);
      if (!mounted) return;
      _deepseekKeyController.clear();
      _snack('DeepSeek API key saved.');
    } catch (e) {
      _snack('Failed to save API key: $e');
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
      _snack('DeepSeek API key cleared.');
    } catch (e) {
      _snack('Failed to clear API key: $e');
    } finally {
      if (mounted) setState(() => _savingKey = false);
    }
  }

  Future<void> _openAddProvider() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const _CustomProviderSheet(),
    );
  }

  Future<void> _confirmRemoveProvider(ProviderProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove provider'),
        content: Text('Remove "${profile.label}" (${profile.route})?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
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
      _snack('Removed ${profile.label}.');
    } catch (e) {
      _snack('Could not remove provider: $e');
    }
  }

  Future<void> _showEngineLogs() async {
    String logs;
    try {
      final lines = await ref.read(runtimeStatusProvider.notifier).fetchLogs();
      logs = lines.join('\n');
    } catch (e) {
      logs = 'Failed to load logs: $e';
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        final c = sheetContext.featherColors;
        final text = logs.trim().isEmpty ? '(No engine logs yet)' : logs.trim();
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
                child: Row(
                  children: [
                    Text('Local Engine Logs', style: Theme.of(sheetContext).textTheme.titleMedium),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Copy logs',
                      onPressed: () {
                        unawaited(Clipboard.setData(ClipboardData(text: text)));
                        ScaffoldMessenger.of(sheetContext).showSnackBar(
                          const SnackBar(content: Text('Logs copied.')),
                        );
                      },
                      icon: Icon(Icons.copy_rounded, size: 18, color: c.inkSecondary),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                    ),
                  ],
                ),
              ),
              Divider(color: c.border, height: 1),
              Expanded(
                child: Container(
                  color: c.codeBg,
                  padding: const EdgeInsets.all(14),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      text,
                      style: FeatherStyle.mono(fontSize: 11.5, height: 1.45, color: c.ink),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmUninstall() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Uninstall local engine'),
        content: const Text(
          'This removes the ~148 MB Linux, Node.js, and DSH runtime from app storage. '
          'You can download it again anytime.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Uninstall'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(runtimeStatusProvider.notifier).uninstall();
  }

  Future<void> _addOrEditHost([HostProfile? existing]) async {
    final saved = await showHostEditorSheet(context, existing: existing);
    if (saved == null || !mounted) return;
    await ref.read(hostsProvider.notifier).saveHost(saved);
  }

  Future<void> _confirmRemoveHost(HostProfile host) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete host'),
        content: Text('Remove "${host.name}" from saved hosts?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(hostsProvider.notifier).removeHost(host.id);
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdates) return;
    setState(() {
      _checkingUpdates = true;
      _updateError = null;
    });
    try {
      final info = await checkForFeatherUpdates();
      if (!mounted) return;
      setState(() => _updateInfo = info);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updateInfo = null;
        _updateError = 'Update check failed: $e';
      });
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final settings = ref.watch(settingsProvider);
    final runtime = ref.watch(runtimeStatusProvider);
    final hibernated = ref.watch(engineHibernatedProvider);
    final hostsState = ref.watch(hostsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(color: c.border, height: 1),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
        children: [
          // 1. API Keys & Providers
          _SectionHeader(
            title: 'API Keys & Providers',
            trailing: settings.loadingProviders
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
                          Text('DeepSeek API Key', style: Theme.of(context).textTheme.titleSmall),
                          const Spacer(),
                          _StatusTag(
                            label: settings.deepseekKeyConfigured ? 'Configured' : 'Not set',
                            color: settings.deepseekKeyConfigured ? c.success : c.inkMuted,
                          ),
                        ],
                      ),
                      if (settings.deepseekKeyConfigured &&
                          (settings.deepseekKeyPreview?.isNotEmpty ?? false)) ...[
                        const SizedBox(height: 4),
                        Text(
                          settings.deepseekKeyPreview!,
                          style: FeatherStyle.mono(fontSize: 12, color: c.inkSecondary),
                        ),
                      ],
                      const SizedBox(height: 10),
                      TextField(
                        controller: _deepseekKeyController,
                        obscureText: _obscureKey,
                        autocorrect: false,
                        decoration: InputDecoration(
                          hintText: settings.deepseekKeyConfigured ? 'Replace key (sk-...)' : 'sk-...',
                          fillColor: c.bg,
                          suffixIcon: IconButton(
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
                              onPressed: _savingKey ? null : _saveDeepSeekKey,
                              child: const Text('Save Key'),
                            ),
                          ),
                          if (settings.deepseekKeyConfigured) ...[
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
                for (var i = 0; i < settings.customProviders.length; i++) ...[
                  if (i > 0) Divider(color: c.border, height: 1),
                  _ProviderRow(
                    profile: settings.customProviders[i],
                    onDelete: () => _confirmRemoveProvider(settings.customProviders[i]),
                  ),
                ],
                if (settings.customProviders.isNotEmpty) Divider(color: c.border, height: 1),
                InkWell(
                  onTap: _openAddProvider,
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(11)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        Icon(Icons.add_rounded, size: 18, color: c.accent),
                        const SizedBox(width: 8),
                        Text(
                          'Add Custom Provider',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.accent),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (settings.providerError != null && settings.providerError!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(settings.providerError!, style: TextStyle(fontSize: 12.5, color: c.danger)),
          ],
          const SizedBox(height: 24),

          // 2. Local Engine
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
                          Text('On-Device Runtime', style: Theme.of(context).textTheme.titleSmall),
                          const Spacer(),
                          _StatusTag(
                            label: _enginePhaseLabel(runtime.phase, hibernated),
                            color: _enginePhaseColor(c, runtime.phase, hibernated),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (runtime.v8HeapCapMb != null)
                            _MonoMeta('V8 cap: ${runtime.v8HeapCapMb} MB'),
                          if (runtime.launchMethod != null)
                            _MonoMeta('Backend: ${runtime.launchMethod}'),
                          if (runtime.dshVersion != null)
                            _MonoMeta('DSH ${runtime.dshVersion}'),
                        ],
                      ),
                      if (runtime.phase == RuntimePhase.downloading ||
                          runtime.phase == RuntimePhase.extracting) ...[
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
                          if (!(runtime.phase.isInstalled || runtime.runtimeVersion != null) && !runtime.phase.isBusy)
                            FilledButton(
                              onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).installAndStart()),
                              child: const Text('Install Local Engine (~148 MB)'),
                            ),
                          if (runtime.phase == RuntimePhase.installed ||
                              (runtime.phase == RuntimePhase.error && runtime.runtimeVersion != null))
                            FilledButton(
                              onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).start()),
                              child: const Text('Start'),
                            ),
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
                              onPressed: _showEngineLogs,
                              child: const Text('View Logs'),
                            ),
                          if (runtime.phase.isInstalled || runtime.runtimeVersion != null)
                            OutlinedButton(
                              onPressed: runtime.phase.isBusy ? null : _confirmUninstall,
                              style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                              child: const Text('Uninstall (~148 MB)'),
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
                              'Pause local engine after 3 min idle to save battery',
                              style: TextStyle(fontSize: 12.5, color: c.inkSecondary),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Switch(
                        value: settings.autoHibernate,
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
          const SizedBox(height: 24),

          // 3. Hosts & SSH
          const _SectionHeader(title: 'Hosts & SSH'),
          _FlatCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < hostsState.hosts.length; i++) ...[
                  if (i > 0) Divider(color: c.border, height: 1),
                  _HostRow(
                    host: hostsState.hosts[i],
                    active: hostsState.hosts[i].id == hostsState.activeHostId,
                    onSelect: () {
                      final h = hostsState.hosts[i];
                      unawaited(ref.read(hostsProvider.notifier).selectHost(h.id));
                      ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(h.isLocal);
                    },
                    onEdit: hostsState.hosts[i].isLocal ? null : () => _addOrEditHost(hostsState.hosts[i]),
                    onDelete: hostsState.hosts[i].isLocal ? null : () => _confirmRemoveHost(hostsState.hosts[i]),
                  ),
                ],
                Divider(color: c.border, height: 1),
                InkWell(
                  onTap: () => _addOrEditHost(),
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(11)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        Icon(Icons.add_rounded, size: 18, color: c.accent),
                        const SizedBox(width: 8),
                        Text(
                          'Add Remote / SSH Host',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.accent),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // 4. Appearance
          const _SectionHeader(title: 'Appearance'),
          _ThemeSegmentedSelector(
            mode: settings.themeMode,
            onChanged: (mode) => unawaited(ref.read(settingsProvider.notifier).setThemeMode(mode)),
          ),
          const SizedBox(height: 24),

          // 5. About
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
                  onTap: _checkingUpdates ? null : _checkForUpdates,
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
                              if (_checkingUpdates) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'Checking GitHub Releases...',
                                  style: TextStyle(fontSize: 12, color: c.inkMuted),
                                ),
                              ] else if (_updateError != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  _updateError!,
                                  style: TextStyle(fontSize: 12, color: c.danger),
                                ),
                              ] else if (_updateInfo != null && !_updateInfo!.updateAvailable) ...[
                                const SizedBox(height: 2),
                                Text(
                                  "You're on the latest version (v$kFeatherAppVersion)",
                                  style: TextStyle(fontSize: 12, color: c.success),
                                ),
                              ] else if (_updateInfo != null && _updateInfo!.updateAvailable) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'Update available: ${_updateInfo!.latestTag}',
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
                        if (_checkingUpdates)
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
                if (_updateInfo != null && _updateInfo!.updateAvailable)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton(
                        onPressed: () => unawaited(
                          _openUrl(_updateInfo!.apkDownloadUrl ?? _updateInfo!.releaseUrl),
                        ),
                        child: const Text('Download APK'),
                      ),
                    ),
                  ),
                Divider(color: c.border, height: 1),
                _LinkRow(
                  title: 'DSH Feather Repository',
                  subtitle: 'github.com/mjyoke1111/dsh-Go',
                  onTap: () => _openUrl('https://github.com/mjyoke1111/dsh-Go'),
                ),
                Divider(color: c.border, height: 1),
                _LinkRow(
                  title: 'Upstream dsh-Go',
                  subtitle: 'github.com/ccch1mneyyy/dsh-Go',
                  onTap: () => _openUrl('https://github.com/ccch1mneyyy/dsh-Go'),
                ),
                Divider(color: c.border, height: 1),
                _LinkRow(
                  title: 'DeepSeek Harness',
                  subtitle: 'github.com/deepseek-ai/deepseek-harness',
                  onTap: () => _openUrl('https://github.com/deepseek-ai/deepseek-harness'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _enginePhaseLabel(RuntimePhase phase, bool hibernated) {
    if (hibernated && phase == RuntimePhase.installed) return 'Hibernated';
    return switch (phase) {
      RuntimePhase.notInstalled => 'Not installed',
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
          Text(
            title,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.inkSecondary),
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
  const _ProviderRow({required this.profile, required this.onDelete});

  final ProviderProfile profile;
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
                Text(profile.label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink)),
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
            onPressed: onDelete,
            tooltip: 'Remove provider',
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
    required this.active,
    required this.onSelect,
    this.onEdit,
    this.onDelete,
  });

  final HostProfile host;
  final bool active;
  final VoidCallback onSelect;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final icon = switch (host.kind) {
      HostKind.local => Icons.smartphone_rounded,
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
              color: active ? c.accent : c.border,
            ),
            const SizedBox(width: 10),
            Icon(icon, size: 18, color: active ? c.accent : c.inkSecondary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    host.name,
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
                    host.subtitle,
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

class _CustomProviderSheet extends ConsumerStatefulWidget {
  const _CustomProviderSheet();

  @override
  ConsumerState<_CustomProviderSheet> createState() => _CustomProviderSheetState();
}

class _CustomProviderSheetState extends ConsumerState<_CustomProviderSheet> {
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
