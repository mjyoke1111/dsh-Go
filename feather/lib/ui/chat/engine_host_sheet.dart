import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/runtime_contract.dart';
import '../../runtime/engine_hibernate.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../theme/feather_theme.dart';
import '../widgets/engine_logs_sheet.dart';

/// Opens the quick Host & Local Engine control sheet from the chat app bar pill.
Future<void> showEngineHostSheet(
  BuildContext context, {
  required VoidCallback onOpenSettings,
  required Future<void> Function() onAddHost,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => EngineHostControlSheet(
      onOpenSettings: onOpenSettings,
      onAddHost: onAddHost,
    ),
  );
}

class EngineHostControlSheet extends ConsumerWidget {
  const EngineHostControlSheet({
    super.key,
    required this.onOpenSettings,
    required this.onAddHost,
  });

  final VoidCallback onOpenSettings;
  final Future<void> Function() onAddHost;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final hostsState = ref.watch(hostsProvider);
    final runtime = ref.watch(runtimeStatusProvider);
    final isConnected = ref.watch(connectionProvider.select((conn) => conn.isConnected));
    final hibernated = ref.watch(engineHibernatedProvider);
    final host = hostsState.activeHost;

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
                Text('Host & Engine', style: Theme.of(context).textTheme.titleMedium),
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
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.border, width: 1),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(host.name, style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 2),
                        Text(host.subtitle, style: FeatherStyle.mono(fontSize: 11.5, color: c.inkMuted)),
                        if (host.isLocal &&
                            (runtime.phase == RuntimePhase.downloading ||
                                runtime.phase == RuntimePhase.extracting)) ...[
                          const SizedBox(height: 10),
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
                            const SizedBox(height: 4),
                            Text(runtime.detail!, style: FeatherStyle.mono(fontSize: 11, color: c.inkSecondary)),
                          ],
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (host.isLocal) ...[
                              if (!(runtime.phase.isInstalled || runtime.runtimeVersion != null) &&
                                  !runtime.phase.isBusy)
                                FilledButton(
                                  onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).installAndStart()),
                                  child: const Text('Install (~148 MB)'),
                                ),
                              if (runtime.phase == RuntimePhase.installed ||
                                  (runtime.phase == RuntimePhase.error && runtime.runtimeVersion != null))
                                FilledButton(
                                  onPressed: () {
                                    if (hibernated) {
                                      unawaited(ref.read(engineHibernatedProvider.notifier).wakeIfHibernated());
                                    } else {
                                      unawaited(ref.read(runtimeStatusProvider.notifier).start());
                                    }
                                  },
                                  child: Text(hibernated ? 'Wake' : 'Start'),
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
                                  onPressed: () => unawaited(showEngineLogsSheet(context, ref)),
                                  child: const Text('Logs'),
                                ),
                            ] else ...[
                              FilledButton(
                                onPressed: () => unawaited(ref.read(connectionProvider.notifier).reconnect()),
                                child: Text(isConnected ? 'Reconnect' : 'Connect'),
                              ),
                              if (isConnected)
                                OutlinedButton(
                                  onPressed: () => unawaited(ref.read(connectionProvider.notifier).disconnect()),
                                  child: const Text('Disconnect'),
                                ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text('Switch Host', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.inkMuted)),
                  const SizedBox(height: 8),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.border, width: 1),
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < hostsState.hosts.length; i++) ...[
                          if (i > 0) Divider(color: c.border, height: 1),
                          InkWell(
                            onTap: () {
                              final target = hostsState.hosts[i];
                              unawaited(ref.read(hostsProvider.notifier).selectHost(target.id));
                              ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(target.isLocal);
                              Navigator.of(context).pop();
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                              child: Row(
                                children: [
                                  Icon(
                                    hostsState.hosts[i].id == hostsState.activeHostId
                                        ? Icons.check_circle_rounded
                                        : Icons.circle_outlined,
                                    size: 17,
                                    color: hostsState.hosts[i].id == hostsState.activeHostId ? c.accent : c.border,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      hostsState.hosts[i].name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 14, color: c.ink),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          unawaited(onAddHost());
                        },
                        icon: const Icon(Icons.add_rounded, size: 17),
                        label: const Text('Add Host'),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).pop();
                          onOpenSettings();
                        },
                        child: const Text('Settings'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
