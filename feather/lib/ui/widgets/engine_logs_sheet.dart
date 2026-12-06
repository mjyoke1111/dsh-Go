import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../runtime/runtime_controller.dart';
import '../../theme/feather_theme.dart';

/// Displays the on-device local engine logs in a clean modal bottom sheet with
/// 1-tap copy support.
Future<void> showEngineLogsSheet(BuildContext context, WidgetRef ref) async {
  String logs;
  try {
    final lines = await ref.read(runtimeStatusProvider.notifier).fetchLogs();
    logs = lines.join('\n');
  } catch (e) {
    logs = 'Failed to fetch logs: $e';
  }
  if (!context.mounted) return;

  final text = logs.trim().isEmpty ? '(No engine logs yet)' : logs.trim();
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      final c = sheetContext.featherColors;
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
                      ScaffoldMessenger.of(sheetContext)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(const SnackBar(content: Text('Logs copied.')));
                    },
                    icon: Icon(Icons.copy_rounded, size: 18, color: c.inkSecondary),
                  ),
                  IconButton(
                    tooltip: 'Close',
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
