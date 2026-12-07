import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/feather_theme.dart';

/// Classification for a single line inside a unified diff block.
enum DiffLineKind { meta, hunk, added, removed, context }

/// Single parsed line inside a [ParsedUnifiedDiff].
class UnifiedDiffLine {
  const UnifiedDiffLine({required this.kind, required this.text});

  final DiffLineKind kind;
  final String text;
}

/// Parsed unified diff representation with added/removed line counts.
class ParsedUnifiedDiff {
  const ParsedUnifiedDiff({
    required this.lines,
    required this.addedCount,
    required this.removedCount,
  });

  static final RegExp _hunkHeaderRegex = RegExp(r'^@@\s*-\d+(?:,\d+)?\s+\+\d+(?:,\d+)?\s*@@');

  final List<UnifiedDiffLine> lines;
  final int addedCount;
  final int removedCount;

  static bool _isDiffToolName(String toolName) {
    final lower = toolName.trim().toLowerCase();
    return lower.contains('diff') || lower.contains('patch') || lower.contains('edit');
  }

  /// Attempts to detect and parse a unified diff from [raw].
  ///
  /// Returns `null` when [raw] does not appear to be a unified diff so plain
  /// tool outputs and JSON arguments continue rendering normally.
  static ParsedUnifiedDiff? tryParse(String raw, {String toolName = ''}) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (normalized.trim().isEmpty) return null;

    final rawLines = normalized.split('\n');
    if (rawLines.length > 1 && rawLines.last.isEmpty) {
      rawLines.removeLast();
    }
    if (rawLines.length < 2) return null;

    var hasHunk = false;
    var hasMinusHeader = false;
    var hasPlusHeader = false;
    var hasGitDiffHeader = false;
    var hasPatchHeader = false;
    var added = 0;
    var removed = 0;
    final parsed = <UnifiedDiffLine>[];

    for (final line in rawLines) {
      if (line.startsWith('diff --git ')) {
        hasGitDiffHeader = true;
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.meta, text: line));
      } else if (line.startsWith('*** Begin Patch') ||
          line.startsWith('*** End Patch') ||
          line.startsWith('*** Update File:') ||
          line.startsWith('*** Add File:') ||
          line.startsWith('*** Delete File:')) {
        hasPatchHeader = true;
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.meta, text: line));
      } else if (line.startsWith('--- ')) {
        hasMinusHeader = true;
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.meta, text: line));
      } else if (line.startsWith('+++ ')) {
        hasPlusHeader = true;
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.meta, text: line));
      } else if (line.startsWith('index ') ||
          line.startsWith('new file mode ') ||
          line.startsWith('deleted file mode ') ||
          line.startsWith('rename from ') ||
          line.startsWith('rename to ') ||
          line.startsWith(r'\ No newline at end of file')) {
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.meta, text: line));
      } else if (_hunkHeaderRegex.hasMatch(line) || line.startsWith('@@ ') || line == '@@') {
        hasHunk = true;
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.hunk, text: line));
      } else if (line.startsWith('+')) {
        added++;
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.added, text: line));
      } else if (line.startsWith('-')) {
        removed++;
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.removed, text: line));
      } else {
        parsed.add(UnifiedDiffLine(kind: DiffLineKind.context, text: line));
      }
    }

    final hasChanges = added > 0 || removed > 0;
    final hasFilePair = (hasMinusHeader && hasPlusHeader) || hasGitDiffHeader || hasPatchHeader;
    final isUnified =
        (hasHunk && hasChanges) ||
        (hasFilePair && hasChanges) ||
        (_isDiffToolName(toolName) && added > 0 && removed > 0);
    if (!isUnified) return null;

    return ParsedUnifiedDiff(
      lines: List<UnifiedDiffLine>.unmodifiable(parsed),
      addedCount: added,
      removedCount: removed,
    );
  }
}

/// Compact 1-line monospace tool call row that smoothly expands to show
/// arguments, syntax-colored unified diffs, and result/error output with 1-tap copy.
class ToolCard extends StatefulWidget {
  const ToolCard({super.key, required this.item});

  final ToolChatItem item;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ToolCard> {
  static final RegExp _wsRegex = RegExp(r'\s+');
  static const JsonEncoder _prettyJson = JsonEncoder.withIndent('  ');
  static const List<String> _diffArgKeys = ['patch', 'diff', 'unified_diff', 'changes', 'input'];

  bool _expanded = false;
  bool _showRawDiff = false;
  bool _copied = false;
  Timer? _resetTimer;

  String? _cachedArgsSource;
  ToolStatus? _cachedArgsStatus;
  String? _cachedToolName;
  String _cachedPreview = '';
  String? _cachedPrettyArgs;
  bool _hasArgs = false;
  ParsedUnifiedDiff? _cachedArgsDiff;
  bool _argsDiffComputed = false;

  String? _cachedResultSource;
  String? _cachedResultToolName;
  ParsedUnifiedDiff? _cachedResultDiff;
  bool _resultDiffComputed = false;

  @override
  void initState() {
    super.initState();
    _syncArgumentsCache();
    _syncResultDiffCache();
  }

  @override
  void didUpdateWidget(ToolCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.callId != widget.item.callId) {
      _showRawDiff = false;
    }
    if (oldWidget.item.arguments != widget.item.arguments ||
        oldWidget.item.status != widget.item.status ||
        oldWidget.item.name != widget.item.name) {
      _syncArgumentsCache();
    }
    if (oldWidget.item.resultText != widget.item.resultText ||
        oldWidget.item.name != widget.item.name) {
      _syncResultDiffCache();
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
    final name = widget.item.name;
    if ((identical(source, _cachedArgsSource) || source == _cachedArgsSource) &&
        status == _cachedArgsStatus &&
        name == _cachedToolName) {
      return;
    }
    _cachedArgsSource = source;
    _cachedArgsStatus = status;
    _cachedToolName = name;
    _cachedPrettyArgs = null;
    _cachedArgsDiff = null;
    _argsDiffComputed = false;
    final raw = source.trim();
    _hasArgs = raw.isNotEmpty;
    _cachedPreview = _hasArgs ? _computeArgumentPreview(raw, streaming: status == ToolStatus.streaming) : '';
  }

  void _syncResultDiffCache() {
    final result = widget.item.resultText;
    final name = widget.item.name;
    if ((identical(result, _cachedResultSource) || result == _cachedResultSource) &&
        name == _cachedResultToolName) {
      return;
    }
    _cachedResultSource = result;
    _cachedResultToolName = name;
    _cachedResultDiff = null;
    _resultDiffComputed = false;
  }

  ParsedUnifiedDiff? _argsDiff() {
    if (_argsDiffComputed) return _cachedArgsDiff;
    _argsDiffComputed = true;
    final raw = widget.item.arguments.trim();
    if (raw.isEmpty || widget.item.status == ToolStatus.streaming) {
      return _cachedArgsDiff = null;
    }
    final direct = ParsedUnifiedDiff.tryParse(raw, toolName: widget.item.name);
    if (direct != null) {
      return _cachedArgsDiff = direct;
    }
    if (_looksLikeCompleteJson(raw)) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final key in _diffArgKeys) {
            final value = decoded[key];
            if (value is String && value.contains('\n')) {
              final parsed = ParsedUnifiedDiff.tryParse(value, toolName: widget.item.name);
              if (parsed != null) {
                return _cachedArgsDiff = parsed;
              }
            }
          }
        }
      } catch (_) {
        // Ignore malformed JSON arguments.
      }
    }
    return _cachedArgsDiff = null;
  }

  ParsedUnifiedDiff? _resultDiff() {
    if (_resultDiffComputed) return _cachedResultDiff;
    _resultDiffComputed = true;
    final result = widget.item.resultText;
    if (result.trim().isEmpty) {
      return _cachedResultDiff = null;
    }
    return _cachedResultDiff = ParsedUnifiedDiff.tryParse(result, toolName: widget.item.name);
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
    final argsDiff = _expanded && _hasArgs ? _argsDiff() : null;
    final resultDiff = _expanded && resultText.isNotEmpty ? _resultDiff() : null;
    final primaryDiff = resultDiff ?? argsDiff;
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
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  child: Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        _statusLabel(item.status),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.inkMuted),
                                      ),
                                      if (primaryDiff != null)
                                        _DiffStatsPill(
                                          added: primaryDiff.addedCount,
                                          removed: primaryDiff.removedCount,
                                        ),
                                    ],
                                  ),
                                ),
                                if (primaryDiff != null) ...[
                                  const SizedBox(width: 4),
                                  InkWell(
                                    onTap: () => setState(() => _showRawDiff = !_showRawDiff),
                                    borderRadius: BorderRadius.circular(6),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      child: Text(
                                        _showRawDiff ? 'Diff' : 'Raw',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w500,
                                          color: c.accent,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(width: 4),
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
                              Text(
                                argsDiff != null && !_showRawDiff ? 'Patch' : 'Arguments',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.inkMuted),
                              ),
                              const SizedBox(height: 4),
                              if (argsDiff != null && !_showRawDiff)
                                _UnifiedDiffView(diff: argsDiff)
                              else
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
                                isErrorStatus && !hasFailure
                                    ? 'Error'
                                    : (resultDiff != null && !_showRawDiff ? 'Diff' : 'Output'),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: isErrorStatus && !hasFailure ? c.danger : c.inkMuted,
                                ),
                              ),
                              const SizedBox(height: 4),
                              if (resultDiff != null && !_showRawDiff)
                                _UnifiedDiffView(diff: resultDiff)
                              else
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

class _DiffStatsPill extends StatelessWidget {
  const _DiffStatsPill({required this.added, required this.removed});

  final int added;
  final int removed;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '+$added',
              style: FeatherStyle.mono(
                fontSize: 10.5,
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: c.success,
              ),
            ),
            TextSpan(
              text: ' / ',
              style: FeatherStyle.mono(
                fontSize: 10.5,
                height: 1.25,
                color: c.inkMuted,
              ),
            ),
            TextSpan(
              text: '-$removed',
              style: FeatherStyle.mono(
                fontSize: 10.5,
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: c.danger,
              ),
            ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class _UnifiedDiffView extends StatelessWidget {
  const _UnifiedDiffView({required this.diff});

  static const int _kMaxVisibleLines = 250;

  final ParsedUnifiedDiff diff;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final total = diff.lines.length;
    final visibleCount = total > _kMaxVisibleLines ? _kMaxVisibleLines : total;
    final remaining = total - visibleCount;

    return Container(
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border, width: 1),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: SingleChildScrollView(
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < visibleCount; i++) _buildLine(c, diff.lines[i]),
                  if (remaining > 0)
                    Container(
                      width: double.infinity,
                      color: c.surface,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      child: Text(
                        '… $remaining more ${remaining == 1 ? 'line' : 'lines'} (Copy to view all)',
                        style: FeatherStyle.mono(fontSize: 11, height: 1.35, color: c.inkMuted),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLine(FeatherColors c, UnifiedDiffLine line) {
    switch (line.kind) {
      case DiffLineKind.added:
        final body = line.text.length > 1 ? line.text.substring(1) : '';
        return Container(
          width: double.infinity,
          color: c.success.withValues(alpha: 0.12),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '+',
                  style: FeatherStyle.mono(
                    fontSize: 11.5,
                    height: 1.45,
                    fontWeight: FontWeight.w700,
                    color: c.success,
                  ),
                ),
                TextSpan(
                  text: body,
                  style: FeatherStyle.mono(fontSize: 11.5, height: 1.45, color: c.ink),
                ),
              ],
            ),
          ),
        );
      case DiffLineKind.removed:
        final body = line.text.length > 1 ? line.text.substring(1) : '';
        return Container(
          width: double.infinity,
          color: c.danger.withValues(alpha: 0.12),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '-',
                  style: FeatherStyle.mono(
                    fontSize: 11.5,
                    height: 1.45,
                    fontWeight: FontWeight.w700,
                    color: c.danger,
                  ),
                ),
                TextSpan(
                  text: body,
                  style: FeatherStyle.mono(fontSize: 11.5, height: 1.45, color: c.ink),
                ),
              ],
            ),
          ),
        );
      case DiffLineKind.hunk:
        return Container(
          width: double.infinity,
          color: c.accent.withValues(alpha: 0.10),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Text(
            line.text,
            style: FeatherStyle.mono(
              fontSize: 11.5,
              height: 1.45,
              fontWeight: FontWeight.w600,
              color: c.accent,
            ),
          ),
        );
      case DiffLineKind.meta:
        return Container(
          width: double.infinity,
          color: c.surface,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
          child: Text(
            line.text,
            style: FeatherStyle.mono(
              fontSize: 11,
              height: 1.4,
              fontWeight: FontWeight.w600,
              color: c.inkMuted,
            ),
          ),
        );
      case DiffLineKind.context:
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
          child: Text(
            line.text.isEmpty ? ' ' : line.text,
            style: FeatherStyle.mono(fontSize: 11.5, height: 1.45, color: c.inkSecondary),
          ),
        );
    }
  }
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
