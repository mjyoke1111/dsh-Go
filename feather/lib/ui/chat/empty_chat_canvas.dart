import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../core/runtime_contract.dart';
import '../../runtime/engine_hibernate.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/settings_state.dart';
import '../../state/templates_state.dart';
import '../../theme/feather_theme.dart';
import '../widgets/feather_mark.dart';

/// Ephemeral signal used by [EmptyChatCanvas] starter chips to insert a prompt
/// template directly into [ComposerBar] without coupling intermediate widgets.
@immutable
class ComposerPromptInsertion {
  const ComposerPromptInsertion({this.nonce = 0, this.text = ''});

  final int nonce;
  final String text;
}

class ComposerPromptInsertionController extends Notifier<ComposerPromptInsertion> {
  @override
  ComposerPromptInsertion build() => const ComposerPromptInsertion();

  void insert(String prompt) {
    if (prompt.trim().isEmpty) return;
    state = ComposerPromptInsertion(nonce: state.nonce + 1, text: prompt);
  }
}

final composerPromptInsertionProvider =
    NotifierProvider<ComposerPromptInsertionController, ComposerPromptInsertion>(
      ComposerPromptInsertionController.new,
    );

/// Calm DeepSeek-inspired empty chat landing canvas showing local engine setup,
/// wake/start recovery, remote reconnect, starter prompt chips, or API-key hint.
class EmptyChatCanvas extends ConsumerWidget {
  const EmptyChatCanvas({
    super.key,
    required this.onViewLogs,
    required this.onConnectRemote,
    required this.onOpenSettings,
    this.onSelectPrompt,
  });

  final Future<void> Function() onViewLogs;
  final Future<void> Function() onConnectRemote;
  final VoidCallback onOpenSettings;
  final ValueChanged<String>? onSelectPrompt;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final host = ref.watch(hostsProvider.select((s) => s.activeHost));
    final runtime = ref.watch(runtimeStatusProvider);
    final (connPhase, isConnected) = ref.watch(
      connectionProvider.select((conn) => (conn.phase, conn.isConnected)),
    );
    final hibernated = ref.watch(engineHibernatedProvider);
    final (deepseekKeyConfigured, hasCustomProviders) = ref.watch(
      settingsProvider.select((s) => (s.deepseekKeyConfigured, s.customProviders.isNotEmpty)),
    );

    final hasInstalledFiles = runtime.phase.isInstalled || runtime.runtimeVersion != null;
    final showAndroidInstallCard = platform.supportsAndroidLocalRuntime &&
        host.isLocal &&
        !hasInstalledFiles &&
        (runtime.phase == RuntimePhase.notInstalled ||
            runtime.phase == RuntimePhase.downloading ||
            runtime.phase == RuntimePhase.extracting ||
            runtime.phase == RuntimePhase.error);
    final isInstalledError = host.isLocal && runtime.phase == RuntimePhase.error && hasInstalledFiles;
    final showDesktopLocalCard = platform.supportsDesktopLocalEngine &&
        host.isLocal &&
        !isConnected &&
        runtime.phase != RuntimePhase.starting &&
        runtime.phase != RuntimePhase.running;
    final showRemoteOnboardingCard = !platform.supportsLocalRuntime && host.isLocal && !isConnected;
    final showAndroidStartButton = platform.supportsAndroidLocalRuntime &&
        host.isLocal &&
        (runtime.phase == RuntimePhase.installed || isInstalledError);
    final showStarting = platform.supportsLocalRuntime && host.isLocal && runtime.phase == RuntimePhase.starting;
    final showRemoteReconnect = !host.isLocal && !isConnected;
    final showAddKeyHint = isConnected && !deepseekKeyConfigured && !hasCustomProviders;

    void onInstallLocal() => unawaited(ref.read(runtimeStatusProvider.notifier).installAndStart());
    void onStartLocal() {
      if (hibernated && runtime.phase == RuntimePhase.installed) {
        unawaited(ref.read(engineHibernatedProvider.notifier).wakeIfHibernated());
      } else {
        unawaited(ref.read(runtimeStatusProvider.notifier).start());
      }
    }
    void onReconnect() => unawaited(ref.read(connectionProvider.notifier).reconnect());

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: (constraints.maxHeight - 48).clamp(0, double.infinity)),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const FeatherMark(size: 42),
                  const SizedBox(height: 16),
                  Text(
                    "Hi, I'm DSH Feather.",
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Inspired by DeepSeek Harness',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13.5, color: c.inkMuted),
                  ),
                  if (showAndroidInstallCard) ...[
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: c.border, width: 1),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Local Engine (Optional)',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Download the ${FeatherRuntimeRelease.approxInstallLabel} Linux + Node + DSH '
                            'runtime once (${FeatherRuntimeRelease.approxEngineDeltaLabel} future '
                            'engine updates) to run agents directly on this phone, or connect a '
                            'remote/SSH host.',
                            style: TextStyle(fontSize: 13, height: 1.5, color: c.inkSecondary),
                          ),
                          if (runtime.phase == RuntimePhase.downloading ||
                              runtime.phase == RuntimePhase.extracting) ...[
                            const SizedBox(height: 14),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: runtime.progress > 0 ? runtime.progress : null,
                                minHeight: 5,
                                backgroundColor: c.surfaceRaised,
                                color: c.accent,
                              ),
                            ),
                            if (runtime.detail != null && runtime.detail!.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                runtime.detail!,
                                style: FeatherStyle.mono(fontSize: 11.5, color: c.inkSecondary),
                              ),
                            ],
                          ],
                          if (runtime.phase == RuntimePhase.error &&
                              runtime.errorMessage != null &&
                              runtime.errorMessage!.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              runtime.errorMessage!,
                              style: TextStyle(fontSize: 12.5, color: c.danger),
                            ),
                          ],
                          const SizedBox(height: 14),
                          FilledButton(
                            onPressed: runtime.phase.isBusy ? null : onInstallLocal,
                            child: Text(
                              runtime.phase.isBusy
                                  ? 'Installing...'
                                  : 'Install Local Engine (${FeatherRuntimeRelease.approxInstallLabel})',
                            ),
                          ),
                          const SizedBox(height: 4),
                          TextButton(
                            onPressed: () => unawaited(onConnectRemote()),
                            child: const Text('Connect Remote / SSH Host'),
                          ),
                        ],
                      ),
                    ),
                  ] else if (showDesktopLocalCard) ...[
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: c.border, width: 1),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Local DSH Engine',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Start your local dsh engine directly on this computer, or connect a '
                            'remote/SSH host.',
                            style: TextStyle(fontSize: 13, height: 1.5, color: c.inkSecondary),
                          ),
                          if (runtime.phase == RuntimePhase.error &&
                              runtime.errorMessage != null &&
                              runtime.errorMessage!.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              runtime.errorMessage!,
                              style: TextStyle(fontSize: 12.5, color: c.danger),
                            ),
                          ],
                          const SizedBox(height: 14),
                          FilledButton(
                            onPressed: runtime.phase.isBusy ? null : onStartLocal,
                            child: Text(
                              runtime.phase.isBusy
                                  ? 'Starting...'
                                  : (hibernated && runtime.phase == RuntimePhase.installed
                                      ? 'Wake Local dsh'
                                      : 'Start Local dsh'),
                            ),
                          ),
                          const SizedBox(height: 4),
                          TextButton(
                            onPressed: () => unawaited(onConnectRemote()),
                            child: const Text('Connect Remote / SSH Host'),
                          ),
                          if (runtime.phase == RuntimePhase.error)
                            TextButton(
                              onPressed: () => unawaited(onViewLogs()),
                              child: const Text('View Logs'),
                            ),
                        ],
                      ),
                    ),
                  ] else if (showRemoteOnboardingCard) ...[
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: c.border, width: 1),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Connect a Remote or SSH Host',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Connect DSH Feather to a DSH host over HTTPS or SSH tunnel to start '
                            'chatting from this device.',
                            style: TextStyle(fontSize: 13, height: 1.5, color: c.inkSecondary),
                          ),
                          const SizedBox(height: 14),
                          FilledButton(
                            onPressed: () => unawaited(onConnectRemote()),
                            child: const Text('Connect Remote / SSH Host'),
                          ),
                        ],
                      ),
                    ),
                  ] else if (showAndroidStartButton) ...[
                    const SizedBox(height: 22),
                    FilledButton(
                      onPressed: onStartLocal,
                      child: Text(hibernated && !isInstalledError ? 'Wake Local Engine' : 'Start Local Engine'),
                    ),
                    if (isInstalledError) ...[
                      if (runtime.errorMessage != null && runtime.errorMessage!.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          runtime.errorMessage!,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: c.danger),
                        ),
                      ],
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: () => unawaited(onViewLogs()),
                        child: const Text('View Logs'),
                      ),
                    ],
                  ] else if (showStarting) ...[
                    const SizedBox(height: 22),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          platform.supportsDesktopLocalEngine
                              ? 'Starting local dsh...'
                              : 'Starting local engine...',
                          style: TextStyle(fontSize: 13.5, color: c.inkSecondary),
                        ),
                      ],
                    ),
                  ] else if (showRemoteReconnect) ...[
                    const SizedBox(height: 22),
                    FilledButton(
                      onPressed: connPhase == ConnectionPhase.connecting ? null : onReconnect,
                      child: Text(
                        connPhase == ConnectionPhase.connecting ? 'Connecting...' : 'Connect to ${host.name}',
                      ),
                    ),
                  ] else ...[
                    if (isConnected) ...[
                      const SizedBox(height: 22),
                      _StarterPromptChips(onSelectPrompt: onSelectPrompt),
                    ],
                    if (showAddKeyHint) ...[
                      const SizedBox(height: 14),
                      TextButton(
                        onPressed: onOpenSettings,
                        child: const Text('Add DeepSeek API key or custom provider in Settings'),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StarterPromptChips extends ConsumerWidget {
  const _StarterPromptChips({this.onSelectPrompt});

  final ValueChanged<String>? onSelectPrompt;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final templates = ref.watch(templatesProvider);
    if (templates.isEmpty) return const SizedBox.shrink();

    final visible = templates.take(8);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        for (final template in visible)
          Material(
            color: c.surface,
            borderRadius: BorderRadius.circular(18),
            child: InkWell(
              onTap: () {
                if (onSelectPrompt != null) {
                  onSelectPrompt!(template.prompt);
                } else {
                  ref.read(composerPromptInsertionProvider.notifier).insert(template.prompt);
                }
              },
              borderRadius: BorderRadius.circular(18),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: c.border, width: 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      template.builtIn ? Icons.auto_awesome_outlined : Icons.bookmark_outline_rounded,
                      size: 13.5,
                      color: c.accent,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        template.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: c.ink),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Opens the prompt template picker and custom template editor bottom sheet.
///
/// When [onInsert] is supplied (e.g. from `/templates` in [ComposerBar]),
/// tapping a template inserts its prompt directly into the composer. When
/// omitted (e.g. from [DiagnosticsPage]), tapping copies the prompt to the
/// clipboard.
Future<void> showPromptTemplatesSheet(
  BuildContext context, {
  ValueChanged<String>? onInsert,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => PromptTemplatesSheet(onInsert: onInsert),
  );
}

class PromptTemplatesSheet extends ConsumerStatefulWidget {
  const PromptTemplatesSheet({super.key, this.onInsert});

  final ValueChanged<String>? onInsert;

  @override
  ConsumerState<PromptTemplatesSheet> createState() => _PromptTemplatesSheetState();
}

class _PromptTemplatesSheetState extends ConsumerState<PromptTemplatesSheet> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _promptController = TextEditingController();

  bool _creating = false;
  bool _saving = false;
  String? _validationError;

  @override
  void dispose() {
    _titleController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _saveTemplate() async {
    if (_saving) return;
    final title = _titleController.text.trim();
    final prompt = _promptController.text.trim();
    if (title.isEmpty || prompt.isEmpty) {
      setState(() => _validationError = 'Enter both a title and prompt text.');
      return;
    }
    setState(() {
      _saving = true;
      _validationError = null;
    });
    try {
      await ref.read(templatesProvider.notifier).addTemplate(title, prompt);
      if (!mounted) return;
      _titleController.clear();
      _promptController.clear();
      setState(() => _creating = false);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _selectTemplate(PromptTemplate template) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }
    if (widget.onInsert != null) {
      widget.onInsert!(template.prompt);
      return;
    }
    unawaited(Clipboard.setData(ClipboardData(text: template.prompt)));
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Copied "${template.title}"')));
  }

  Future<void> _confirmDeleteTemplate(PromptTemplate template) async {
    final c = context.featherColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Delete template'),
        content: Text('Delete "${template.title}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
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
    if (confirmed != true || !mounted) return;
    await ref.read(templatesProvider.notifier).removeTemplate(template.id);
  }

  Future<void> _confirmResetDefaults() async {
    final c = context.featherColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Reset prompt templates'),
        content: const Text('Remove all custom templates and restore the built-in defaults?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(templatesProvider.notifier).resetDefaults();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final templates = ref.watch(templatesProvider);
    final hasCustom = templates.any((t) => !t.builtIn);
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
        final preferredMax = math.min(usableHeight * 0.88, screenHeight * 0.82);
        final sheetMaxHeight = math.min(
          usableHeight,
          math.max(math.min(140.0, usableHeight), preferredMax),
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
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Prompt Templates',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      setState(() {
                        _creating = !_creating;
                        _validationError = null;
                      });
                    },
                    icon: Icon(_creating ? Icons.close_rounded : Icons.add_rounded, size: 16),
                    label: Text(_creating ? 'Cancel' : 'New'),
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_creating) ...[
                      Container(
                        color: c.surface,
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: _titleController,
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                hintText: 'Template title (e.g. PR Summary)',
                                fillColor: c.bg,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _promptController,
                              minLines: 2,
                              maxLines: 4,
                              decoration: InputDecoration(
                                hintText: 'Prompt text...',
                                fillColor: c.bg,
                              ),
                            ),
                            if (_validationError != null) ...[
                              const SizedBox(height: 6),
                              Text(_validationError!, style: TextStyle(fontSize: 12, color: c.danger)),
                            ],
                            const SizedBox(height: 10),
                            Align(
                              alignment: Alignment.centerRight,
                              child: FilledButton(
                                onPressed: _saving ? null : () => unawaited(_saveTemplate()),
                                child: const Text('Save Template'),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Divider(color: c.border, height: 1),
                    ],
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var index = 0; index < templates.length; index++) ...[
                            if (index > 0) Divider(color: c.border, height: 1),
                            InkWell(
                              onTap: () => _selectTemplate(templates[index]),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Icon(
                                        templates[index].builtIn
                                            ? Icons.auto_awesome_outlined
                                            : Icons.bookmark_outline_rounded,
                                        size: 16,
                                        color: c.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  templates[index].title,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.w600,
                                                    color: c.ink,
                                                  ),
                                                ),
                                              ),
                                              if (!templates[index].builtIn) ...[
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: c.accentSoft,
                                                    borderRadius: BorderRadius.circular(5),
                                                    border: Border.all(
                                                      color: c.accent.withValues(alpha: 0.35),
                                                      width: 1,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    'Custom',
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      fontWeight: FontWeight.w600,
                                                      color: c.accent,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            templates[index].prompt.trim(),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 12.5, height: 1.4, color: c.inkSecondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (!templates[index].builtIn)
                                      IconButton(
                                        tooltip: 'Delete template',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => unawaited(_confirmDeleteTemplate(templates[index])),
                                        icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.danger),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (hasCustom) ...[
                      Divider(color: c.border, height: 1),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () => unawaited(_confirmResetDefaults()),
                            style: TextButton.styleFrom(foregroundColor: c.danger),
                            child: const Text('Reset defaults'),
                          ),
                        ),
                      ),
                    ],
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
