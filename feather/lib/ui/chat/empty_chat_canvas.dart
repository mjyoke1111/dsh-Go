import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/runtime_contract.dart';
import '../../runtime/engine_hibernate.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';
import '../widgets/feather_mark.dart';

/// Calm DeepSeek-inspired empty chat landing canvas showing local engine setup,
/// wake/start recovery, remote reconnect, or API-key hint as appropriate.
class EmptyChatCanvas extends ConsumerWidget {
  const EmptyChatCanvas({
    super.key,
    required this.onViewLogs,
    required this.onConnectRemote,
    required this.onOpenSettings,
  });

  final Future<void> Function() onViewLogs;
  final Future<void> Function() onConnectRemote;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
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
    final showInstallCard = host.isLocal &&
        !hasInstalledFiles &&
        (runtime.phase == RuntimePhase.notInstalled ||
            runtime.phase == RuntimePhase.downloading ||
            runtime.phase == RuntimePhase.extracting ||
            runtime.phase == RuntimePhase.error);
    final isInstalledError = host.isLocal && runtime.phase == RuntimePhase.error && hasInstalledFiles;
    final showStartButton = host.isLocal && (runtime.phase == RuntimePhase.installed || isInstalledError);
    final showStarting = host.isLocal && runtime.phase == RuntimePhase.starting;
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
                  if (showInstallCard) ...[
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
                            'Download the ~148 MB Linux + Node + DSH runtime once to run agents '
                            'directly on this phone, or connect a remote/SSH host.',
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
                              runtime.phase.isBusy ? 'Installing...' : 'Install Local Engine (~148 MB)',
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
                  ] else if (showStartButton) ...[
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
                        Text('Starting local engine...', style: TextStyle(fontSize: 13.5, color: c.inkSecondary)),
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
                  ] else if (showAddKeyHint) ...[
                    const SizedBox(height: 18),
                    TextButton(
                      onPressed: onOpenSettings,
                      child: const Text('Add DeepSeek API key or custom provider in Settings'),
                    ),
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
