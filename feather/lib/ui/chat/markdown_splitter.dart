import 'package:gpt_markdown/gpt_markdown.dart' show MarkdownDefinitions, MarkdownHtml, splitStreamSegments;

/// Incrementally splits long or streaming Markdown into independently-rendered
/// blocks so settled prefix blocks preserve exact `String` object identity and
/// skip re-parsing and re-rendering on subsequent streaming deltas.
///
/// Cuts are strictly a safe subset of `gpt_markdown`'s own segment boundaries
/// ([splitStreamSegments]):
/// - never shorter than [minBlockLength] before opening a new block;
/// - never inside fenced code blocks, display math (`\[...\]`, `$$`), HTML
///   comments, or `<details>` sections;
/// - never between list items or before indented continuation lines;
/// - never adjacent to tables, blockquotes, images, inline math, or inline HTML
///   that may draw to block edges;
/// - never when any segment contains link reference or footnote definitions.
class FeatherMarkdownSplitter {
  FeatherMarkdownSplitter({
    this.minBlockLength = 1600,
    MarkdownHtml? html,
  }) : html = html ?? MarkdownHtml.defaults;

  final int minBlockLength;
  final MarkdownHtml html;

  String? _source;
  List<String> _result = const [];
  List<_Segment> _segments = const [];

  /// Prefix of [_source] up to its second-to-last segment. Unchanged prefix
  /// segments are reused directly without re-scanning on streaming appends.
  String _settled = '';

  List<int> _starts = const [];
  List<String> _blocks = const [];

  /// Splits [source] into safe Markdown blocks, preserving identical [String]
  /// instances for unchanged settled blocks across calls.
  List<String> update(String source) {
    if (identical(source, _source)) return _result;
    _source = source;
    if (source.length < minBlockLength || source.contains('\r')) {
      _reset();
      return _result = [source];
    }

    var keep = 0;
    if (_segments.length >= 3 && source.startsWith(_settled)) {
      keep = _segments.length - 2;
    }
    final from = keep == 0 ? 0 : _segments[keep].start;
    final segments = _segments.sublist(0, keep);
    final tail = from == 0 ? source : source.substring(from);

    var at = 0;
    for (final text in splitStreamSegments(tail, html: html)) {
      final found = tail.indexOf(text, at);
      if (found < 0) {
        _reset();
        return _result = [source];
      }
      at = found + text.length;
      segments.add(_Segment(text, from + found, html));
    }
    _segments = segments;
    if (segments.isEmpty) {
      _reset();
      return _result = [source];
    }

    final open = segments.length >= 3 ? segments[segments.length - 2].start : 0;
    if (keep == 0 || open != from) {
      _settled = source.substring(0, open);
    }

    final starts = <int>[0];
    var run = _Run();
    var hasDefinitions = false;
    for (final segment in segments) {
      hasDefinitions = hasDefinitions || segment.definitions;
      if (run.started && segment.start - starts.last >= minBlockLength && run.canCutBefore(segment)) {
        starts.add(segment.start);
        run = _Run();
      }
      run.add(segment);
    }

    if (hasDefinitions || starts.length < 2) {
      _starts = const [];
      _blocks = const [];
      return _result = [source];
    }

    final blocks = <String>[];
    for (var i = 0; i < starts.length; i++) {
      final start = starts[i];
      final end = i + 1 < starts.length ? starts[i + 1] : source.length;
      final same = i + 1 < starts.length && end <= from && i + 1 < _starts.length;
      blocks.add(
        same && _starts[i] == start && _starts[i + 1] == end
            ? _blocks[i]
            : source.substring(start, end),
      );
    }
    _starts = starts;
    _blocks = blocks;
    return _result = blocks;
  }

  void _reset() {
    _segments = const [];
    _settled = '';
    _starts = const [];
    _blocks = const [];
  }
}

class _Run {
  bool started = false;
  bool content = false;
  int mathDepth = 0;
  int displayDollars = 0;
  int detailsDepth = 0;
  _Segment? last;

  void add(_Segment segment) {
    started = true;
    content = content || segment.content;
    mathDepth += segment.mathDepth;
    displayDollars += segment.displayDollars;
    detailsDepth += segment.detailsDepth;
    last = segment;
  }

  bool canCutBefore(_Segment next) {
    final end = last;
    return end != null &&
        content &&
        end.safeEnd &&
        next.safeStart &&
        mathDepth <= 0 &&
        displayDollars.isEven &&
        detailsDepth <= 0 &&
        !(next.opensList && end.hasList);
  }
}

class _Segment {
  _Segment(String text, this.start, MarkdownHtml html) {
    final opening = _fenceOpen.firstMatch(text);
    final run = opening?.group(1);
    // An unclosed streaming fence cannot contain a matching closing run; only
    // scan its opening line instead of splitting potentially thousands of lines.
    final List<String> lines;
    if (run != null && text.indexOf(run, opening!.end) < 0) {
      final end = text.indexOf('\n');
      lines = [end < 0 ? text : text.substring(0, end)];
    } else {
      lines = text.split('\n');
    }

    String? fenceRun;
    var endsWithFence = false;
    var table = false;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final open = fenceRun;
      if (open != null) {
        final close = _fenceClose.firstMatch(line)?.group(1);
        if (close != null && close[0] == open[0] && close.length >= open.length) {
          fenceRun = null;
          endsWithFence = i == lines.length - 1;
        }
        continue;
      }

      final fence = i == 0 ? opening : _fenceOpen.firstMatch(line);
      if (fence != null) {
        fenceRun = fence.group(1);
        continue;
      }

      if (_listLine.hasMatch(line)) hasList = true;
      if (line.contains('|') && _delimiterRow.hasMatch(line)) table = true;
      if (line.contains(r'\')) {
        mathDepth += r'\['.allMatches(line).length - r'\]'.allMatches(line).length;
      }
      if (line.contains(r'$$')) {
        displayDollars += r'$$'.allMatches(line).length;
      }
      if (line.contains('<')) {
        final lower = line.toLowerCase();
        detailsDepth += '<details'.allMatches(lower).length - '</details'.allMatches(lower).length;
      }
    }

    final first = lines.first;
    if (first.isEmpty) {
      content = false;
      opensList = false;
      safeStart = false;
    } else {
      final head = first.codeUnitAt(0);
      content = head != _openBracket && head != _lessThan;
      opensList = _listLine.hasMatch(first);
      if (table || _edgeChars.contains(head) || _reachesEdge(first)) {
        safeStart = false;
      }
    }

    if (fenceRun != null || table) {
      safeEnd = false;
    } else if (endsWithFence) {
      safeEnd = true;
    } else {
      final last = lines.last.trimLeft();
      safeEnd =
          last.isNotEmpty &&
          !_edgeChars.contains(last.codeUnitAt(0)) &&
          !_reachesEdge(last) &&
          !last.endsWith(r'\]') &&
          !last.contains(r'$$');
    }

    definitions = text.contains(']:') && !MarkdownDefinitions.collect(text, html: html).isEmpty;
  }

  final int start;
  late final bool content;
  bool safeStart = true;
  late final bool safeEnd;
  late final bool opensList;
  bool hasList = false;
  late final bool definitions;
  int mathDepth = 0;
  int displayDollars = 0;
  int detailsDepth = 0;

  static bool _reachesEdge(String line) =>
      line.contains('![') || line.contains(r'\(') || (line.contains('<') && _tag.hasMatch(line));

  static final RegExp _tag = RegExp('<[A-Za-z/!]');

  static const int _openBracket = 0x5B;
  static const int _lessThan = 0x3C;

  /// Leading characters that either belong to a block above (indentation) or
  /// render elements reaching block edges (tables, quotes, HTML, images,
  /// reference definitions, math).
  static const Set<int> _edgeChars = {0x20, 0x09, 0x7C, 0x3E, 0x3C, 0x21, 0x5B, 0x5C, 0x24};

  static final RegExp _fenceOpen = RegExp(r'^[ \t]*(?:>[ \t]?)*[ \t]*(`{3,}|~{3,})[ \t]*([^`\s]*)');
  static final RegExp _fenceClose = RegExp(r'^[ \t]*(?:>[ \t]?)*[ \t]*(`{3,}|~{3,})[ \t]*$');
  static final RegExp _listLine = RegExp(r'^[ \t]*(?:[-*+]|\d{1,9}[.)])(?:[ \t]|$)');
  static final RegExp _delimiterRow = RegExp(r'^[ \t>]*\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$');
}
