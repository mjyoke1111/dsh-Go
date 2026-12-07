import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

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

  static ({int end, int next}) _nextLineSpan(String raw, int from, int len, {required bool hasCr}) {
    final nl = raw.indexOf('\n', from);
    if (!hasCr) {
      return nl < 0 ? (end: len, next: len) : (end: nl, next: nl + 1);
    }
    final cr = raw.indexOf('\r', from);
    if (cr >= 0 && (nl < 0 || cr < nl)) {
      final next = (cr + 1 < len && raw.codeUnitAt(cr + 1) == 0x0A) ? cr + 2 : cr + 1;
      return (end: cr, next: next);
    }
    return nl < 0 ? (end: len, next: len) : (end: nl, next: nl + 1);
  }

  static bool _isPatchHeader(String raw, int pos, int lineLen) {
    if (lineLen < 12) return false;
    return raw.startsWith('*** Begin Patch', pos) ||
        raw.startsWith('*** End Patch', pos) ||
        raw.startsWith('*** Update File:', pos) ||
        raw.startsWith('*** Add File:', pos) ||
        raw.startsWith('*** Delete File:', pos);
  }

  static bool _isMetaInfoLine(String raw, int pos, int lineLen, int c0) {
    return switch (c0) {
      0x69 /* i */ => lineLen >= 6 && raw.startsWith('index ', pos),
      0x6E /* n */ => lineLen >= 14 && raw.startsWith('new file mode ', pos),
      0x64 /* d */ => lineLen >= 18 && raw.startsWith('deleted file mode ', pos),
      0x72 /* r */ =>
        (lineLen >= 12 && raw.startsWith('rename from ', pos)) ||
            (lineLen >= 10 && raw.startsWith('rename to ', pos)),
      0x5C /* \ */ => lineLen >= 27 && raw.startsWith(r'\ No newline at end of file', pos),
      _ => false,
    };
  }

  static bool _isHunkLine(String raw, int pos, int lineEnd) {
    final lineLen = lineEnd - pos;
    if (lineLen < 2 || raw.codeUnitAt(pos) != 0x40 || raw.codeUnitAt(pos + 1) != 0x40) {
      return false;
    }
    if (lineLen == 2 || raw.codeUnitAt(pos + 2) == 0x20) return true;
    return _hunkHeaderRegex.hasMatch(raw.substring(pos, lineEnd));
  }

  static bool _sliceHasNonWhitespace(String raw, int start, int end) {
    for (var i = start; i < end; i++) {
      final c = raw.codeUnitAt(i);
      if (c != 0x20 && c != 0x09) return true;
    }
    return false;
  }

  /// Attempts to detect and parse a unified diff from [raw].
  ///
  /// Uses a zero-copy, zero-allocation fast pre-check & line scan with early
  /// exit on non-diff outputs so 50,000-line plain logs reject in sub-ms time.
  static ParsedUnifiedDiff? tryParse(String raw, {String toolName = ''}) {
    final len = raw.length;
    if (len < 2) return null;

    final firstNl = raw.indexOf('\n');
    final isDiffTool = _isDiffToolName(toolName);
    // Exact necessary-condition pre-filter: without any diff header/hunk token
    // on a non-diff tool, `isUnified` is mathematically guaranteed to be false.
    if (!isDiffTool &&
        !raw.contains('@@') &&
        !raw.contains('diff --git ') &&
        !raw.contains('--- ') &&
        !raw.contains('*** ')) {
      return null;
    }

    final hasCr = raw.contains('\r');
    if (firstNl < 0 && !hasCr) return null;

    // Pass 1: zero-allocation scan classifying diff signals before allocating
    // any substrings or UnifiedDiffLine objects.
    var lineCount = 0;
    var hasNonWhitespace = false;
    var hasHunk = false;
    var hasMinusHeader = false;
    var hasPlusHeader = false;
    var hasGitDiffHeader = false;
    var hasPatchHeader = false;
    var added = 0;
    var removed = 0;

    var pos = 0;
    while (pos < len) {
      final span = _nextLineSpan(raw, pos, len, hasCr: hasCr);
      final lineEnd = span.end;
      final lineLen = lineEnd - pos;
      lineCount++;

      if (lineLen > 0) {
        if (!hasNonWhitespace && _sliceHasNonWhitespace(raw, pos, lineEnd)) {
          hasNonWhitespace = true;
        }
        final c0 = raw.codeUnitAt(pos);
        if (c0 == 0x64 /* d */ && lineLen >= 11 && raw.startsWith('diff --git ', pos)) {
          hasGitDiffHeader = true;
        } else if (c0 == 0x2A /* * */ && _isPatchHeader(raw, pos, lineLen)) {
          hasPatchHeader = true;
        } else if (c0 == 0x2D /* - */) {
          if (lineLen >= 4 && raw.startsWith('--- ', pos)) {
            hasMinusHeader = true;
          } else {
            removed++;
          }
        } else if (c0 == 0x2B /* + */) {
          if (lineLen >= 4 && raw.startsWith('+++ ', pos)) {
            hasPlusHeader = true;
          } else {
            added++;
          }
        } else if (c0 == 0x40 /* @ */ && _isHunkLine(raw, pos, lineEnd)) {
          hasHunk = true;
        }
      }
      pos = span.next;
    }

    if (!hasNonWhitespace || lineCount < 2) return null;

    final hasChanges = added > 0 || removed > 0;
    final hasFilePair = (hasMinusHeader && hasPlusHeader) || hasGitDiffHeader || hasPatchHeader;
    final isUnified =
        (hasHunk && hasChanges) ||
        (hasFilePair && hasChanges) ||
        (isDiffTool && added > 0 && removed > 0);
    if (!isUnified) return null;

    // Pass 2: materialize UnifiedDiffLine entries in a single indexOf pass
    // without replaceAll copies or split('\n') intermediate arrays.
    final parsed = <UnifiedDiffLine>[];
    pos = 0;
    while (pos < len) {
      final span = _nextLineSpan(raw, pos, len, hasCr: hasCr);
      final lineEnd = span.end;
      final lineLen = lineEnd - pos;
      final line = lineLen == 0 ? '' : raw.substring(pos, lineEnd);

      final DiffLineKind kind;
      if (lineLen == 0) {
        kind = DiffLineKind.context;
      } else {
        final c0 = raw.codeUnitAt(pos);
        if (c0 == 0x64 && lineLen >= 11 && raw.startsWith('diff --git ', pos)) {
          kind = DiffLineKind.meta;
        } else if (c0 == 0x2A && _isPatchHeader(raw, pos, lineLen)) {
          kind = DiffLineKind.meta;
        } else if (c0 == 0x2D && lineLen >= 4 && raw.startsWith('--- ', pos)) {
          kind = DiffLineKind.meta;
        } else if (c0 == 0x2B && lineLen >= 4 && raw.startsWith('+++ ', pos)) {
          kind = DiffLineKind.meta;
        } else if (_isMetaInfoLine(raw, pos, lineLen, c0)) {
          kind = DiffLineKind.meta;
        } else if (c0 == 0x40 && _isHunkLine(raw, pos, lineEnd)) {
          kind = DiffLineKind.hunk;
        } else if (c0 == 0x2B) {
          kind = DiffLineKind.added;
        } else if (c0 == 0x2D) {
          kind = DiffLineKind.removed;
        } else {
          kind = DiffLineKind.context;
        }
      }
      parsed.add(UnifiedDiffLine(kind: kind, text: line));
      pos = span.next;
    }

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
  static const List<String> _preferredPreviewKeys = [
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
  static final RegExp _prefixStringFieldPattern = RegExp(
    r'"(command|cmd|path|file_path|filePath|pattern|query|url|description)"\s*:\s*"((?:[^"\\]|\\.){1,256})',
  );
  static const int _kPreviewSliceChars = 256;
  static const int _kMaxPreviewDecodeChars = 8192;
  static const int _kLargePreviewPrefixScanChars = 2048;
  static const int _kLargePlainTextThreshold = 32 * 1024;

  bool _expanded = false;
  bool _hasEverExpanded = false;
  bool _showRawDiff = false;
  bool _copied = false;
  Timer? _resetTimer;

  String? _cachedArgsSource;
  String _cachedArgsTrimmed = '';
  bool _argsTrimmedComputed = false;
  ToolStatus? _cachedArgsStatus;
  String? _cachedToolName;
  String _cachedPreview = '';
  String? _cachedPrettyArgs;
  bool _hasArgs = false;
  bool _decodedArgsComputed = false;
  bool _decodedArgsValid = false;
  Object? _cachedDecodedArgs;
  ParsedUnifiedDiff? _cachedArgsDiff;
  bool _argsDiffComputed = false;

  String? _cachedResultSource;
  String _cachedResultTrimmed = '';
  bool _hasResult = false;
  bool _resultTrimmedComputed = false;
  String? _cachedResultToolName;
  ParsedUnifiedDiff? _cachedResultDiff;
  bool _resultDiffComputed = false;

  @override
  void initState() {
    super.initState();
    _syncArgumentsCache();
    _syncResultCache();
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
      _syncResultCache();
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  static bool _isWhitespaceCodeUnit(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C;

  static bool _hasNonWhitespace(String s) {
    final len = s.length;
    for (var i = 0; i < len; i++) {
      if (!_isWhitespaceCodeUnit(s.codeUnitAt(i))) return true;
    }
    return false;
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

  String _trimmedArgs() {
    if (_argsTrimmedComputed) return _cachedArgsTrimmed;
    _argsTrimmedComputed = true;
    return _cachedArgsTrimmed = widget.item.arguments.trim();
  }

  ({bool valid, Object? value}) _decodedArgs() {
    if (_decodedArgsComputed) {
      return (valid: _decodedArgsValid, value: _cachedDecodedArgs);
    }
    _decodedArgsComputed = true;
    if (widget.item.status == ToolStatus.streaming) {
      _decodedArgsValid = false;
      _cachedDecodedArgs = null;
      return (valid: false, value: null);
    }
    final raw = _trimmedArgs();
    if (!_looksLikeCompleteJson(raw)) {
      _decodedArgsValid = false;
      _cachedDecodedArgs = null;
      return (valid: false, value: null);
    }
    try {
      _cachedDecodedArgs = jsonDecode(raw);
      _decodedArgsValid = true;
    } catch (_) {
      _cachedDecodedArgs = null;
      _decodedArgsValid = false;
    }
    return (valid: _decodedArgsValid, value: _cachedDecodedArgs);
  }

  void _syncArgumentsCache() {
    final source = widget.item.arguments;
    final status = widget.item.status;
    final name = widget.item.name;
    final sameSource = identical(source, _cachedArgsSource) || source == _cachedArgsSource;
    if (sameSource && status == _cachedArgsStatus && name == _cachedToolName) {
      return;
    }
    final wasStreaming = _cachedArgsStatus == ToolStatus.streaming;
    final isStreaming = status == ToolStatus.streaming;

    _cachedArgsSource = source;
    _cachedArgsStatus = status;
    _cachedToolName = name;

    if (!sameSource || wasStreaming != isStreaming) {
      _cachedArgsTrimmed = '';
      _argsTrimmedComputed = false;
      _cachedPrettyArgs = null;
      _decodedArgsComputed = false;
      _decodedArgsValid = false;
      _cachedDecodedArgs = null;
      _cachedArgsDiff = null;
      _argsDiffComputed = false;
    } else {
      // Only toolName changed; keep decoded JSON/prettyArgs and re-check diff detection.
      _cachedArgsDiff = null;
      _argsDiffComputed = false;
    }

    _hasArgs = _hasNonWhitespace(source);
    if (!_hasArgs) {
      _cachedPreview = '';
      return;
    }
    // Streaming path stays strictly O(1): slices first 256 non-whitespace chars
    // without trimming or decoding a potentially 50 KB in-flight patch.
    if (isStreaming) {
      _cachedPreview = _singleLine(source);
      return;
    }
    _cachedPreview = _computeArgumentPreview();
  }

  String _trimmedResult() {
    if (_resultTrimmedComputed) return _cachedResultTrimmed;
    _resultTrimmedComputed = true;
    return _cachedResultTrimmed = _hasResult ? widget.item.resultText.trim() : '';
  }

  void _syncResultCache() {
    final result = widget.item.resultText;
    final name = widget.item.name;
    final sameResult = identical(result, _cachedResultSource) || result == _cachedResultSource;
    if (sameResult && name == _cachedResultToolName) {
      return;
    }
    if (!sameResult) {
      _cachedResultSource = result;
      _cachedResultTrimmed = '';
      _resultTrimmedComputed = false;
      _hasResult = _hasNonWhitespace(result);
    }
    _cachedResultToolName = name;
    _cachedResultDiff = null;
    _resultDiffComputed = false;
  }

  ParsedUnifiedDiff? _argsDiff() {
    if (_argsDiffComputed) return _cachedArgsDiff;
    _argsDiffComputed = true;
    if (!_hasArgs || widget.item.status == ToolStatus.streaming) {
      return _cachedArgsDiff = null;
    }
    final raw = _trimmedArgs();
    final direct = ParsedUnifiedDiff.tryParse(raw, toolName: widget.item.name);
    if (direct != null) {
      return _cachedArgsDiff = direct;
    }
    final decoded = _decodedArgs();
    final decodedValue = decoded.value;
    if (decoded.valid && decodedValue is Map<Object?, Object?>) {
      for (final key in _diffArgKeys) {
        final value = decodedValue[key];
        if (value is String && value.contains('\n')) {
          final parsed = ParsedUnifiedDiff.tryParse(value, toolName: widget.item.name);
          if (parsed != null) {
            return _cachedArgsDiff = parsed;
          }
        }
      }
    }
    return _cachedArgsDiff = null;
  }

  ParsedUnifiedDiff? _resultDiff() {
    if (_resultDiffComputed) return _cachedResultDiff;
    _resultDiffComputed = true;
    if (!_hasResult) {
      return _cachedResultDiff = null;
    }
    return _cachedResultDiff = ParsedUnifiedDiff.tryParse(
      widget.item.resultText,
      toolName: widget.item.name,
    );
  }

  String _computeArgumentPreview() {
    final raw = widget.item.arguments;
    if (raw.length > _kMaxPreviewDecodeChars) {
      // Avoid running full jsonDecode on huge payloads for a 1-line collapsed preview.
      final prefixEnd = raw.length < _kLargePreviewPrefixScanChars ? raw.length : _kLargePreviewPrefixScanChars;
      final prefix = raw.substring(0, prefixEnd);
      String? bestValue;
      var bestRank = _preferredPreviewKeys.length;
      for (final match in _prefixStringFieldPattern.allMatches(prefix)) {
        final key = match.group(1);
        final val = match.group(2);
        if (key == null || val == null) continue;
        final rank = _preferredPreviewKeys.indexOf(key);
        if (rank >= 0 && rank < bestRank && _hasNonWhitespace(val)) {
          bestRank = rank;
          bestValue = val;
          if (rank == 0) break;
        }
      }
      if (bestValue != null) {
        return _singleLine(bestValue.replaceAll(r'\"', '"').replaceAll(r'\\', r'\'));
      }
      return _singleLine(raw);
    }
    final decoded = _decodedArgs();
    final decodedValue = decoded.value;
    if (decoded.valid && decodedValue is Map<Object?, Object?>) {
      for (final key in _preferredPreviewKeys) {
        final val = decodedValue[key];
        if (val is String && _hasNonWhitespace(val)) {
          return _singleLine(val);
        }
      }
      for (final entry in decodedValue.entries) {
        final val = entry.value;
        if (val is String && _hasNonWhitespace(val)) {
          return '${entry.key}: ${_singleLine(val)}';
        }
      }
    }
    return _singleLine(raw);
  }

  String _singleLine(String value) {
    final len = value.length;
    var start = 0;
    while (start < len && _isWhitespaceCodeUnit(value.codeUnitAt(start))) {
      start++;
    }
    if (start >= len) return '';
    var end = (start + _kPreviewSliceChars) < len ? (start + _kPreviewSliceChars) : len;
    if (end > start && end < len) {
      final prev = value.codeUnitAt(end - 1);
      if (prev >= 0xD800 && prev <= 0xDBFF) end--;
    }
    final slice = (start == 0 && end == len) ? value : value.substring(start, end);
    return slice.replaceAll(_wsRegex, ' ').trim();
  }

  String _prettyArgs() {
    final cached = _cachedPrettyArgs;
    if (cached != null) return cached;
    if (!_hasArgs) {
      return _cachedPrettyArgs = '';
    }
    final raw = _trimmedArgs();
    if (widget.item.status == ToolStatus.streaming) {
      return _cachedPrettyArgs = raw;
    }
    final decoded = _decodedArgs();
    if (!decoded.valid) {
      return _cachedPrettyArgs = raw;
    }
    try {
      return _cachedPrettyArgs = _prettyJson.convert(decoded.value);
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
    final result = _trimmedResult();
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

  Widget _buildPlainOutputBox(String text, {required double maxHeight, required TextStyle style}) {
    if (text.length > _kLargePlainTextThreshold) {
      return _LargePlainTextView(text: text, maxHeight: maxHeight, style: style);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        child: SelectableText(text, style: style),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final item = widget.item;
    final preview = _cachedPreview;
    final failureText = _formattedFailure();
    final hasFailure = failureText != null && failureText.isNotEmpty;
    final hasDetails = _hasArgs || _hasResult || hasFailure;
    final argsDiff = _expanded && _hasArgs ? _argsDiff() : null;
    final resultDiff = _expanded && _hasResult ? _resultDiff() : null;
    final args = _expanded && _hasArgs && (argsDiff == null || _showRawDiff) ? _prettyArgs() : '';
    final resultText = _expanded && _hasResult ? _trimmedResult() : '';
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              borderRadius: _expanded
                  ? const BorderRadius.vertical(top: Radius.circular(9))
                  : BorderRadius.circular(9),
              onTap: hasDetails
                  ? () => setState(() {
                      _expanded = !_expanded;
                      if (_expanded) _hasEverExpanded = true;
                    })
                  : null,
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
            if (_hasEverExpanded)
              AnimatedSize(
                duration: FeatherStyle.animMedium,
                curve: FeatherStyle.animCurve,
                alignment: Alignment.topCenter,
                child: _expanded
                    ? Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: c.codeBg,
                          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(9)),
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
                            if (_hasArgs && ((argsDiff != null && !_showRawDiff) || args.isNotEmpty)) ...[
                              const SizedBox(height: 6),
                              Text(
                                argsDiff != null && !_showRawDiff ? 'Patch' : 'Arguments',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.inkMuted),
                              ),
                              const SizedBox(height: 4),
                              if (argsDiff != null && !_showRawDiff)
                                _UnifiedDiffView(diff: argsDiff)
                              else
                                _buildPlainOutputBox(
                                  args,
                                  maxHeight: 160,
                                  style: FeatherStyle.mono(fontSize: 12, height: 1.45, color: c.ink),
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
                                _buildPlainOutputBox(
                                  resultText,
                                  maxHeight: 220,
                                  style: FeatherStyle.mono(
                                    fontSize: 12,
                                    height: 1.45,
                                    color: isErrorStatus && !hasFailure ? c.danger : c.inkSecondary,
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

class _DiffLineStyles {
  _DiffLineStyles(FeatherColors c)
    : addedBg = c.success.withValues(alpha: 0.12),
      removedBg = c.danger.withValues(alpha: 0.12),
      hunkBg = c.accent.withValues(alpha: 0.10),
      metaBg = c.surface,
      addedPrefix = FeatherStyle.mono(
        fontSize: 11.5,
        height: 1.45,
        fontWeight: FontWeight.w700,
        color: c.success,
      ),
      removedPrefix = FeatherStyle.mono(
        fontSize: 11.5,
        height: 1.45,
        fontWeight: FontWeight.w700,
        color: c.danger,
      ),
      body = FeatherStyle.mono(fontSize: 11.5, height: 1.45, color: c.ink),
      hunk = FeatherStyle.mono(
        fontSize: 11.5,
        height: 1.45,
        fontWeight: FontWeight.w600,
        color: c.accent,
      ),
      meta = FeatherStyle.mono(
        fontSize: 11,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: c.inkMuted,
      ),
      context = FeatherStyle.mono(fontSize: 11.5, height: 1.45, color: c.inkSecondary);

  final Color addedBg;
  final Color removedBg;
  final Color hunkBg;
  final Color metaBg;
  final TextStyle addedPrefix;
  final TextStyle removedPrefix;
  final TextStyle body;
  final TextStyle hunk;
  final TextStyle meta;
  final TextStyle context;
}

class _UnifiedDiffView extends StatefulWidget {
  const _UnifiedDiffView({required this.diff});

  static const int _kCompactLineThreshold = 12;
  static const int _kMaxMeasuredLineChars = 512;

  final ParsedUnifiedDiff diff;

  @override
  State<_UnifiedDiffView> createState() => _UnifiedDiffViewState();
}

class _UnifiedDiffViewState extends State<_UnifiedDiffView> {
  static final TextStyle _measureStyle = FeatherStyle.mono(
    fontSize: 11.5,
    height: 1.45,
    fontWeight: FontWeight.w700,
  );

  String _longestLine = '';
  double? _cachedWidth;
  double? _cachedScale;
  FeatherColors? _cachedStyleColors;
  _DiffLineStyles? _cachedStyles;

  @override
  void initState() {
    super.initState();
    _syncLongestLine();
  }

  @override
  void didUpdateWidget(_UnifiedDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.diff, widget.diff)) {
      _syncLongestLine();
      _cachedWidth = null;
      _cachedScale = null;
    }
  }

  static String _safePrefix(String s, int maxChars) {
    if (s.length <= maxChars) return s;
    var end = maxChars;
    final prev = s.codeUnitAt(end - 1);
    if (prev >= 0xD800 && prev <= 0xDBFF) end--;
    return s.substring(0, end);
  }

  static String _clampDisplayLine(String text, {int maxChars = _UnifiedDiffView._kMaxMeasuredLineChars}) {
    if (text.length <= maxChars) return text;
    return '${_safePrefix(text, maxChars - 1)}…';
  }

  void _syncLongestLine() {
    var best = '';
    var bestUnits = 0;
    const cap = _UnifiedDiffView._kMaxMeasuredLineChars;
    for (final line in widget.diff.lines) {
      final text = line.text;
      final scanLen = math.min(text.length, cap);
      var units = 0;
      for (var i = 0; i < scanLen; i++) {
        units += text.codeUnitAt(i) > 0xFF ? 2 : 1;
      }
      if (units > bestUnits) {
        bestUnits = units;
        best = text.length > cap ? _clampDisplayLine(text, maxChars: cap) : text;
        if (bestUnits >= cap * 2) break;
      }
    }
    _longestLine = best;
  }

  _DiffLineStyles _stylesFor(FeatherColors c) {
    final existing = _cachedStyles;
    if (existing != null && identical(_cachedStyleColors, c)) {
      return existing;
    }
    _cachedStyleColors = c;
    return _cachedStyles = _DiffLineStyles(c);
  }

  double _measureContentWidth(TextScaler textScaler) {
    final scale = textScaler.scale(14.0) / 14.0;
    if (_cachedWidth != null && _cachedScale == scale) {
      return _cachedWidth!;
    }
    if (_longestLine.isEmpty) {
      _cachedScale = scale;
      return _cachedWidth = 0.0;
    }
    final painter = TextPainter(
      text: TextSpan(text: _longestLine, style: _measureStyle),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final measured = painter.width + 28.0;
    painter.dispose();
    _cachedScale = scale;
    return _cachedWidth = measured;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final styles = _stylesFor(c);
    final total = widget.diff.lines.length;
    final compact = total <= _UnifiedDiffView._kCompactLineThreshold;
    final textScaler = MediaQuery.textScalerOf(context);
    final measuredWidth = _measureContentWidth(textScaler);
    final itemExtent = (textScaler.scale(11.5) * 1.45 + 5.0).ceilToDouble();

    return Container(
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border, width: 1),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final viewportWidth = constraints.hasBoundedWidth ? constraints.maxWidth : 280.0;
            final contentWidth = math.max(viewportWidth, measuredWidth);
            final listView = SelectionArea(
              child: ListView.builder(
                primary: false,
                shrinkWrap: compact,
                padding: EdgeInsets.zero,
                itemExtent: itemExtent,
                itemCount: total,
                itemBuilder: (context, index) => _buildLine(styles, widget.diff.lines[index]),
              ),
            );
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: compact
                  ? ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: 240,
                        minWidth: contentWidth,
                        maxWidth: contentWidth,
                      ),
                      child: listView,
                    )
                  : SizedBox(
                      height: 240,
                      width: contentWidth,
                      child: listView,
                    ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildLine(_DiffLineStyles styles, UnifiedDiffLine line) {
    switch (line.kind) {
      case DiffLineKind.added:
        final rawBody = line.text.length > 1 ? line.text.substring(1) : '';
        final body = _clampDisplayLine(rawBody, maxChars: _UnifiedDiffView._kMaxMeasuredLineChars - 1);
        return Container(
          width: double.infinity,
          alignment: Alignment.centerLeft,
          color: styles.addedBg,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '+', style: styles.addedPrefix),
                TextSpan(text: body, style: styles.body),
              ],
            ),
            maxLines: 1,
            softWrap: false,
          ),
        );
      case DiffLineKind.removed:
        final rawBody = line.text.length > 1 ? line.text.substring(1) : '';
        final body = _clampDisplayLine(rawBody, maxChars: _UnifiedDiffView._kMaxMeasuredLineChars - 1);
        return Container(
          width: double.infinity,
          alignment: Alignment.centerLeft,
          color: styles.removedBg,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '-', style: styles.removedPrefix),
                TextSpan(text: body, style: styles.body),
              ],
            ),
            maxLines: 1,
            softWrap: false,
          ),
        );
      case DiffLineKind.hunk:
        return Container(
          width: double.infinity,
          alignment: Alignment.centerLeft,
          color: styles.hunkBg,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            _clampDisplayLine(line.text),
            maxLines: 1,
            softWrap: false,
            style: styles.hunk,
          ),
        );
      case DiffLineKind.meta:
        return Container(
          width: double.infinity,
          alignment: Alignment.centerLeft,
          color: styles.metaBg,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            _clampDisplayLine(line.text),
            maxLines: 1,
            softWrap: false,
            style: styles.meta,
          ),
        );
      case DiffLineKind.context:
        final display = line.text.isEmpty ? ' ' : _clampDisplayLine(line.text);
        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              display,
              maxLines: 1,
              softWrap: false,
              style: styles.context,
            ),
          ),
        );
    }
  }
}

/// Virtualized chunked text viewer for very large (>32 KB) plain tool outputs
/// so expanding a 200 KB log never blocks the UI thread in a single TextPainter.
class _LargePlainTextView extends StatefulWidget {
  const _LargePlainTextView({
    required this.text,
    required this.maxHeight,
    required this.style,
  });

  final String text;
  final double maxHeight;
  final TextStyle style;

  @override
  State<_LargePlainTextView> createState() => _LargePlainTextViewState();
}

class _LargePlainTextViewState extends State<_LargePlainTextView> {
  static const int _kTargetChunkChars = 4096;

  List<({int start, int end})> _chunks = const [];

  @override
  void initState() {
    super.initState();
    _indexChunks();
  }

  @override
  void didUpdateWidget(_LargePlainTextView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.text, widget.text) && oldWidget.text != widget.text) {
      _indexChunks();
    }
  }

  void _indexChunks() {
    final text = widget.text;
    final len = text.length;
    if (len == 0) {
      _chunks = const [];
      return;
    }
    final out = <({int start, int end})>[];
    var pos = 0;
    while (pos < len) {
      var target = pos + _kTargetChunkChars;
      if (target >= len) {
        out.add((start: pos, end: len));
        break;
      }
      final nl = text.indexOf('\n', target);
      if (nl >= 0 && nl - pos <= _kTargetChunkChars * 2) {
        out.add((start: pos, end: nl));
        pos = nl + 1;
      } else {
        if (target > pos && target < len) {
          final prev = text.codeUnitAt(target - 1);
          if (prev >= 0xD800 && prev <= 0xDBFF) target--;
        }
        out.add((start: pos, end: target));
        pos = target;
      }
    }
    _chunks = out;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.maxHeight,
      child: SelectionArea(
        child: ListView.builder(
          primary: false,
          padding: EdgeInsets.zero,
          itemCount: _chunks.length,
          itemBuilder: (context, index) {
            final chunk = _chunks[index];
            return Text(
              widget.text.substring(chunk.start, chunk.end),
              style: widget.style,
            );
          },
        ),
      ),
    );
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
