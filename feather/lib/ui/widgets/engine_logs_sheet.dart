import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../runtime/runtime_controller.dart';
import '../../theme/feather_theme.dart';

bool _engineLogsSheetOpen = false;

/// Displays the on-device local engine logs in a stateful modal bottom sheet
/// with immediate loading state, re-entrancy guard, live Refresh, real error
/// display, and inline 1-tap Copy feedback.
Future<void> showEngineLogsSheet(BuildContext context, WidgetRef ref) async {
  if (_engineLogsSheetOpen || !context.mounted) return;
  _engineLogsSheetOpen = true;
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const EngineLogsSheet(),
    );
  } finally {
    _engineLogsSheetOpen = false;
  }
}

class EngineLogsSheet extends ConsumerStatefulWidget {
  const EngineLogsSheet({super.key});

  @override
  ConsumerState<EngineLogsSheet> createState() => _EngineLogsSheetState();
}

class _EngineLogsSheetState extends ConsumerState<EngineLogsSheet> {
  bool _loading = true;
  bool _copied = false;
  String? _error;
  List<String> _logLines = const [];
  Timer? _copyTimer;
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLogs());
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  static List<String> _normalizeLogLines(List<String> rawLines) {
    if (rawLines.isEmpty) return const ['(No engine logs yet)'];
    final out = <String>[];
    var hasNonWhitespace = false;
    for (final entry in rawLines) {
      if (entry.contains('\n')) {
        for (final sub in entry.split('\n')) {
          if (!hasNonWhitespace && sub.trim().isNotEmpty) {
            hasNonWhitespace = true;
          }
          out.add(sub);
        }
      } else {
        if (!hasNonWhitespace && entry.trim().isNotEmpty) {
          hasNonWhitespace = true;
        }
        out.add(entry);
      }
    }
    if (!hasNonWhitespace) return const ['(No engine logs yet)'];
    return List<String>.unmodifiable(out);
  }

  Future<void> _loadLogs() async {
    final gen = ++_loadGen;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final lines = await ref.read(runtimeStatusProvider.notifier).fetchLogsStrict();
      if (!mounted || gen != _loadGen) return;
      final normalized = _normalizeLogLines(lines);
      setState(() {
        _logLines = normalized;
        _error = null;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _copyLogs() {
    final payload = _error != null ? _error! : _logLines.join('\n').trim();
    if (payload.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: payload)));
    setState(() => _copied = true);
    _copyTimer?.cancel();
    _copyTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final canCopy = !_loading && (_logLines.isNotEmpty || (_error != null && _error!.isNotEmpty));
    final logStyle = FeatherStyle.mono(fontSize: 11.5, height: 1.45, color: c.ink);

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Local Engine Logs',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Refresh logs',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  padding: EdgeInsets.zero,
                  onPressed: _loading ? null : () => unawaited(_loadLogs()),
                  icon: _loading
                      ? SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                        )
                      : Icon(Icons.refresh_rounded, size: 19, color: c.inkSecondary),
                ),
                const SizedBox(width: 4),
                Tooltip(
                  message: _copied ? 'Copied' : 'Copy logs',
                  child: InkWell(
                    onTap: canCopy ? _copyLogs : null,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.border, width: 1),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _copied ? Icons.check_rounded : Icons.copy_rounded,
                            size: 13.5,
                            color: _copied
                                ? c.success
                                : (canCopy ? c.inkSecondary : c.inkMuted.withValues(alpha: 0.45)),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _copied ? 'Copied' : 'Copy',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: _copied
                                  ? c.success
                                  : (canCopy ? c.inkSecondary : c.inkMuted.withValues(alpha: 0.45)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  padding: EdgeInsets.zero,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                ),
              ],
            ),
          ),
          Divider(color: c.border, height: 1),
          Expanded(
            child: Container(
              color: c.codeBg,
              child: _loading
                  ? Padding(
                      padding: const EdgeInsets.all(14),
                      child: Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              'Loading logs...',
                              style: TextStyle(fontSize: 13, color: c.inkSecondary),
                            ),
                          ],
                        ),
                      ),
                    )
                  : _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(14),
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.error_outline_rounded, size: 24, color: c.danger),
                              const SizedBox(height: 8),
                              Text(
                                'Failed to load engine logs',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.danger),
                              ),
                              const SizedBox(height: 4),
                              SelectableText(
                                _error!,
                                textAlign: TextAlign.center,
                                style: FeatherStyle.mono(fontSize: 11.5, height: 1.4, color: c.inkSecondary),
                              ),
                              const SizedBox(height: 12),
                              OutlinedButton.icon(
                                onPressed: () => unawaited(_loadLogs()),
                                icon: const Icon(Icons.refresh_rounded, size: 16),
                                label: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : SelectionArea(
                      child: ListView.builder(
                        padding: const EdgeInsets.all(14),
                        itemCount: _logLines.length,
                        itemBuilder: (context, index) => Text(
                          _logLines[index],
                          style: logStyle,
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
