import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../state/transcript_export.dart';
import '../../theme/feather_theme.dart';
import 'chat_app_bar.dart' show formatTokenCount;

enum _CopyTarget { markdown, codeBlocks, json }

/// Opens the [SessionExportSheet] modal bottom sheet displaying live session
/// statistics, real `.md`/`.json` file save actions, and instant copy actions.
Future<void> showSessionExportSheet(
  BuildContext context, {
  required List<ChatItem> items,
  String? title,
  String? sessionId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionExportSheet(
      items: items,
      title: title,
      sessionId: sessionId,
    ),
  );
}

/// Session inspector and transcript export sheet showing live
/// [SessionTranscriptStats], real file save (`.md` / `.json`), and instant
/// clipboard actions (`Copy Markdown`, `Copy Code Blocks`, `Copy JSON`).
class SessionExportSheet extends StatefulWidget {
  const SessionExportSheet({
    super.key,
    required this.items,
    this.title,
    this.sessionId,
  });

  final List<ChatItem> items;
  final String? title;
  final String? sessionId;

  @override
  State<SessionExportSheet> createState() => _SessionExportSheetState();
}

class _SessionExportSheetState extends State<SessionExportSheet> {
  static final RegExp _unsafeFileChars = RegExp(r'[^a-zA-Z0-9_-]+');
  static final RegExp _multiDashPattern = RegExp(r'-{2,}');
  static final RegExp _edgeDashPattern = RegExp(r'^-+|-+$');

  late SessionTranscriptStats _stats;
  _CopyTarget? _copiedTarget;
  Timer? _copiedTimer;
  bool _saving = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _stats = computeSessionStats(widget.items);
  }

  @override
  void didUpdateWidget(SessionExportSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.items, widget.items)) {
      _stats = computeSessionStats(widget.items);
    }
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  static String? _resolveLocalFilePath(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'content') return null;
    if (scheme == 'file') return uri.toFilePath();
    if (scheme.isEmpty || scheme.length == 1) {
      final raw = uri.toString();
      return raw.isEmpty ? null : raw;
    }
    return null;
  }

  String _buildFileName(String extension) {
    final raw = (widget.title?.trim().isNotEmpty ?? false)
        ? widget.title!.trim()
        : (widget.sessionId?.trim().isNotEmpty ?? false)
            ? 'feather-${widget.sessionId!.trim()}'
            : 'feather-chat';
    var slug = raw
        .toLowerCase()
        .replaceAll(_unsafeFileChars, '-')
        .replaceAll(_multiDashPattern, '-')
        .replaceAll(_edgeDashPattern, '');
    if (slug.isEmpty) slug = 'feather-chat';
    if (slug.length > 48) slug = slug.substring(0, 48);
    return '$slug.$extension';
  }

  void _announceFeedback(String message) {
    if (!mounted) return;
    setState(() => _statusMessage = message);
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _copyText(_CopyTarget target, String content) {
    if (content.trim().isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: content)));
    _copiedTimer?.cancel();
    setState(() => _copiedTarget = target);
    _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copiedTarget = null);
    });
  }

  Future<void> _saveExport({
    required String formatLabel,
    required String extension,
    required String mimeType,
    required String content,
  }) async {
    if (_saving || content.trim().isEmpty) return;
    final fileName = _buildFileName(extension);
    final bytes = Uint8List.fromList(utf8.encode(content));
    setState(() {
      _saving = true;
      _statusMessage = null;
    });
    try {
      final savedUri = await FilePicker.saveFile(
        dialogTitle: 'Save $formatLabel transcript',
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
      );
      if (!mounted) return;
      if (savedUri != null) {
        final localPath = _resolveLocalFilePath(savedUri);
        if (localPath != null) {
          final file = File(localPath);
          if (!await file.exists() || await file.length() == 0) {
            await file.writeAsBytes(bytes, flush: true);
          }
        }
        if (!mounted) return;
        _announceFeedback('Saved $fileName');
      } else {
        unawaited(Clipboard.setData(ClipboardData(text: content)));
        _announceFeedback('Save cancelled — copied $formatLabel to clipboard');
      }
    } on Object {
      if (!mounted) return;
      unawaited(Clipboard.setData(ClipboardData(text: content)));
      _announceFeedback('File save unavailable — copied $formatLabel to clipboard');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final hasItems = widget.items.isNotEmpty;
    final hasCodeBlocks = _stats.codeBlocks > 0;
    final toolSummary = _stats.failedTools > 0
        ? '${_stats.toolCalls} (${_stats.failedTools} failed)'
        : '${_stats.toolCalls}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenHeight = MediaQuery.sizeOf(context).height;
        final usableHeight = constraints.hasBoundedHeight
            ? math.max(0.0, constraints.maxHeight)
            : math.max(0.0, screenHeight);
        final preferredMax = math.min(usableHeight * 0.85, screenHeight * 0.82);
        final sheetMaxHeight = math.min(
          usableHeight,
          math.max(math.min(160.0, usableHeight), preferredMax),
        );

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: sheetMaxHeight),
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
                        'Export & Stats',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    if (_saving) ...[
                      SizedBox.square(
                        dimension: 15,
                        child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                      ),
                      const SizedBox(width: 8),
                    ],
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                    ),
                  ],
                ),
              ),
              Divider(color: c.border, height: 1),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_statusMessage != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: c.accentSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.accent.withValues(alpha: 0.35), width: 1),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.check_circle_outline_rounded, size: 15, color: c.accent),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  _statusMessage!,
                                  style: TextStyle(fontSize: 12.5, height: 1.35, color: c.ink),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Text(
                        'Session Statistics',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.inkMuted),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _StatTile(
                              label: 'Turns',
                              value: '${_stats.userTurns}u · ${_stats.assistantTurns}a',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _StatTile(
                              label: 'Tool Calls',
                              value: toolSummary,
                              highlightColor: _stats.failedTools > 0 ? c.danger : null,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _StatTile(
                              label: 'Code Blocks',
                              value: '${_stats.codeBlocks}',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _StatTile(
                              label: 'Reasoning',
                              value: '${_stats.reasoningBlocks}',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border, width: 1),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Tokens',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.inkMuted),
                                  ),
                                ),
                                Text(
                                  '${formatTokenCount(_stats.totalTokens)} total',
                                  style: FeatherStyle.mono(
                                    fontSize: 12,
                                    height: 1.25,
                                    fontWeight: FontWeight.w600,
                                    color: c.ink,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 10,
                              runSpacing: 4,
                              children: [
                                _TokenChip(
                                  label: 'In',
                                  value: formatTokenCount(_stats.totalInputTokens),
                                ),
                                _TokenChip(
                                  label: 'Out',
                                  value: formatTokenCount(_stats.totalOutputTokens),
                                ),
                                _TokenChip(
                                  label: 'Cached',
                                  value: formatTokenCount(_stats.totalCachedTokens),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Save to File',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.inkMuted),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: (!hasItems || _saving)
                                ? null
                                : () => unawaited(
                                    _saveExport(
                                      formatLabel: 'Markdown',
                                      extension: 'md',
                                      mimeType: 'text/markdown',
                                      content: formatTranscriptMarkdown(
                                        title: widget.title,
                                        items: widget.items,
                                      ),
                                    ),
                                  ),
                            icon: const Icon(Icons.description_outlined, size: 17),
                            label: const Text('Save Markdown (.md)'),
                          ),
                          OutlinedButton.icon(
                            onPressed: (!hasItems || _saving)
                                ? null
                                : () => unawaited(
                                    _saveExport(
                                      formatLabel: 'JSON',
                                      extension: 'json',
                                      mimeType: 'application/json',
                                      content: formatTranscriptJson(
                                        widget.items,
                                        title: widget.title,
                                        sessionId: widget.sessionId,
                                      ),
                                    ),
                                  ),
                            icon: const Icon(Icons.data_object_rounded, size: 17),
                            label: const Text('Save JSON (.json)'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Copy to Clipboard',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.inkMuted),
                      ),
                      const SizedBox(height: 8),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: c.border, width: 1),
                        ),
                        child: Column(
                          children: [
                            _CopyActionRow(
                              icon: Icons.copy_all_rounded,
                              label: 'Copy Markdown',
                              enabled: hasItems,
                              copied: _copiedTarget == _CopyTarget.markdown,
                              onTap: () => _copyText(
                                _CopyTarget.markdown,
                                formatTranscriptMarkdown(
                                  title: widget.title,
                                  items: widget.items,
                                ),
                              ),
                            ),
                            Divider(color: c.border, height: 1),
                            _CopyActionRow(
                              icon: Icons.code_rounded,
                              label: 'Copy Code Blocks',
                              subtitle: hasCodeBlocks
                                  ? '${_stats.codeBlocks} ${_stats.codeBlocks == 1 ? 'block' : 'blocks'}'
                                  : 'No code blocks',
                              enabled: hasCodeBlocks,
                              copied: _copiedTarget == _CopyTarget.codeBlocks,
                              onTap: () => _copyText(
                                _CopyTarget.codeBlocks,
                                formatTranscriptCodeBlocks(widget.items),
                              ),
                            ),
                            Divider(color: c.border, height: 1),
                            _CopyActionRow(
                              icon: Icons.data_object_rounded,
                              label: 'Copy JSON',
                              enabled: hasItems,
                              copied: _copiedTarget == _CopyTarget.json,
                              onTap: () => _copyText(
                                _CopyTarget.json,
                                formatTranscriptJson(
                                  widget.items,
                                  title: widget.title,
                                  sessionId: widget.sessionId,
                                ),
                              ),
                            ),
                          ],
                        ),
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

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    this.highlightColor,
  });

  final String label;
  final String value;
  final Color? highlightColor;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: c.inkMuted),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: FeatherStyle.mono(
              fontSize: 13,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: highlightColor ?? c.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _TokenChip extends StatelessWidget {
  const _TokenChip({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label: ',
            style: TextStyle(fontSize: 11.5, color: c.inkMuted),
          ),
          TextSpan(
            text: value,
            style: FeatherStyle.mono(
              fontSize: 11.5,
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: c.inkSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _CopyActionRow extends StatelessWidget {
  const _CopyActionRow({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.copied,
    required this.onTap,
    this.subtitle,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool enabled;
  final bool copied;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final fg = !enabled
        ? c.inkMuted
        : copied
            ? c.success
            : c.ink;
    final iconColor = !enabled
        ? c.inkMuted
        : copied
            ? c.success
            : c.inkSecondary;

    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          children: [
            Icon(copied ? Icons.check_rounded : icon, size: 17, color: iconColor),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: fg,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 1),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                    ),
                  ],
                ],
              ),
            ),
            if (copied) ...[
              const SizedBox(width: 8),
              Text(
                'Copied',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.success,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
