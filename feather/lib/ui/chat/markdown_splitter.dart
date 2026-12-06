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
  int _prevSourceLen = 0;
  bool _prevHadCarriageReturn = false;

  List<String> _result = const [];
  List<_Segment> _segments = const [];

  /// Prefix of [_source] up to its second-to-last segment. Unchanged prefix
  /// segments are reused directly without re-scanning on streaming appends.
  String _settled = '';

  /// Cached segment-walk state after processing the first
  /// [_cachedPrefixSegmentCount] settled segments so streaming ticks only walk
  /// the live tail segments in O(1) amortized time.
  int _cachedPrefixSegmentCount = 0;
  List<int> _cachedPrefixStarts = const [];
  _Run _cachedPrefixRun = _Run();
  bool _cachedPrefixHasDefinitions = false;

  List<int> _starts = const [];
  List<String> _blocks = const [];

  /// Splits [source] into safe Markdown blocks, preserving identical [String]
  /// instances for unchanged settled blocks across calls.
  List<String> update(String source) {
    if (identical(source, _source)) return _result;

    final prevSource = _source;
    final canReuseSettled = _segments.length >= 3 && source.startsWith(_settled);
    final isAppend = prevSource != null &&
        source.length >= _prevSourceLen &&
        (canReuseSettled
            ? _regionEquals(source, prevSource, _settled.length, _prevSourceLen)
            : (_settled.isEmpty && source.startsWith(prevSource)));

    final bool hasCarriageReturn;
    if (isAppend) {
      hasCarriageReturn = _prevHadCarriageReturn || source.indexOf('\r', _prevSourceLen) >= 0;
    } else if (canReuseSettled) {
      hasCarriageReturn = source.indexOf('\r', _settled.length) >= 0;
    } else {
      hasCarriageReturn = source.contains('\r');
    }

    _source = source;
    if (source.length < minBlockLength || hasCarriageReturn) {
      _reset();
      _prevSourceLen = source.length;
      _prevHadCarriageReturn = hasCarriageReturn;
      return _result = [source];
    }

    // O(1) inline streaming fast-path: when appending plain inline tokens onto
    // an already-started last block (no newline or Markdown boundary trigger
    // characters in the newly appended slice), no segment boundary or earlier
    // block can change—only the final block tail string extends.
    if (isAppend &&
        _blocks.length >= 2 &&
        _segments.length >= 3 &&
        _prevSourceLen > _segments.last.start &&
        _isPlainInlineDelta(source, _prevSourceLen, source.length) &&
        source.indexOf('\n', _segments.last.start) >= 0 &&
        source.indexOf('\n', _segments.last.start) < _prevSourceLen) {
      _prevSourceLen = source.length;
      final updated = List<String>.of(_blocks);
      updated[updated.length - 1] = source.substring(_starts.last);
      _blocks = updated;
      return _result = updated;
    }

    final keep = canReuseSettled ? _segments.length - 2 : 0;
    final from = keep == 0 ? 0 : _segments[keep].start;
    final prevPenultimate = keep < _segments.length ? _segments[keep] : null;
    final prevLast = keep + 1 < _segments.length ? _segments[keep + 1] : null;
    final List<_Segment> segments;
    if (keep > 0) {
      _segments.length = keep;
      segments = _segments;
    } else {
      segments = <_Segment>[];
    }
    final tail = from == 0 ? source : source.substring(from);

    var at = 0;
    var tailIndex = 0;
    for (final text in splitStreamSegments(tail, html: html)) {
      final found = tail.indexOf(text, at);
      if (found < 0) {
        _reset();
        _prevSourceLen = source.length;
        _prevHadCarriageReturn = false;
        return _result = [source];
      }
      at = found + text.length;
      final absStart = from + found;
      if (tailIndex == 0 && prevPenultimate != null && prevPenultimate.start == absStart && prevPenultimate.text == text) {
        segments.add(prevPenultimate);
      } else if (tailIndex == 1 && prevLast != null && prevLast.start == absStart && prevLast.text == text) {
        segments.add(prevLast);
      } else {
        segments.add(_Segment(text, absStart, html));
      }
      tailIndex++;
    }
    _segments = segments;
    if (segments.isEmpty) {
      _reset();
      _prevSourceLen = source.length;
      _prevHadCarriageReturn = false;
      return _result = [source];
    }

    final nextSettledCount = segments.length >= 3 ? segments.length - 2 : 0;
    final open = nextSettledCount > 0 ? segments[nextSettledCount].start : 0;
    if (keep == 0 || open != from) {
      _settled = source.substring(0, open);
    }

    final List<int> starts;
    _Run run;
    bool hasDefinitions;
    final int startIndex;

    if (keep > 0 && keep == _cachedPrefixSegmentCount) {
      starts = List<int>.of(_cachedPrefixStarts);
      run = _cachedPrefixRun.clone();
      hasDefinitions = _cachedPrefixHasDefinitions;
      startIndex = keep;
    } else {
      starts = <int>[0];
      run = _Run();
      hasDefinitions = false;
      startIndex = 0;
    }

    for (var i = startIndex; i < segments.length; i++) {
      final segment = segments[i];
      hasDefinitions = hasDefinitions || segment.definitions;
      if (run.started && segment.start - starts.last >= minBlockLength && run.canCutBefore(segment)) {
        starts.add(segment.start);
        run = _Run();
      }
      run.add(segment);
      if (nextSettledCount > 0 && i == nextSettledCount - 1) {
        _cachedPrefixSegmentCount = nextSettledCount;
        _cachedPrefixStarts = List<int>.of(starts);
        _cachedPrefixRun = run.clone();
        _cachedPrefixHasDefinitions = hasDefinitions;
      }
    }

    if (nextSettledCount == 0 || nextSettledCount < startIndex) {
      _clearPrefixCache();
    }

    _prevSourceLen = source.length;
    _prevHadCarriageReturn = false;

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

  static bool _isPlainInlineDelta(String s, int start, int end) {
    for (var i = start; i < end; i++) {
      switch (s.codeUnitAt(i)) {
        case 0x0A: // \n
        case 0x0D: // \r
        case 0x3A: // :
        case 0x7C: // |
        case 0x3C: // <
        case 0x60: // `
        case 0x7E: // ~
        case 0x24: // $
        case 0x5C: // \
          return false;
      }
    }
    return true;
  }

  static bool _regionEquals(String a, String b, int start, int end) {
    for (var i = start; i < end; i++) {
      if (a.codeUnitAt(i) != b.codeUnitAt(i)) return false;
    }
    return true;
  }

  void _clearPrefixCache() {
    _cachedPrefixSegmentCount = 0;
    _cachedPrefixStarts = const [];
    _cachedPrefixRun = _Run();
    _cachedPrefixHasDefinitions = false;
  }

  void _reset() {
    _prevSourceLen = 0;
    _prevHadCarriageReturn = false;
    _segments = const [];
    _settled = '';
    _clearPrefixCache();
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

  _Run clone() => _Run()
    ..started = started
    ..content = content
    ..mathDepth = mathDepth
    ..displayDollars = displayDollars
    ..detailsDepth = detailsDepth
    ..last = last;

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
  _Segment(this.text, this.start, MarkdownHtml html) {
    final mayHaveFence = text.contains('`') || text.contains('~');
    final opening = mayHaveFence ? _fenceOpen.firstMatch(text) : null;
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
        if (line.contains(open[0])) {
          final close = _fenceClose.firstMatch(line)?.group(1);
          if (close != null && close[0] == open[0] && close.length >= open.length) {
            fenceRun = null;
            endsWithFence = i == lines.length - 1;
          }
        }
        continue;
      }

      if (mayHaveFence) {
        final fence = i == 0 ? opening : ((line.contains('`') || line.contains('~')) ? _fenceOpen.firstMatch(line) : null);
        if (fence != null) {
          fenceRun = fence.group(1);
          continue;
        }
      }

      if (!hasList && _mightStartList(line) && _listLine.hasMatch(line)) hasList = true;
      if (!table && line.contains('|') && _delimiterRow.hasMatch(line)) table = true;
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
      opensList = _mightStartList(first) && _listLine.hasMatch(first);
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

  final String text;
  final int start;

  static bool _mightStartList(String line) {
    var i = 0;
    final len = line.length;
    while (i < len) {
      final c = line.codeUnitAt(i);
      if (c != 0x20 && c != 0x09) {
        return c == 0x2D || c == 0x2A || c == 0x2B || (c >= 0x30 && c <= 0x39);
      }
      i++;
    }
    return false;
  }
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
