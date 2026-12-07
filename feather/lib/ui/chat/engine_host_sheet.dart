import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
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

class EngineHostControlSheet extends ConsumerStatefulWidget {
  const EngineHostControlSheet({
    super.key,
    required this.onOpenSettings,
    required this.onAddHost,
  });

  final VoidCallback onOpenSettings;
  final Future<void> Function() onAddHost;

  @override
  ConsumerState<EngineHostControlSheet> createState() => _EngineHostControlSheetState();
}

class _EngineHostControlSheetState extends ConsumerState<EngineHostControlSheet> {
  bool _pinging = false;

  Future<void> _measureLatency() async {
    if (_pinging) return;
    setState(() => _pinging = true);
    try {
      await ref.read(connectionProvider.notifier).measureLatency();
    } finally {
      if (mounted) setState(() => _pinging = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final hostsState = ref.watch(hostsProvider);
    final runtime = ref.watch(runtimeStatusProvider);
    final (connPhase, isConnected, connError, lastLatencyMs) = ref.watch(
      connectionProvider.select(
        (conn) => (conn.phase, conn.isConnected, conn.errorMessage, conn.lastLatencyMs),
      ),
    );
    final isConnecting = connPhase == ConnectionPhase.connecting;
    final hibernated = ref.watch(engineHibernatedProvider);
    final host = hostsState.activeHost;
    final hasActiveHost = platform.supportsLocalRuntime || !host.isLocal;
    final selectableHosts = platform.supportsLocalRuntime
        ? hostsState.hosts
        : <HostProfile>[
            for (final h in hostsState.hosts)
              if (!h.isLocal) h,
          ];
    final runtimeError = (host.isLocal && platform.supportsLocalRuntime) ? runtime.errorMessage?.trim() : null;
    final activeError = (runtimeError != null && runtimeError.isNotEmpty)
        ? runtimeError
        : (connError?.trim().isNotEmpty == true ? connError!.trim() : null);
    final busyLabel = (host.isLocal && platform.supportsLocalRuntime)
        ? switch (runtime.phase) {
            RuntimePhase.starting => 'Starting...',
            RuntimePhase.stopping => 'Stopping...',
            _ => null,
          }
        : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenHeight = MediaQuery.sizeOf(context).height;
        final maxSheetHeight = constraints.hasBoundedHeight
            ? math.min(constraints.maxHeight, screenHeight * 0.78)
            : screenHeight * 0.78;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: math.max(0.0, maxSheetHeight)),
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
                    'Host & Engine',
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
                        Text(
                          hasActiveHost ? host.displayNameFor(platform) : 'No Host Selected',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          hasActiveHost ? host.subtitleFor(platform) : 'Add a remote or SSH host to connect',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: FeatherStyle.mono(fontSize: 11.5, color: c.inkMuted),
                        ),
                        if (lastLatencyMs != null || isConnected) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (lastLatencyMs != null) _LatencyPill(latencyMs: lastLatencyMs),
                              if (isConnected)
                                _PingActionChip(
                                  pinging: _pinging,
                                  onTap: () => unawaited(_measureLatency()),
                                ),
                            ],
                          ),
                        ],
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
                        if (busyLabel != null) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              SizedBox.square(
                                dimension: 14,
                                child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  busyLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: c.inkSecondary),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (activeError != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: c.danger.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.danger.withValues(alpha: 0.3), width: 1),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(top: 1),
                                  child: Icon(Icons.error_outline_rounded, size: 14, color: c.danger),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    activeError,
                                    style: TextStyle(fontSize: 12, height: 1.35, color: c.danger),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (!hasActiveHost)
                              FilledButton(
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  unawaited(widget.onAddHost());
                                },
                                child: const Text('Add Remote / SSH Host'),
                              )
                            else if (host.isLocal && platform.supportsAndroidLocalRuntime) ...[
                              if (!(runtime.phase.isInstalled || runtime.runtimeVersion != null) &&
                                  !runtime.phase.isBusy)
                                FilledButton(
                                  onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).installAndStart()),
                                  child: Text('Install (${FeatherRuntimeRelease.approxInstallLabel})'),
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
                            ] else if (host.isLocal && platform.supportsDesktopLocalEngine) ...[
                              if (runtime.phase != RuntimePhase.running && !runtime.phase.isBusy)
                                FilledButton(
                                  onPressed: () {
                                    if (hibernated && runtime.phase == RuntimePhase.installed) {
                                      unawaited(ref.read(engineHibernatedProvider.notifier).wakeIfHibernated());
                                    } else {
                                      unawaited(ref.read(runtimeStatusProvider.notifier).start());
                                    }
                                  },
                                  child: Text(
                                    hibernated && runtime.phase == RuntimePhase.installed
                                        ? 'Wake Local dsh'
                                        : 'Start Local dsh',
                                  ),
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
                                onPressed: isConnecting
                                    ? null
                                    : () => unawaited(ref.read(connectionProvider.notifier).reconnect()),
                                child: Text(
                                  isConnecting
                                      ? 'Connecting...'
                                      : (isConnected ? 'Reconnect' : 'Connect'),
                                ),
                              ),
                              if (isConnecting)
                                OutlinedButton(
                                  onPressed: () => unawaited(ref.read(connectionProvider.notifier).disconnect()),
                                  child: const Text('Cancel'),
                                )
                              else if (isConnected)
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
                    child: selectableHosts.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                              'No remote hosts saved yet.',
                              style: TextStyle(fontSize: 13, color: c.inkMuted),
                            ),
                          )
                        : Column(
                            children: [
                              for (var i = 0; i < selectableHosts.length; i++) ...[
                                if (i > 0) Divider(color: c.border, height: 1),
                                InkWell(
                                  onTap: () {
                                    final target = selectableHosts[i];
                                    unawaited(ref.read(hostsProvider.notifier).selectHost(target.id));
                                    ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(target.isLocal);
                                    Navigator.of(context).pop();
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                                    child: Row(
                                      children: [
                                        Icon(
                                          selectableHosts[i].id == hostsState.activeHostId
                                              ? Icons.check_circle_rounded
                                              : Icons.circle_outlined,
                                          size: 17,
                                          color: selectableHosts[i].id == hostsState.activeHostId
                                              ? c.accent
                                              : c.inkMuted,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            selectableHosts[i].displayNameFor(platform),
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
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      TextButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          unawaited(widget.onAddHost());
                        },
                        icon: const Icon(Icons.add_rounded, size: 17),
                        label: const Text('Add Host'),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onOpenSettings();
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
      },
    );
  }
}

class _LatencyPill extends StatelessWidget {
  const _LatencyPill({required this.latencyMs});

  final int latencyMs;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final color = latencyMs <= 100
        ? c.success
        : latencyMs <= 300
            ? c.warning
            : c.danger;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            '$latencyMs ms',
            style: FeatherStyle.mono(
              fontSize: 11.5,
              height: 1.2,
              fontWeight: FontWeight.w600,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _PingActionChip extends StatelessWidget {
  const _PingActionChip({
    required this.pinging,
    required this.onTap,
  });

  final bool pinging;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Tooltip(
      message: 'Ping',
      child: Semantics(
        button: true,
        enabled: !pinging,
        label: 'Ping',
        child: InkWell(
          onTap: pinging ? null : onTap,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: c.bg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: c.border, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (pinging)
                  SizedBox.square(
                    dimension: 11,
                    child: CircularProgressIndicator(strokeWidth: 1.5, color: c.accent),
                  )
                else
                  Icon(Icons.refresh_rounded, size: 13, color: c.inkSecondary),
                const SizedBox(width: 4),
                Text(
                  'Ping',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                    color: c.inkSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
