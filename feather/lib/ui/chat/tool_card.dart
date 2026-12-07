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
  static final RegExp _wsRegex = RegExp(r'\s+');
  static const JsonEncoder _prettyJson = JsonEncoder.withIndent('  ');

  bool _expanded = false;
  bool _copied = false;
  Timer? _resetTimer;

  String? _cachedArgsSource;
  ToolStatus? _cachedArgsStatus;
  String _cachedPreview = '';
  String? _cachedPrettyArgs;
  bool _hasArgs = false;

  @override
  void initState() {
    super.initState();
    _syncArgumentsCache();
  }

  @override
  void didUpdateWidget(ToolCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.arguments != widget.item.arguments ||
        oldWidget.item.status != widget.item.status) {
      _syncArgumentsCache();
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  static bool _looksLikeCompleteJson(String raw) {
    if (raw.length < 2) return false;
    final first = raw.codeUnitAt(0);
    final last = raw.codeUnitAt(raw.length - 1);
    if (!((first == 0x7B && last == 0x7D) || (first == 0x5B && last == 0x5D))) {
      return false;
    }
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          escaped = true;
        } else if (ch == 0x22) {
          inString = false;
        }
        continue;
      }
      if (ch == 0x22) {
        inString = true;
      } else if (ch == 0x7B || ch == 0x5B) {
        depth++;
      } else if (ch == 0x7D || ch == 0x5D) {
        depth--;
        if (depth < 0) return false;
      }
    }
    return !inString && depth == 0;
  }

  void _syncArgumentsCache() {
    final source = widget.item.arguments;
    final status = widget.item.status;
    if ((identical(source, _cachedArgsSource) || source == _cachedArgsSource) &&
        status == _cachedArgsStatus) {
      return;
    }
    _cachedArgsSource = source;
    _cachedArgsStatus = status;
    _cachedPrettyArgs = null;
    final raw = source.trim();
    _hasArgs = raw.isNotEmpty;
    _cachedPreview = _hasArgs ? _computeArgumentPreview(raw, streaming: status == ToolStatus.streaming) : '';
  }

  String _computeArgumentPreview(String raw, {required bool streaming}) {
    if (streaming || !_looksLikeCompleteJson(raw)) {
      return _singleLine(raw);
    }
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
      // Non-JSON or malformed tool arguments.
    }
    return _singleLine(raw);
  }

  String _singleLine(String value) => value.replaceAll(_wsRegex, ' ').trim();

  String _prettyArgs() {
    final cached = _cachedPrettyArgs;
    if (cached != null) return cached;
    final raw = widget.item.arguments.trim();
    if (raw.isEmpty) {
      return _cachedPrettyArgs = '';
    }
    if (widget.item.status == ToolStatus.streaming || !_looksLikeCompleteJson(raw)) {
      return _cachedPrettyArgs = raw;
    }
    try {
      return _cachedPrettyArgs = _prettyJson.convert(jsonDecode(raw));
    } catch (_) {
      return _cachedPrettyArgs = raw;
    }
  }

  String? _formattedFailure() {
    final failure = widget.item.failure;
    if (failure == null) return null;
    final parts = [
      if (failure.name.trim().isNotEmpty) failure.name.trim(),
      if (failure.reason != null && failure.reason!.trim().isNotEmpty) failure.reason!.trim(),
    ];
    if (parts.isEmpty) return null;
    return parts.join(': ');
  }

  void _copyContent() {
    final buf = StringBuffer();
    final args = _prettyArgs();
    final result = widget.item.resultText.trim();
    final failure = _formattedFailure();
    if (args.isNotEmpty) {
      buf.writeln('# ${widget.item.name} arguments');
      buf.writeln(args);
    }
    if (result.isNotEmpty) {
      if (buf.isNotEmpty) buf.writeln();
      buf.writeln('# result');
      buf.writeln(result);
    }
    if (failure != null && failure.isNotEmpty) {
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
    final preview = _cachedPreview;
    final resultText = item.resultText.trim();
    final failureText = _formattedFailure();
    final hasFailure = failureText != null && failureText.isNotEmpty;
    final hasDetails = _hasArgs || resultText.isNotEmpty || hasFailure;
    final args = _expanded && _hasArgs ? _prettyArgs() : '';
    final isErrorStatus = item.status == ToolStatus.failed || item.status == ToolStatus.denied;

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
                      if (preview.isNotEmpty) ...[
                        Flexible(
                          flex: 3,
                          child: Text(
                            item.name.isEmpty ? 'tool' : item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FeatherStyle.mono(
                              fontSize: 12,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FeatherStyle.mono(fontSize: 11.5, height: 1.2, color: c.inkMuted),
                          ),
                        ),
                      ] else
                        Expanded(
                          child: Text(
                            item.name.isEmpty ? 'tool' : item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FeatherStyle.mono(
                              fontSize: 12,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                        ),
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
              AnimatedSize(
                duration: FeatherStyle.animMedium,
                curve: FeatherStyle.animCurve,
                alignment: Alignment.topCenter,
                child: _expanded
                    ? Container(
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
                            if (resultText.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(
                                isErrorStatus && !hasFailure ? 'Error' : 'Output',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: isErrorStatus && !hasFailure ? c.danger : c.inkMuted,
                                ),
                              ),
                              const SizedBox(height: 4),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxHeight: 220),
                                child: SingleChildScrollView(
                                  child: SelectableText(
                                    resultText,
                                    style: FeatherStyle.mono(
                                      fontSize: 12,
                                      height: 1.45,
                                      color: isErrorStatus && !hasFailure ? c.danger : c.inkSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (hasFailure) ...[
                              const SizedBox(height: 8),
                              Text(
                                'Error',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: c.danger,
                                ),
                              ),
                              const SizedBox(height: 4),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxHeight: 220),
                                child: SingleChildScrollView(
                                  child: SelectableText(
                                    failureText,
                                    style: FeatherStyle.mono(
                                      fontSize: 12,
                                      height: 1.45,
                                      color: c.danger,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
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
