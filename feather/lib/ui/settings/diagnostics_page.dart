import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../state/crash_log.dart';
import '../../state/diagnostics_state.dart';
import '../../state/ssh_tunnel.dart';
import '../../state/templates_state.dart';
import '../../theme/feather_theme.dart';
import '../chat/empty_chat_canvas.dart' show showPromptTemplatesSheet;
import '../chat/markdown_view.dart' show FeatherSyntaxCache;

/// Live performance, runtime extraction, cache telemetry, SSH TOFU known-hosts,
/// and prompt templates management screen.
class DiagnosticsPage extends ConsumerStatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  ConsumerState<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends ConsumerState<DiagnosticsPage> {
  bool _reportCopied = false;
  Timer? _reportCopyTimer;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(diagnosticsProvider.notifier).refresh());
    });
  }

  @override
  void dispose() {
    _reportCopyTimer?.cancel();
    super.dispose();
  }

  void _copyRedactedReport() {
    final report = ref.read(diagnosticsProvider.notifier).formatRedactedReport();
    unawaited(Clipboard.setData(ClipboardData(text: report)));
    setState(() => _reportCopied = true);
    _reportCopyTimer?.cancel();
    _reportCopyTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _reportCopied = false);
    });
  }

  Future<void> _confirmClearAllKnownHosts() async {
    final c = context.featherColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear all SSH host keys'),
        content: const Text(
          'Remove all pinned SSH host fingerprints? Hosts will be re-verified on your next connection.',
        ),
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
            child: const Text('Clear All'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(diagnosticsProvider.notifier).clearAllKnownHosts();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final diag = ref.watch(diagnosticsProvider);
    final templates = ref.watch(templatesProvider);
    final totalSyntaxLookups = diag.syntaxCacheHits + diag.syntaxCacheMisses;
    final hitRatePercent = totalSyntaxLookups == 0 ? 0 : (diag.syntaxCacheHitRate * 100).round();
    final hitRateText = '$hitRatePercent% (${diag.syntaxCacheHits}/$totalSyntaxLookups)';
    final customTemplateCount = templates.where((t) => !t.builtIn).length;
    final connectionRttLabel =
        diag.connectionLatencyMs != null ? '${diag.connectionLatencyMs} ms' : '—';
    final frameP95Label =
        diag.frameP95Ms != null ? '${diag.frameP95Ms!.toStringAsFixed(1)} ms' : '—';
    final imageCacheSummary =
        '${formatDiagnosticsBytes(diag.imageCacheBytes)} · '
        '${diag.imageCacheCount} ${diag.imageCacheCount == 1 ? 'image' : 'images'}';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Performance & Diagnostics'),
        actions: [
          IconButton(
            tooltip: 'Refresh diagnostics',
            onPressed: diag.loading
                ? null
                : () => unawaited(ref.read(diagnosticsProvider.notifier).refresh()),
            icon: diag.loading
                ? SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                  )
                : Icon(Icons.refresh_rounded, size: 20, color: c.inkSecondary),
          ),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(color: c.border, height: 1),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (diag.lastActionMessage != null && diag.lastActionMessage!.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                      decoration: BoxDecoration(
                        color: c.accentSoft,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.accent.withValues(alpha: 0.35), width: 1),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline_rounded, size: 16, color: c.accent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              diag.lastActionMessage!,
                              style: TextStyle(fontSize: 12.5, color: c.ink),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Dismiss message',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            padding: EdgeInsets.zero,
                            onPressed: () => ref.read(diagnosticsProvider.notifier).clearActionMessage(),
                            icon: Icon(Icons.close_rounded, size: 16, color: c.inkSecondary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  if (platform.supportsAndroidLocalRuntime)
                    _AndroidRuntimeDiagnosticsCard(
                      diag: diag,
                      connectionRttLabel: connectionRttLabel,
                      onPurgeCompileCache: diag.loading
                          ? null
                          : () => unawaited(ref.read(diagnosticsProvider.notifier).purgeCompileCache()),
                    )
                  else if (platform.supportsDesktopLocalEngine)
                    _DesktopRuntimeDiagnosticsCard(
                      platform: platform,
                      diag: diag,
                      connectionRttLabel: connectionRttLabel,
                      onPurgeCompileCache: diag.loading
                          ? null
                          : () => unawaited(ref.read(diagnosticsProvider.notifier).purgeCompileCache()),
                    )
                  else
                    _IosPlatformDiagnosticsCard(
                      platform: platform,
                      diag: diag,
                      connectionRttLabel: connectionRttLabel,
                    ),

                  const SizedBox(height: 24),

                  const _DiagSectionHeader(title: 'Memory & Rendering Caches'),
                  _DiagFlatCard(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _MetricRow(
                            label: 'Frame p95',
                            value: frameP95Label,
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: 'Jank Frames',
                            value: '${diag.jankFrameCount}',
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: 'Image Cache',
                            value: imageCacheSummary,
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: 'LRU Transcripts Cached',
                            value: '${diag.memoryTranscriptCount}',
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: 'Syntax Cache Entries',
                            value: '${diag.syntaxCacheEntries} / ${FeatherSyntaxCache.capacity}',
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: 'Syntax Cache Hit Rate',
                            value: hitRateText,
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: 'Saved Drafts',
                            value: '${diag.draftCount}',
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () =>
                                    unawaited(ref.read(diagnosticsProvider.notifier).purgeInMemoryCaches()),
                                icon: Icon(Icons.delete_sweep_outlined, size: 17, color: c.inkSecondary),
                                label: const Text('Clear Memory Caches'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _copyRedactedReport,
                                icon: Icon(
                                  _reportCopied ? Icons.check_rounded : Icons.copy_rounded,
                                  size: 16,
                                  color: _reportCopied ? c.success : c.inkSecondary,
                                ),
                                label: Text(
                                  _reportCopied ? 'Copied Report' : 'Copy Redacted Report',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: _reportCopied ? TextStyle(color: c.success) : null,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 24),

                  _DiagSectionHeader(
                    title: 'SSH Known-Hosts (TOFU Fingerprints)',
                    trailing: diag.knownSshHosts.isEmpty
                        ? null
                        : TextButton(
                            onPressed: () => unawaited(_confirmClearAllKnownHosts()),
                            style: TextButton.styleFrom(
                              foregroundColor: c.danger,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Clear All'),
                          ),
                  ),
                  _DiagFlatCard(
                    child: diag.knownSshHosts.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(
                              'No pinned SSH host fingerprints yet. Connecting via SSH tunnel pins the host key automatically (TOFU).',
                              style: TextStyle(fontSize: 13, height: 1.45, color: c.inkMuted),
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < diag.knownSshHosts.length; i++) ...[
                                if (i > 0) Divider(color: c.border, height: 1),
                                _KnownSshHostRow(
                                  host: diag.knownSshHosts[i],
                                  onRemove: () => unawaited(
                                    ref
                                        .read(diagnosticsProvider.notifier)
                                        .removeKnownHost(diag.knownSshHosts[i].hostPort),
                                  ),
                                ),
                              ],
                            ],
                          ),
                  ),

                  const SizedBox(height: 24),

                  _DiagSectionHeader(
                    title: diag.crashCount > 0 ? 'Recent Errors (${diag.crashCount})' : 'Recent Errors',
                    trailing: diag.recentErrors.isEmpty
                        ? null
                        : TextButton(
                            onPressed: () => ref.read(diagnosticsProvider.notifier).clearCrashLog(),
                            style: TextButton.styleFrom(
                              foregroundColor: c.danger,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Clear'),
                          ),
                  ),
                  _DiagFlatCard(
                    child: diag.recentErrors.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(
                              'No recent errors recorded.',
                              style: TextStyle(fontSize: 13, height: 1.45, color: c.inkMuted),
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < diag.recentErrors.length; i++) ...[
                                if (i > 0) Divider(color: c.border, height: 1),
                                _CrashErrorRow(entry: diag.recentErrors[i]),
                              ],
                            ],
                          ),
                  ),

                  const SizedBox(height: 24),

                  const _DiagSectionHeader(title: 'Prompt Templates'),
                  _DiagFlatCard(
                    child: InkWell(
                      onTap: () => unawaited(showPromptTemplatesSheet(context)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Row(
                          children: [
                            Icon(Icons.auto_fix_high_outlined, size: 18, color: c.accent),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Manage Prompt Templates',
                                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${templates.length} templates · $customTemplateCount custom',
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

class _AndroidRuntimeDiagnosticsCard extends StatelessWidget {
  const _AndroidRuntimeDiagnosticsCard({
    required this.diag,
    required this.connectionRttLabel,
    required this.onPurgeCompileCache,
  });

  final FeatherDiagnosticsState diag;
  final String connectionRttLabel;
  final VoidCallback? onPurgeCompileCache;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final native = diag.native;
    final nativeActive = native?.nativeExtractorAvailable == true;
    final compileCacheFiles = native?.compileCacheFiles ?? 0;
    final compileCacheSummary =
        '${formatDiagnosticsBytes(native?.compileCacheBytes ?? 0)} · '
        '$compileCacheFiles ${compileCacheFiles == 1 ? 'file' : 'files'}';
    final runtimeSchemaLabel = native == null
        ? '—'
        : native.runtimeSchemaVersion >= 2
            ? 'Schema ${native.runtimeSchemaVersion} · Layered'
            : 'Schema ${native.runtimeSchemaVersion}';
    final extractMiBPerSec = native?.lastExtractMiBPerSec;
    final extractThroughputLabel =
        extractMiBPerSec != null ? '${extractMiBPerSec.toStringAsFixed(1)} MiB/s' : '—';
    final extractDetailsLabel =
        native != null && (native.lastExtractEntries > 0 || native.lastExtractMs > 0)
            ? '${native.lastExtractEntries} entries · ${native.lastExtractMs} ms'
            : null;
    final nativeLoadError = native?.nativeLoadError?.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _DiagSectionHeader(title: 'Runtime & Extraction'),
        _DiagFlatCard(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Native Zstd Extractor',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _DiagStatusPill(
                      label: nativeActive ? 'Active' : 'Fallback',
                      color: nativeActive ? c.success : c.inkMuted,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _MetricRow(
                  label: 'Launch Method',
                  value: native?.launchMethod ?? '—',
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Runtime Version',
                  value: native?.runtimeVersion ?? 'Not installed',
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Runtime Schema',
                  value: runtimeSchemaLabel,
                ),
                if (native != null && (native.runtimeSchemaVersion >= 2 || native.baseLayerCached)) ...[
                  const SizedBox(height: 6),
                  _MetricRow(
                    label: 'Base Layer',
                    value: native.baseLayerCached ? 'Base layer cached' : 'Not cached',
                  ),
                ],
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Extractor Throughput',
                  value: extractThroughputLabel,
                ),
                if (extractDetailsLabel != null) ...[
                  const SizedBox(height: 6),
                  _MetricRow(
                    label: 'Last Extraction',
                    value: extractDetailsLabel,
                  ),
                ],
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Connection RTT',
                  value: connectionRttLabel,
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Native Crypto',
                  value: diag.cryptoAcceleration,
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'V8 Heap Cap',
                  value: native?.v8HeapCapMb != null ? '${native!.v8HeapCapMb} MB' : '—',
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Rootfs Disk Size',
                  value: formatDiagnosticsBytes(native?.rootfsBytes ?? 0),
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Node 24 Compile Cache',
                  value: compileCacheSummary,
                ),
                if (nativeLoadError != null && nativeLoadError.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: c.danger.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.danger.withValues(alpha: 0.35), width: 1),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(Icons.warning_amber_rounded, size: 15, color: c.danger),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            FeatherCrashLog.redact(nativeLoadError),
                            style: TextStyle(fontSize: 12, height: 1.35, color: c.danger),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: onPurgeCompileCache,
                    icon: Icon(Icons.cleaning_services_outlined, size: 16, color: c.inkSecondary),
                    label: const Text('Purge Compile Cache'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DesktopRuntimeDiagnosticsCard extends StatelessWidget {
  const _DesktopRuntimeDiagnosticsCard({
    required this.platform,
    required this.diag,
    required this.connectionRttLabel,
    required this.onPurgeCompileCache,
  });

  final FeatherPlatform platform;
  final FeatherDiagnosticsState diag;
  final String connectionRttLabel;
  final VoidCallback? onPurgeCompileCache;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final native = diag.native;
    final platformName = diag.platformName ?? native?.platformName ?? platform.platformName;
    final binaryPath = diag.binaryPath ?? native?.binaryPath;
    final binaryDetected = binaryPath != null && binaryPath.isNotEmpty;
    final processPid = diag.processPid ?? native?.processPid;
    final compileCacheFiles = native?.compileCacheFiles ?? 0;
    final compileCacheSummary =
        '${formatDiagnosticsBytes(native?.compileCacheBytes ?? 0)} · '
        '$compileCacheFiles ${compileCacheFiles == 1 ? 'file' : 'files'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _DiagSectionHeader(title: 'Local Host Engine'),
        _DiagFlatCard(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Desktop DSH Process',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _DiagStatusPill(
                      label: binaryDetected ? 'Detected' : 'Not found',
                      color: binaryDetected ? c.success : c.inkMuted,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _MetricRow(
                  label: 'Platform',
                  value: platformName,
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Native Crypto',
                  value: diag.cryptoAcceleration,
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Binary Path',
                  value: binaryDetected ? binaryPath : 'Not found',
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Process PID',
                  value: processPid != null ? '$processPid' : 'Not running',
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Launch Method',
                  value: native?.launchMethod ?? 'desktop_process',
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'DSH Version',
                  value: native?.runtimeVersion ?? '—',
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Connection RTT',
                  value: connectionRttLabel,
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Node Compile Cache',
                  value: compileCacheSummary,
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: onPurgeCompileCache,
                    icon: Icon(Icons.cleaning_services_outlined, size: 16, color: c.inkSecondary),
                    label: const Text('Purge Compile Cache'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _IosPlatformDiagnosticsCard extends StatelessWidget {
  const _IosPlatformDiagnosticsCard({
    required this.platform,
    required this.diag,
    required this.connectionRttLabel,
  });

  final FeatherPlatform platform;
  final FeatherDiagnosticsState diag;
  final String connectionRttLabel;

  @override
  Widget build(BuildContext context) {
    final platformName = diag.platformName ?? platform.platformName;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _DiagSectionHeader(title: 'Platform & Crypto'),
        _DiagFlatCard(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _MetricRow(
                  label: 'Platform',
                  value: platformName,
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Native Crypto',
                  value: diag.cryptoAcceleration,
                ),
                const SizedBox(height: 6),
                _MetricRow(
                  label: 'Connection RTT',
                  value: connectionRttLabel,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DiagSectionHeader extends StatelessWidget {
  const _DiagSectionHeader({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.inkSecondary),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _DiagFlatCard extends StatelessWidget {
  const _DiagFlatCard({required this.child});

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

class _DiagStatusPill extends StatelessWidget {
  const _DiagStatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 1),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Flexible(
          flex: 2,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: c.inkSecondary),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 3,
          child: Text(
            value,
            textAlign: TextAlign.end,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: FeatherStyle.mono(
              fontSize: 12,
              height: 1.35,
              fontWeight: FontWeight.w500,
              color: c.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _KnownSshHostRow extends StatelessWidget {
  const _KnownSshHostRow({
    required this.host,
    required this.onRemove,
  });

  final KnownSshHost host;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  host.hostPort,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FeatherStyle.mono(
                    fontSize: 12.5,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  host.fingerprint,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: FeatherStyle.mono(
                    fontSize: 11,
                    height: 1.35,
                    color: c.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: 'Remove ${host.hostPort}',
            visualDensity: VisualDensity.compact,
            onPressed: onRemove,
            icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.danger),
          ),
        ],
      ),
    );
  }
}

class _CrashErrorRow extends StatelessWidget {
  const _CrashErrorRow({required this.entry});

  final FeatherCrashEntry entry;

  static String _formatUtcTime(DateTime ts) {
    final utc = ts.toUtc();
    String two(int v) => v < 10 ? '0$v' : '$v';
    return '${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)} UTC';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final stack = entry.stackPreview;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: c.danger.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: c.danger.withValues(alpha: 0.3), width: 1),
                  ),
                  child: Text(
                    entry.source,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: FeatherStyle.mono(
                      fontSize: 10.5,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: c.danger,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _formatUtcTime(entry.timestamp),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FeatherStyle.mono(
                    fontSize: 10.5,
                    height: 1.25,
                    color: c.inkMuted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            entry.message,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: FeatherStyle.mono(fontSize: 11.5, height: 1.35, color: c.ink),
          ),
          if (stack != null && stack.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              stack,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: FeatherStyle.mono(fontSize: 10.5, height: 1.3, color: c.inkMuted),
            ),
          ],
        ],
      ),
    );
  }
}
