import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/feather_theme.dart';

/// Compact 1-line monospace tool call row that smoothly expands to show
/// arguments and result/error output with 1-tap copy.
class ToolCard extends StatefulWidget {
  const ToolCard({super.key, required this.item});

  final ToolChatItem item;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ToolCard> {
  bool _expanded = false;
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  String _argumentPreview() {
    final raw = widget.item.arguments.trim();
    if (raw.isEmpty) return '';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        const preferredKeys = [
          'command',
          'cmd',
          'path',
          'file_path',
          'filePath',
          'pattern',
          'query',
          'url',
          'description',
        ];
        for (final key in preferredKeys) {
          final val = decoded[key];
          if (val is String && val.trim().isNotEmpty) {
            return _singleLine(val);
          }
        }
        for (final entry in decoded.entries) {
          final val = entry.value;
          if (val is String && val.trim().isNotEmpty) {
            return '${entry.key}: ${_singleLine(val)}';
          }
        }
      }
    } catch (_) {
      // Partial streaming JSON or non-JSON string.
    }
    return _singleLine(raw);
  }

  String _singleLine(String value) => value.replaceAll(RegExp(r'\s+'), ' ').trim();

  String _prettyArgs() {
    final raw = widget.item.arguments.trim();
    if (raw.isEmpty) return '';
    try {
      return const JsonEncoder.withIndent('  ').convert(jsonDecode(raw));
    } catch (_) {
      return raw;
    }
  }

  void _copyContent() {
    final buf = StringBuffer();
    final args = _prettyArgs();
    final result = widget.item.resultText.trim();
    final failure = widget.item.failure?.reason ?? widget.item.failure?.name;
    if (args.isNotEmpty) {
      buf.writeln('# ${widget.item.name} arguments');
      buf.writeln(args);
    }
    if (result.isNotEmpty) {
      if (buf.isNotEmpty) buf.writeln();
      buf.writeln('# result');
      buf.writeln(result);
    } else if (failure != null && failure.isNotEmpty) {
      if (buf.isNotEmpty) buf.writeln();
      buf.writeln('# error');
      buf.writeln(failure);
    }
    unawaited(Clipboard.setData(ClipboardData(text: buf.toString().trim())));
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final item = widget.item;
    final preview = _argumentPreview();
    final args = _prettyArgs();
    final resultText = item.resultText.trim();
    final failureText = item.failure == null
        ? null
        : [item.failure!.name, if (item.failure!.reason != null) item.failure!.reason!].join(': ');
    final hasDetails = args.isNotEmpty || resultText.isNotEmpty || (failureText != null && failureText.isNotEmpty);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: item.status == ToolStatus.awaitingApproval
                ? c.warning.withValues(alpha: 0.6)
                : item.status == ToolStatus.failed || item.status == ToolStatus.denied
                ? c.danger.withValues(alpha: 0.45)
                : c.border,
            width: 1,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: hasDetails ? () => setState(() => _expanded = !_expanded) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  child: Row(
                    children: [
                      _StatusDot(status: item.status),
                      const SizedBox(width: 8),
                      Text(
                        item.name.isEmpty ? 'tool' : item.name,
                        style: FeatherStyle.mono(
                          fontSize: 12,
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                        ),
                      ),
                      if (preview.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FeatherStyle.mono(fontSize: 11.5, height: 1.2, color: c.inkMuted),
                          ),
                        ),
                      ] else
                        const Spacer(),
                      if (hasDetails) ...[
                        const SizedBox(width: 6),
                        AnimatedRotation(
                          turns: _expanded ? 0.5 : 0.0,
                          duration: FeatherStyle.animFast,
                          curve: FeatherStyle.animCurve,
                          child: Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: c.inkMuted),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              AnimatedCrossFade(
                firstChild: const SizedBox.shrink(),
                secondChild: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: c.codeBg,
                    border: Border(top: BorderSide(color: c.border, width: 1)),
                  ),
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Text(
                            _statusLabel(item.status),
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.inkMuted),
                          ),
                          const Spacer(),
                          InkWell(
                            onTap: _copyContent,
                            borderRadius: BorderRadius.circular(6),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _copied ? Icons.check_rounded : Icons.copy_rounded,
                                    size: 13,
                                    color: _copied ? c.success : c.inkSecondary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _copied ? 'Copied' : 'Copy',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color: _copied ? c.success : c.inkSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (args.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text('Arguments', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.inkMuted)),
                        const SizedBox(height: 4),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 160),
                          child: SingleChildScrollView(
                            child: SelectableText(
                              args,
                              style: FeatherStyle.mono(fontSize: 12, height: 1.45, color: c.ink),
                            ),
                          ),
                        ),
                      ],
                      if (resultText.isNotEmpty || (failureText != null && failureText.isNotEmpty)) ...[
                        const SizedBox(height: 8),
                        Text(
                          item.status == ToolStatus.failed || item.status == ToolStatus.denied ? 'Error' : 'Output',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: item.status == ToolStatus.failed || item.status == ToolStatus.denied
                                ? c.danger
                                : c.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 4),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 220),
                          child: SingleChildScrollView(
                            child: SelectableText(
                              resultText.isNotEmpty ? resultText : failureText!,
                              style: FeatherStyle.mono(
                                fontSize: 12,
                                height: 1.45,
                                color: item.status == ToolStatus.failed || item.status == ToolStatus.denied
                                    ? c.danger
                                    : c.inkSecondary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                crossFadeState: _expanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                duration: FeatherStyle.animMedium,
                sizeCurve: FeatherStyle.animCurve,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _statusLabel(ToolStatus status) => switch (status) {
    ToolStatus.streaming => 'Preparing...',
    ToolStatus.running => 'Running...',
    ToolStatus.awaitingApproval => 'Waiting for approval',
    ToolStatus.succeeded => 'Completed',
    ToolStatus.failed => 'Failed',
    ToolStatus.denied => 'Denied',
    ToolStatus.cancelled => 'Cancelled',
  };
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status});

  final ToolStatus status;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return switch (status) {
      ToolStatus.streaming || ToolStatus.running => SizedBox.square(
        dimension: 13,
        child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
      ),
      ToolStatus.succeeded => Icon(Icons.check_circle_outline_rounded, size: 15, color: c.success),
      ToolStatus.failed || ToolStatus.denied => Icon(Icons.cancel_outlined, size: 15, color: c.danger),
      ToolStatus.awaitingApproval => Container(
        width: 8,
        height: 8,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(color: c.warning, shape: BoxShape.circle),
      ),
      ToolStatus.cancelled => Icon(Icons.remove_circle_outline_rounded, size: 15, color: c.inkMuted),
    };
  }
}
