import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/shell.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../theme/feather_theme.dart';
import 'code_fullscreen_sheet.dart';
import 'markdown_splitter.dart';

const int _kHighlightMaxChars = 16000;
const int _kStreamingPlainCodeThreshold = 200;
const Duration _kStreamingHighlightCooldown = Duration(milliseconds: 200);
const int _kInlineCodeFoldLineLimit = 80;
const int _kInlineCodePreviewLines = 40;
const int _kInlineCodeChunkLines = 40;

/// Lazily-populated 21-language highlighter keeping startup and AOT size lean.
final Highlight _highlight = Highlight();
final Set<String> _loadedLanguages = <String>{};

final Map<String, Mode Function()> _languageLoaders = {
  'bash': () => langBash,
  'c': () => langC,
  'cpp': () => langCpp,
  'css': () => langCss,
  'dart': () => langDart,
  'diff': () => langDiff,
  'dockerfile': () => langDockerfile,
  'go': () => langGo,
  'java': () => langJava,
  'javascript': () => langJavascript,
  'json': () => langJson,
  'kotlin': () => langKotlin,
  'markdown': () => langMarkdown,
  'python': () => langPython,
  'rust': () => langRust,
  'shell': () => langShell,
  'sql': () => langSql,
  'swift': () => langSwift,
  'typescript': () => langTypescript,
  'xml': () => langXml,
  'yaml': () => langYaml,
};

const Map<String, List<String>> _languageSubDeps = {
  'shell': ['bash'],
  'markdown': ['xml'],
  'xml': ['css', 'javascript'],
};

bool _ensureLanguageRegistered(String lang) {
  if (_loadedLanguages.contains(lang)) return true;
  final loader = _languageLoaders[lang];
  if (loader == null) return false;
  _loadedLanguages.add(lang);
  final deps = _languageSubDeps[lang];
  if (deps != null) {
    for (final dep in deps) {
      _ensureLanguageRegistered(dep);
    }
  }
  _highlight.registerLanguage(lang, loader());
  return true;
}

const Map<String, String> _languageAliases = {
  'sh': 'bash',
  'zsh': 'bash',
  'console': 'shell',
  'js': 'javascript',
  'jsx': 'javascript',
  'mjs': 'javascript',
  'ts': 'typescript',
  'tsx': 'typescript',
  'py': 'python',
  'rs': 'rust',
  'kt': 'kotlin',
  'kts': 'kotlin',
  'md': 'markdown',
  'yml': 'yaml',
  'html': 'xml',
  'htm': 'xml',
  'svg': 'xml',
  'c++': 'cpp',
  'cc': 'cpp',
  'h': 'c',
  'hpp': 'cpp',
  'docker': 'dockerfile',
  'patch': 'diff',
  'jsonc': 'json',
};

const Map<String, TextStyle> _lightSyntax = {
  'root': TextStyle(color: Color(0xFF0F172A)),
  'keyword': TextStyle(color: Color(0xFF6A499B)),
  'doctag': TextStyle(color: Color(0xFF6A499B)),
  'selector-tag': TextStyle(color: Color(0xFF6A499B)),
  'name': TextStyle(color: Color(0xFF6A499B)),
  'string': TextStyle(color: Color(0xFF28693B)),
  'regexp': TextStyle(color: Color(0xFF28693B)),
  'number': TextStyle(color: Color(0xFF9A5016)),
  'literal': TextStyle(color: Color(0xFF9A5016)),
  'comment': TextStyle(color: Color(0xFF64748B), fontStyle: FontStyle.italic),
  'quote': TextStyle(color: Color(0xFF64748B), fontStyle: FontStyle.italic),
  'title': TextStyle(color: Color(0xFF2B52A3)),
  'title.function_': TextStyle(color: Color(0xFF2B52A3)),
  'function': TextStyle(color: Color(0xFF2B52A3)),
  'type': TextStyle(color: Color(0xFF0A6B74)),
  'built_in': TextStyle(color: Color(0xFF0A6B74)),
  'title.class_': TextStyle(color: Color(0xFF0A6B74)),
  'attr': TextStyle(color: Color(0xFF9A3E4A)),
  'attribute': TextStyle(color: Color(0xFF9A3E4A)),
  'property': TextStyle(color: Color(0xFF9A3E4A)),
  'meta': TextStyle(color: Color(0xFF725E3F)),
  'operator': TextStyle(color: Color(0xFF475569)),
  'punctuation': TextStyle(color: Color(0xFF475569)),
  'addition': TextStyle(color: Color(0xFF15803D), backgroundColor: Color(0xFFDCFCE7)),
  'deletion': TextStyle(color: Color(0xFFB91C1C), backgroundColor: Color(0xFFFEE2E2)),
  'emphasis': TextStyle(fontStyle: FontStyle.italic),
  'strong': TextStyle(fontWeight: FontWeight.w600),
};

const Map<String, TextStyle> _darkSyntax = {
  'root': TextStyle(color: Color(0xFFF1F5F9)),
  'keyword': TextStyle(color: Color(0xFFC4B5FD)),
  'doctag': TextStyle(color: Color(0xFFC4B5FD)),
  'selector-tag': TextStyle(color: Color(0xFFC4B5FD)),
  'name': TextStyle(color: Color(0xFFC4B5FD)),
  'string': TextStyle(color: Color(0xFF86EFAC)),
  'regexp': TextStyle(color: Color(0xFF86EFAC)),
  'number': TextStyle(color: Color(0xFFFDBA74)),
  'literal': TextStyle(color: Color(0xFFFDBA74)),
  'comment': TextStyle(color: Color(0xFF7B879B), fontStyle: FontStyle.italic),
  'quote': TextStyle(color: Color(0xFF7B879B), fontStyle: FontStyle.italic),
  'title': TextStyle(color: Color(0xFF93C5FD)),
  'title.function_': TextStyle(color: Color(0xFF93C5FD)),
  'function': TextStyle(color: Color(0xFF93C5FD)),
  'type': TextStyle(color: Color(0xFF67E8F9)),
  'built_in': TextStyle(color: Color(0xFF67E8F9)),
  'title.class_': TextStyle(color: Color(0xFF67E8F9)),
  'attr': TextStyle(color: Color(0xFFFDA4AF)),
  'attribute': TextStyle(color: Color(0xFFFDA4AF)),
  'property': TextStyle(color: Color(0xFFFDA4AF)),
  'meta': TextStyle(color: Color(0xFFD6C7A9)),
  'operator': TextStyle(color: Color(0xFF94A3B8)),
  'punctuation': TextStyle(color: Color(0xFF94A3B8)),
  'addition': TextStyle(color: Color(0xFF86EFAC), backgroundColor: Color(0xFF143120)),
  'deletion': TextStyle(color: Color(0xFFFCA5A5), backgroundColor: Color(0xFF3C1B1E)),
  'emphasis': TextStyle(fontStyle: FontStyle.italic),
  'strong': TextStyle(fontWeight: FontWeight.w600),
};

/// Flat coalescing `re_highlight` renderer that emits a depth-1 list of leaf
/// [TextSpan]s, merging adjacent runs with identical styles and resolving
/// dotted and space-separated highlight.js scopes.
class _FlatSyntaxSpanRenderer implements HighlightRenderer {
  _FlatSyntaxSpanRenderer(this._theme)
    : _scopeCache = identical(_theme, _darkSyntax)
          ? _darkScopeCache
          : (identical(_theme, _lightSyntax) ? _lightScopeCache : <String, TextStyle?>{});

  static final Map<String, TextStyle?> _lightScopeCache = <String, TextStyle?>{};
  static final Map<String, TextStyle?> _darkScopeCache = <String, TextStyle?>{};

  final Map<String, TextStyle> _theme;
  final Map<String, TextStyle?> _scopeCache;
  final List<TextStyle?> _styleStack = <TextStyle?>[];
  final List<TextSpan> _spans = <TextSpan>[];
  final StringBuffer _buffer = StringBuffer();
  TextStyle? _runStyle;
  bool _hasRun = false;

  TextStyle? _resolveDotted(String scope) {
    final exact = _theme[scope];
    if (exact != null) return exact;
    var dot = scope.lastIndexOf('.');
    while (dot > 0) {
      final match = _theme[scope.substring(0, dot)];
      if (match != null) return match;
      dot = scope.lastIndexOf('.', dot - 1);
    }
    return null;
  }

  TextStyle? _resolveScope(String? scope) {
    if (scope == null || scope.isEmpty) return null;
    if (_scopeCache.containsKey(scope)) {
      return _scopeCache[scope];
    }
    TextStyle? resolved = _theme[scope];
    if (resolved == null) {
      if (scope.contains(' ')) {
        resolved = _theme[scope.replaceAll(' ', '.')];
        if (resolved == null) {
          for (final part in scope.split(' ')) {
            if (part.isEmpty) continue;
            final match = _resolveDotted(part);
            if (match != null) {
              resolved = match;
              break;
            }
          }
        }
      } else {
        resolved = _resolveDotted(scope);
      }
    }
    _scopeCache[scope] = resolved;
    return resolved;
  }

  void _pushScope(String? scope) {
    final parent = _styleStack.isEmpty ? null : _styleStack.last;
    final resolved = _resolveScope(scope);
    if (resolved == null) {
      _styleStack.add(parent);
    } else if (parent != null && resolved.color == null) {
      _styleStack.add(parent.merge(resolved));
    } else {
      _styleStack.add(resolved);
    }
  }

  void _popScope() {
    if (_styleStack.isNotEmpty) {
      _styleStack.removeLast();
    }
  }

  @override
  void openNode(DataNode node) => _pushScope(node.scope);

  @override
  void closeNode(DataNode node) => _popScope();

  @override
  void addText(String text) {
    if (text.isEmpty) return;
    final style = _styleStack.isEmpty ? null : _styleStack.last;
    if (_hasRun && (identical(_runStyle, style) || _runStyle == style)) {
      _buffer.write(text);
      return;
    }
    if (_hasRun) {
      _flush();
    }
    _runStyle = style;
    _hasRun = true;
    _buffer.write(text);
  }

  void _flush() {
    if (!_hasRun) return;
    _spans.add(TextSpan(text: _buffer.toString(), style: _runStyle));
    _buffer.clear();
    _hasRun = false;
  }

  TextSpan? build() {
    _flush();
    if (_spans.isEmpty) return null;
    return TextSpan(children: List<TextSpan>.unmodifiable(_spans));
  }
}

/// Bounded LRU cache for syntax-highlighted code [TextSpan]s.
///
/// Keyed by record `(lang, brightness, code)` (avoiding large string-concat
/// copies per lookup) with a hard cap of [capacity] entries so scrolling and
/// widget recycling reuse highlighted spans in O(1) without unbounded growth.
abstract final class FeatherSyntaxCache {
  static const int capacity = 256;

  static final Map<(String, Brightness, String), TextSpan> _entries =
      <(String, Brightness, String), TextSpan>{};
  static final Map<(String, Brightness, String), TextSpan> _styledCache =
      <(String, Brightness, String), TextSpan>{};

  /// Live telemetry counters for [DiagnosticsController] and unit tests.
  static int hits = 0;

  static int misses = 0;

  static int get length => _entries.length;

  static const int maxHighlightChars = _kHighlightMaxChars;

  /// Clears all cached syntax-highlighted spans and fast-path inline spans.
  static void clear() {
    _entries.clear();
    _styledCache.clear();
    FeatherMarkdownFastPath.clearCache();
    hits = 0;
    misses = 0;
  }

  static (String, Brightness, String) keyFor(String lang, Brightness brightness, String code) =>
      (lang, brightness, code);

  static TextSpan? get((String, Brightness, String) key) {
    final existing = _entries.remove(key);
    if (existing == null) {
      misses++;
      return null;
    }
    hits++;
    _entries[key] = existing;
    return existing;
  }

  static void put((String, Brightness, String) key, TextSpan span) {
    _entries.remove(key);
    _entries[key] = span;
    if (_entries.length > capacity) {
      final evicted = _entries.keys.first;
      _entries.remove(evicted);
      _styledCache.remove(evicted);
    }
  }

  static TextSpan _applyBaseStyle(
    (String, Brightness, String) key,
    TextSpan tokenSpan,
    TextStyle baseStyle,
  ) {
    if (tokenSpan.style == baseStyle) return tokenSpan;
    final prevStyled = _styledCache[key];
    if (prevStyled != null &&
        prevStyled.style == baseStyle &&
        identical(prevStyled.children, tokenSpan.children) &&
        prevStyled.text == tokenSpan.text) {
      return prevStyled;
    }
    final styled = TextSpan(
      text: tokenSpan.text,
      children: tokenSpan.children,
      style: baseStyle,
    );
    _styledCache[key] = styled;
    return styled;
  }

  static TextSpan _renderTokenSpan({
    required String lang,
    required Brightness brightness,
    required String code,
  }) {
    if (!_ensureLanguageRegistered(lang)) {
      return TextSpan(text: code);
    }
    try {
      final result = _highlight.highlight(code: code, language: lang);
      final renderer = _FlatSyntaxSpanRenderer(
        brightness == Brightness.dark ? _darkSyntax : _lightSyntax,
      );
      result.render(renderer);
      return renderer.build() ?? TextSpan(text: code);
    } catch (_) {
      return TextSpan(text: code);
    }
  }

  /// Renders a style-independent syntax token span WITHOUT touching the global
  /// LRU cache or telemetry counters (used for unclosed streaming prefixes and
  /// virtualized fullscreen chunks so settled blocks are never evicted).
  static TextSpan highlightTokenSpanUncached({
    required String lang,
    required Brightness brightness,
    required String code,
  }) {
    return _renderTokenSpan(lang: lang, brightness: brightness, code: code);
  }

  /// Renders a syntax-highlighted [TextSpan] styled with [baseStyle] WITHOUT
  /// inserting into the global LRU cache.
  static TextSpan highlightUncached({
    required String lang,
    required Brightness brightness,
    required String code,
    required TextStyle baseStyle,
  }) {
    final tokenSpan = _renderTokenSpan(lang: lang, brightness: brightness, code: code);
    if (tokenSpan.style == baseStyle) return tokenSpan;
    return TextSpan(
      text: tokenSpan.text,
      children: tokenSpan.children,
      style: baseStyle,
    );
  }

  static TextSpan highlight({
    required String lang,
    required Brightness brightness,
    required String code,
    required TextStyle baseStyle,
  }) {
    final key = keyFor(lang, brightness, code);
    final cached = get(key);
    if (cached != null) return _applyBaseStyle(key, cached, baseStyle);

    // Store style-independent token spans so zooming in fullscreen never
    // leaks font size or typography into inline code blocks.
    final tokenSpan = _renderTokenSpan(lang: lang, brightness: brightness, code: code);
    put(key, tokenSpan);
    return _applyBaseStyle(key, tokenSpan, baseStyle);
  }

  /// Returns a syntax-highlighted [TextSpan] styled with [baseStyle], reusing
  /// cached style-independent token spans in O(1) when zooming font sizes.
  static TextSpan highlightWithStyle({
    required String lang,
    required Brightness brightness,
    required String code,
    required TextStyle baseStyle,
  }) {
    return highlight(
      lang: lang,
      brightness: brightness,
      code: code,
      baseStyle: baseStyle,
    );
  }

  /// Replays a synthetic scope/text event sequence through
  /// [_FlatSyntaxSpanRenderer] to unit-test parent-scope inheritance and span
  /// coalescing directly.
  @visibleForTesting
  static TextSpan? renderScopeEventsForTesting(
    List<({String? openScope, bool close, String? text})> events, {
    Brightness brightness = Brightness.dark,
  }) {
    final renderer = _FlatSyntaxSpanRenderer(
      brightness == Brightness.dark ? _darkSyntax : _lightSyntax,
    );
    for (final event in events) {
      if (event.close) {
        renderer._popScope();
      } else if (event.text != null) {
        renderer.addText(event.text!);
      } else {
        renderer._pushScope(event.openScope);
      }
    }
    return renderer.build();
  }
}

/// Two-tier native Flutter Markdown fast-path bypassing `GptMarkdown` for
/// plain prose paragraphs (Tier 0 -> `Text`) and simple inline emphasis
/// paragraphs (Tier 1 -> flat `Text.rich` with bounded 256-entry LRU cache).
///
/// Any paragraph containing inline code, links/images, LaTeX, headings, lists,
/// blockquotes, HTML, tables, non-intraword underscores, escapes, autolinks,
/// nested/unclosed delimiters, or internal single newlines falls back to
/// `GptMarkdown`.
abstract final class FeatherMarkdownFastPath {
  static const int cacheCapacity = 256;

  static const TextStyle _boldStyle = TextStyle(fontWeight: FontWeight.bold);
  static const TextStyle _italicStyle = TextStyle(fontStyle: FontStyle.italic);
  static const TextStyle _boldItalicStyle = TextStyle(
    fontWeight: FontWeight.bold,
    fontStyle: FontStyle.italic,
  );
  static const TextStyle _strikeStyle = TextStyle(decoration: TextDecoration.lineThrough);

  static final Map<String, List<TextSpan>> _tier1Cache = <String, List<TextSpan>>{};

  static int get cacheLength => _tier1Cache.length;

  static void clearCache() => _tier1Cache.clear();

  /// Attempts to render [text] using paragraph-level native Flutter [Text] /
  /// [Text.rich] widgets, falling back to [fallbackBuilder] for rich paragraphs.
  /// Returns `null` when the entire block should be delegated to `GptMarkdown`.
  static Widget? tryBuild({
    required String text,
    required TextStyle bodyStyle,
    required Widget Function(String data, TextStyle bodyStyle) fallbackBuilder,
  }) {
    if (text.isEmpty || _blockHasCrossParagraphConstruct(text)) {
      return null;
    }

    final paragraphs = _splitBlankLineParagraphs(text);
    if (paragraphs.isEmpty) return null;

    if (paragraphs.length == 1) {
      return _tryBuildParagraph(paragraphs.first, bodyStyle);
    }

    final children = <Widget>[];
    final fallbackBuffer = StringBuffer();
    var usedFastPath = false;

    void flushFallback() {
      if (fallbackBuffer.isEmpty) return;
      children.add(fallbackBuilder(fallbackBuffer.toString(), bodyStyle));
      fallbackBuffer.clear();
    }

    for (final paragraph in paragraphs) {
      final hasLeadingWs =
          paragraph.isNotEmpty && (paragraph.codeUnitAt(0) == 0x20 || paragraph.codeUnitAt(0) == 0x09);
      final fast = hasLeadingWs ? null : _tryBuildParagraph(paragraph, bodyStyle);
      if (fast != null) {
        flushFallback();
        usedFastPath = true;
        children.add(fast);
      } else {
        if (fallbackBuffer.isNotEmpty) {
          fallbackBuffer.write('\n\n');
        }
        fallbackBuffer.write(paragraph);
      }
    }

    if (!usedFastPath) return null;
    flushFallback();

    return _MarkdownBlockColumn(bodyStyle: bodyStyle, children: children);
  }

  /// Rejects blocks that may contain multi-paragraph constructs (` ``` `, `~~~`,
  /// `$$`, `\[`, HTML `<`, reference/footnote defs `]:`, or table pipes `|`).
  static bool _blockHasCrossParagraphConstruct(String text) {
    final len = text.length;
    for (var i = 0; i < len; i++) {
      switch (text.codeUnitAt(i)) {
        case 0x3C: // <
        case 0x7C: // |
          return true;
        case 0x60: // `
          if (i + 2 < len && text.codeUnitAt(i + 1) == 0x60 && text.codeUnitAt(i + 2) == 0x60) {
            return true;
          }
        case 0x7E: // ~
          if (i + 2 < len && text.codeUnitAt(i + 1) == 0x7E && text.codeUnitAt(i + 2) == 0x7E) {
            return true;
          }
        case 0x24: // $
          if (i + 1 < len && text.codeUnitAt(i + 1) == 0x24) {
            return true;
          }
        case 0x5C: // \
          if (i + 1 < len) {
            final next = text.codeUnitAt(i + 1);
            if (next == 0x5B || next == 0x28) {
              return true;
            }
            if (next == 0x62 && i + 6 < len && text.startsWith(r'\begin{', i)) {
              return true;
            }
          }
        case 0x5D: // ]
          if (i + 1 < len && text.codeUnitAt(i + 1) == 0x3A) {
            return true;
          }
      }
    }
    return false;
  }

  static List<String> _splitBlankLineParagraphs(String text) {
    final len = text.length;
    final out = <String>[];
    var pos = 0;
    var paraStart = -1;
    var paraEnd = -1;

    while (pos < len) {
      var lineEnd = pos;
      var hasNonBlank = false;
      while (lineEnd < len) {
        final cu = text.codeUnitAt(lineEnd);
        if (cu == 0x0A || cu == 0x0D) break;
        if (cu != 0x20 && cu != 0x09) hasNonBlank = true;
        lineEnd++;
      }

      if (hasNonBlank) {
        if (paraStart < 0) paraStart = pos;
        paraEnd = lineEnd;
      } else if (paraStart >= 0) {
        out.add(text.substring(paraStart, paraEnd));
        paraStart = -1;
      }

      if (lineEnd < len) {
        final cu = text.codeUnitAt(lineEnd);
        pos = (cu == 0x0D && lineEnd + 1 < len && text.codeUnitAt(lineEnd + 1) == 0x0A)
            ? lineEnd + 2
            : lineEnd + 1;
      } else {
        pos = len;
      }
    }

    if (paraStart >= 0) {
      out.add(text.substring(paraStart, paraEnd));
    }
    return out;
  }

  static Widget? _tryBuildParagraph(String raw, TextStyle bodyStyle) {
    final len = raw.length;
    if (len == 0) return null;

    var start = 0;
    while (start < len && raw.codeUnitAt(start) == 0x20) {
      start++;
      if (start >= 4) return null;
    }
    if (start >= len || raw.codeUnitAt(start) == 0x09) return null;

    var end = len;
    while (end > start) {
      final tail = raw.codeUnitAt(end - 1);
      if (tail == 0x20 || tail == 0x09) {
        end--;
      } else {
        break;
      }
    }
    if (start >= end) return null;

    if (_startsWithBlockMarker(raw, start, end)) {
      return null;
    }

    var hasEmphasis = false;
    for (var i = start; i < end; i++) {
      final cu = raw.codeUnitAt(i);
      switch (cu) {
        case 0x0A: // \n
        case 0x0D: // \r
        case 0x60: // `
        case 0x5B: // [
        case 0x5D: // ]
        case 0x3C: // <
        case 0x3E: // >
        case 0x24: // $
        case 0x5C: // \
        case 0x26: // &
        case 0x40: // @ (email autolinks)
        case 0x7C: // |
          return null;
        case 0x5F: // _
          if (i <= start ||
              i + 1 >= end ||
              !_isAsciiAlnum(raw.codeUnitAt(i - 1)) ||
              !_isAsciiAlnum(raw.codeUnitAt(i + 1))) {
            return null;
          }
        case 0x3A: // :
          if (i + 2 < end && raw.codeUnitAt(i + 1) == 0x2F && raw.codeUnitAt(i + 2) == 0x2F) {
            return null;
          }
        case 0x77: // w
        case 0x57: // W
          if (i + 3 < end &&
              (i == start || _isUnicodeSpace(raw.codeUnitAt(i - 1)) || _isUnicodePunct(raw.codeUnitAt(i - 1))) &&
              _isAsciiW(raw.codeUnitAt(i + 1)) &&
              _isAsciiW(raw.codeUnitAt(i + 2)) &&
              raw.codeUnitAt(i + 3) == 0x2E) {
            return null;
          }
        case 0x2A: // *
        case 0x7E: // ~
          hasEmphasis = true;
      }
    }

    final paragraph = (start == 0 && end == len) ? raw : raw.substring(start, end);
    if (!hasEmphasis) {
      return Text(paragraph, style: bodyStyle);
    }

    final cached = _tier1Cache.remove(paragraph);
    if (cached != null) {
      _tier1Cache[paragraph] = cached;
      return Text.rich(TextSpan(style: bodyStyle, children: cached));
    }

    final spans = _parseSimpleInlineEmphasis(paragraph);
    if (spans == null) return null;
    if (spans.isEmpty) {
      return Text(paragraph, style: bodyStyle);
    }

    _tier1Cache[paragraph] = spans;
    if (_tier1Cache.length > cacheCapacity) {
      _tier1Cache.remove(_tier1Cache.keys.first);
    }
    return Text.rich(TextSpan(style: bodyStyle, children: spans));
  }

  static bool _isAsciiW(int cu) => cu == 0x77 || cu == 0x57;

  static bool _isAsciiAlnum(int cu) =>
      (cu >= 0x30 && cu <= 0x39) || (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

  static bool _isKnownNonAsciiWord(int cu) {
    return (cu >= 0x4E00 && cu <= 0x9FFF) || // CJK Unified Ideographs
        (cu >= 0x3400 && cu <= 0x4DBF) || // CJK Unified Ideographs Ext A
        (cu >= 0xF900 && cu <= 0xFAFF) || // CJK Compatibility Ideographs
        (cu >= 0x3040 && cu <= 0x30FF) || // Hiragana & Katakana
        (cu >= 0x31F0 && cu <= 0x31FF) || // Katakana Phonetic Extensions
        (cu >= 0xAC00 && cu <= 0xD7AF) || // Hangul Syllables
        (cu >= 0x1100 && cu <= 0x11FF) || // Hangul Jamo
        (cu >= 0x3130 && cu <= 0x318F) || // Hangul Compatibility Jamo
        (cu >= 0x3100 && cu <= 0x312F) || // Bopomofo
        (cu >= 0xFF10 && cu <= 0xFF19) || // Fullwidth digits
        (cu >= 0xFF21 && cu <= 0xFF3A) || // Fullwidth uppercase Latin
        (cu >= 0xFF41 && cu <= 0xFF5A) || // Fullwidth lowercase Latin
        (cu >= 0x00C0 && cu <= 0x024F && cu != 0x00D7 && cu != 0x00F7); // Latin-1/Ext letters
  }

  static bool _isClassifiedCodeUnit(int cu) =>
      cu < 0x80 || _isUnicodeSpace(cu) || _isUnicodePunct(cu) || _isKnownNonAsciiWord(cu);

  static bool _startsWithBlockMarker(String s, int start, int end) {
    final first = s.codeUnitAt(start);
    if (first == 0x23 || first == 0x3E) {
      return true;
    }
    if (first == 0x2D || first == 0x2B || first == 0x2A) {
      if (start + 1 == end) return true;
      final next = s.codeUnitAt(start + 1);
      if (next == 0x20 || next == 0x09) return true;
      if ((first == 0x2D || first == 0x2A) && _isThematicBreak(s, start, end, first)) {
        return true;
      }
      return false;
    }
    if (first >= 0x30 && first <= 0x39) {
      var idx = start + 1;
      var digits = 1;
      while (idx < end && digits < 9) {
        final cu = s.codeUnitAt(idx);
        if (cu >= 0x30 && cu <= 0x39) {
          idx++;
          digits++;
        } else {
          break;
        }
      }
      if (idx < end) {
        final delim = s.codeUnitAt(idx);
        if (delim == 0x2E || delim == 0x29) {
          if (idx + 1 == end) return true;
          final after = s.codeUnitAt(idx + 1);
          if (after == 0x20 || after == 0x09) return true;
        }
      }
    }
    return false;
  }

  static bool _isThematicBreak(String s, int start, int end, int marker) {
    var count = 0;
    for (var i = start; i < end; i++) {
      final cu = s.codeUnitAt(i);
      if (cu == marker) {
        count++;
      } else if (cu != 0x20 && cu != 0x09) {
        return false;
      }
    }
    return count >= 3;
  }

  static bool _isUnicodeSpace(int cu) =>
      cu == 0x20 ||
      cu == 0x09 ||
      cu == 0x0A ||
      cu == 0x0D ||
      cu == 0x00A0 ||
      cu == 0x1680 ||
      (cu >= 0x2000 && cu <= 0x200A) ||
      cu == 0x202F ||
      cu == 0x205F ||
      cu == 0x3000;

  static bool _isUnicodePunct(int cu) {
    if ((cu >= 0x21 && cu <= 0x2F) ||
        (cu >= 0x3A && cu <= 0x40) ||
        (cu >= 0x5B && cu <= 0x60) ||
        (cu >= 0x7B && cu <= 0x7E)) {
      return true;
    }
    return (cu >= 0x2010 && cu <= 0x2027) ||
        (cu >= 0x2030 && cu <= 0x205E) ||
        (cu >= 0x3001 && cu <= 0x3004) ||
        (cu >= 0x3008 && cu <= 0x3030) ||
        (cu >= 0x3036 && cu <= 0x303A) ||
        (cu >= 0x303D && cu <= 0x303F) ||
        (cu >= 0xFF01 && cu <= 0xFF0F) ||
        (cu >= 0xFF1A && cu <= 0xFF20) ||
        (cu >= 0xFF3B && cu <= 0xFF40) ||
        (cu >= 0xFF5B && cu <= 0xFF65);
  }

  /// Parses flat non-nested `*italic*`, `**bold**`, `***bold-italic***`, and
  /// `~~strike~~` runs using strict CommonMark left/right-flanking rules.
  ///
  /// Returns `null` to bail to `GptMarkdown`, an empty list when all delimiter
  /// characters were non-flanking literals, or an unmodifiable flat span list.
  static List<TextSpan>? _parseSimpleInlineEmphasis(String text) {
    final len = text.length;
    final spans = <TextSpan>[];
    var activeDelim = 0; // 0: none, 1: *, 2: **, 3: ***, 4: ~~
    var plainStart = 0;
    var contentStart = 0;
    var hasStyled = false;

    var i = 0;
    while (i < len) {
      final cu = text.codeUnitAt(i);
      if (cu != 0x2A && cu != 0x7E) {
        i++;
        continue;
      }

      var runEnd = i + 1;
      while (runEnd < len && text.codeUnitAt(runEnd) == cu) {
        runEnd++;
      }
      final runLen = runEnd - i;

      final before = i == 0 ? 0x20 : text.codeUnitAt(i - 1);
      final after = runEnd == len ? 0x20 : text.codeUnitAt(runEnd);
      if (!_isClassifiedCodeUnit(before) || !_isClassifiedCodeUnit(after)) return null;
      final beforeWs = _isUnicodeSpace(before);
      final afterWs = _isUnicodeSpace(after);
      final beforePunct = !beforeWs && _isUnicodePunct(before);
      final afterPunct = !afterWs && _isUnicodePunct(after);
      final leftFlanking = !afterWs && (!afterPunct || beforeWs || beforePunct);
      final rightFlanking = !beforeWs && (!beforePunct || afterWs || afterPunct);

      if (cu == 0x7E) {
        if (runLen != 2) return null;
        if (activeDelim == 0) {
          if (!leftFlanking) return null;
          if (i > plainStart) {
            spans.add(TextSpan(text: text.substring(plainStart, i)));
          }
          activeDelim = 4;
          contentStart = runEnd;
        } else if (activeDelim == 4) {
          if (!rightFlanking || i <= contentStart) return null;
          spans.add(TextSpan(text: text.substring(contentStart, i), style: _strikeStyle));
          hasStyled = true;
          activeDelim = 0;
          plainStart = runEnd;
        } else {
          return null;
        }
      } else {
        if (runLen > 3) return null;
        if (activeDelim == 0) {
          if (!leftFlanking && !rightFlanking) {
            i = runEnd;
            continue;
          }
          if (!leftFlanking) return null;
          if (i > plainStart) {
            spans.add(TextSpan(text: text.substring(plainStart, i)));
          }
          activeDelim = runLen;
          contentStart = runEnd;
        } else if (activeDelim == runLen) {
          if (!rightFlanking || i <= contentStart) return null;
          final style = switch (activeDelim) {
            1 => _italicStyle,
            2 => _boldStyle,
            _ => _boldItalicStyle,
          };
          spans.add(TextSpan(text: text.substring(contentStart, i), style: style));
          hasStyled = true;
          activeDelim = 0;
          plainStart = runEnd;
        } else {
          return null;
        }
      }
      i = runEnd;
    }

    if (activeDelim != 0) return null;
    if (!hasStyled) return const <TextSpan>[];
    if (plainStart < len) {
      spans.add(TextSpan(text: text.substring(plainStart)));
    }
    return List<TextSpan>.unmodifiable(spans);
  }
}

/// Clean, lean assistant Markdown renderer using `gpt_markdown` and `re_highlight`.
///
/// Splits streaming and long responses into cached, repaint-isolated blocks so
/// settled prefix blocks never re-parse or re-render while new tokens arrive.
class FeatherMarkdownView extends StatefulWidget {
  const FeatherMarkdownView({
    super.key,
    required this.text,
    this.selectable = true,
    this.compact = false,
    this.streaming = false,
  });

  final String text;
  final bool selectable;
  final bool compact;
  final bool streaming;

  @visibleForTesting
  static int blockThreshold = 1600;

  static final RegExp _wsRegex = RegExp(r'\s+');

  static final Map<(Brightness, bool), GptMarkdownThemeData> _themeCache = {};
  static const TextStyle _lightBodyStyle = TextStyle(fontSize: 15, height: 1.55, color: Color(0xFF0F172A));
  static const TextStyle _lightCompactBodyStyle = TextStyle(fontSize: 13, height: 1.5, color: Color(0xFF475569));
  static const TextStyle _darkBodyStyle = TextStyle(fontSize: 15, height: 1.55, color: Color(0xFFF1F5F9));
  static const TextStyle _darkCompactBodyStyle = TextStyle(fontSize: 13, height: 1.5, color: Color(0xFF94A3B8));

  static TextStyle _bodyStyle(Brightness brightness, FeatherColors c, bool compact) {
    final color = compact ? c.inkSecondary : c.ink;
    final cached = switch ((brightness, compact)) {
      (Brightness.light, false) => _lightBodyStyle,
      (Brightness.light, true) => _lightCompactBodyStyle,
      (Brightness.dark, false) => _darkBodyStyle,
      (Brightness.dark, true) => _darkCompactBodyStyle,
    };
    if (cached.color == color) return cached;
    return TextStyle(
      fontSize: compact ? 13 : 15,
      height: compact ? 1.5 : 1.55,
      color: color,
    );
  }

  /// Resolves a raw Markdown fence language tag or alias to a registered
  /// `re_highlight` grammar name, or `null` if unsupported.
  static String? resolveLanguage(String? raw) {
    if (raw == null) return null;
    final token = raw.trim().toLowerCase().split(_wsRegex).firstOrNull;
    if (token == null || token.isEmpty) return null;
    final mapped = _languageAliases[token] ?? token;
    return _languageLoaders.containsKey(mapped) ? mapped : null;
  }

  static Widget _codeBuilder(BuildContext context, String name, String code, bool closed) {
    return _FeatherCodeBlock(language: name, code: code, closed: closed);
  }

  static Widget _checkboxBuilder(BuildContext context, bool checked, Widget content, CheckboxStyle style) {
    final c = context.featherColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 3, right: 6),
          child: Icon(
            checked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
            size: 16,
            color: checked ? c.accent : c.inkMuted,
          ),
        ),
        Flexible(child: content),
      ],
    );
  }

  static GptMarkdownThemeData _themeData(Brightness brightness, FeatherColors c, bool compact) {
    return _themeCache.putIfAbsent(
      (brightness, compact),
      () => _buildThemeData(brightness, c, compact),
    );
  }

  static GptMarkdownThemeData _buildThemeData(Brightness brightness, FeatherColors c, bool compact) {
    final scale = compact ? 0.88 : 1.0;

    TextStyle heading(double size) => TextStyle(
      fontSize: size * scale,
      fontWeight: FontWeight.w600,
      height: 1.4,
      color: compact ? c.inkSecondary : c.ink,
    );

    return GptMarkdownThemeData(
      brightness: brightness,
      h1: heading(20),
      h2: heading(18),
      h3: heading(16.5),
      h4: heading(15.5),
      h5: heading(15),
      h6: heading(14.5),
      hrLineThickness: 1,
      hrLineColor: c.border,
      hrLinePadding: const EdgeInsets.symmetric(vertical: 12),
      linkColor: c.accent,
      linkHoverColor: c.accent,
      autoAddDividerLineAfterH1: false,
      inlineCode: InlineCodeStyle(
        fontFamily: FeatherStyle.monoFamily,
        fontFamilyPackage: FeatherStyle.monoPackage,
        fontSizeFactor: 0.87,
        color: c.ink,
        backgroundColor: c.codeBg,
        borderColor: c.border,
        borderWidth: 1,
        borderRadius: const Radius.circular(5),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      ),
      styleSheet: GptMarkdownStyleSheet(
        blockQuote: BlockQuoteStyle(
          barWidth: 2.5,
          barColor: c.border,
          barRadius: const Radius.circular(2),
          textStyle: TextStyle(color: c.inkSecondary),
        ),
        list: ListStyle(
          bulletColor: c.inkMuted,
          bulletSize: 5,
          markerTextStyle: TextStyle(color: c.inkSecondary),
        ),
        link: LinkStyle(
          color: c.accent,
          hoverColor: c.accent,
          decoration: TextDecoration.underline,
          decorationThickness: 0.8,
        ),
        hr: HrStyle(thickness: 1, color: c.border),
        table: TableStyle(
          borderColor: c.border,
          borderWidth: 1,
          borderRadius: Radius.zero,
          headerBackground: c.codeHeader,
          rowStripeColor: c.surface,
          cellPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          overflow: TableOverflow.scroll,
        ),
      ),
    );
  }

  @override
  State<FeatherMarkdownView> createState() => _FeatherMarkdownViewState();
}

class _FeatherMarkdownViewState extends State<FeatherMarkdownView> {
  late bool _useBlocks = _wantsBlocks();
  late FeatherMarkdownSplitter _splitter = FeatherMarkdownSplitter(
    minBlockLength: FeatherMarkdownView.blockThreshold,
    splitCarriageReturns: true,
  );
  final GlobalKey _contentKey = GlobalKey();
  final List<({String text, Widget widget})> _builtBlocks = [];
  Brightness? _builtBrightness;
  bool? _builtCompact;
  TextStyle? _builtBodyStyle;
  String? _cachedSingleText;
  TextStyle? _cachedSingleBodyStyle;
  Brightness? _cachedSingleBrightness;
  bool? _cachedSingleCompact;
  Widget? _cachedSingleWidget;
  StaticSelectionContainerDelegate? _selectionDelegate;

  bool _wantsBlocks() => widget.streaming || widget.text.length >= FeatherMarkdownView.blockThreshold;

  @override
  void dispose() {
    _selectionDelegate?.dispose();
    _selectionDelegate = null;
    super.dispose();
  }

  @override
  void didUpdateWidget(FeatherMarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextUseBlocks = _useBlocks || _wantsBlocks();
    if (nextUseBlocks && !_useBlocks) {
      _cachedSingleWidget = null;
      _cachedSingleText = null;
    }
    _useBlocks = nextUseBlocks;
    if (_splitter.minBlockLength != FeatherMarkdownView.blockThreshold) {
      _splitter = FeatherMarkdownSplitter(
        minBlockLength: FeatherMarkdownView.blockThreshold,
        splitCarriageReturns: true,
      );
      _builtBlocks.clear();
    }
  }

  void _handleLinkTap(String url, String title) {
    unawaited(_openMarkdownUrl(url));
  }

  Future<void> _openMarkdownUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https' && scheme != 'mailto') return;
    try {
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched && mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Could not open link.')));
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Could not open link.')));
      }
    }
  }

  GptMarkdown _buildMarkdown(String data, TextStyle bodyStyle) {
    return GptMarkdown(
      data,
      style: bodyStyle,
      followLinkColor: false,
      isStreaming: false,
      animation: GptMarkdownAnimation.none,
      blockAnimation: GptMarkdownBlockAnimation.none,
      onLinkTap: _handleLinkTap,
      codeBuilder: FeatherMarkdownView._codeBuilder,
      checkboxBuilder: FeatherMarkdownView._checkboxBuilder,
    );
  }

  Widget _buildBlockContent(String data, TextStyle bodyStyle) {
    return FeatherMarkdownFastPath.tryBuild(
          text: data,
          bodyStyle: bodyStyle,
          fallbackBuilder: _buildMarkdown,
        ) ??
        _buildMarkdown(data, bodyStyle);
  }

  Widget _buildSingleContent(Brightness brightness, TextStyle bodyStyle) {
    final text = widget.text;
    final cached = _cachedSingleWidget;
    if (cached != null &&
        _cachedSingleBrightness == brightness &&
        _cachedSingleCompact == widget.compact &&
        _cachedSingleBodyStyle == bodyStyle &&
        (identical(_cachedSingleText, text) || _cachedSingleText == text)) {
      if (!identical(_cachedSingleText, text)) {
        _cachedSingleText = text;
      }
      return cached;
    }
    final built = _buildBlockContent(text, bodyStyle);
    _cachedSingleText = text;
    _cachedSingleBodyStyle = bodyStyle;
    _cachedSingleBrightness = brightness;
    _cachedSingleCompact = widget.compact;
    return _cachedSingleWidget = built;
  }

  Widget _buildBlocks(Brightness brightness, TextStyle bodyStyle) {
    // Only clear cached blocks on theme/compact/style changes; `widget.selectable`
    // only updates the outer selection container so turn completion never
    // re-parses or remounts settled prefix blocks.
    if (_builtBrightness != brightness || _builtCompact != widget.compact || _builtBodyStyle != bodyStyle) {
      _builtBlocks.clear();
      _builtBrightness = brightness;
      _builtCompact = widget.compact;
      _builtBodyStyle = bodyStyle;
    }

    final blocks = _splitter.update(widget.text, exactPrefixVerify: !widget.streaming);
    final children = <Widget>[];
    for (var i = 0; i < blocks.length; i++) {
      final blockText = blocks[i];
      var built = i < _builtBlocks.length ? _builtBlocks[i] : null;
      if (built == null || !(identical(built.text, blockText) || built.text == blockText)) {
        final blockWidget = _buildBlockContent(blockText, bodyStyle);
        built = (
          text: blockText,
          widget: RepaintBoundary(child: blockWidget),
        );
        if (i < _builtBlocks.length) {
          _builtBlocks[i] = built;
        } else {
          _builtBlocks.add(built);
        }
      } else if (!identical(built.text, blockText)) {
        _builtBlocks[i] = (text: blockText, widget: built.widget);
      }
      children.add(built.widget);
    }
    if (_builtBlocks.length > blocks.length) {
      _builtBlocks.removeRange(blocks.length, _builtBlocks.length);
    }

    return _MarkdownBlockColumn(bodyStyle: bodyStyle, children: children);
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final c = context.featherColors;
    final bodyStyle = FeatherMarkdownView._bodyStyle(brightness, c, widget.compact);

    final content = _MarkdownStreamScope(
      key: _contentKey,
      streaming: widget.streaming,
      child: GptMarkdownTheme(
        gptThemeData: FeatherMarkdownView._themeData(brightness, c, widget.compact),
        child: _useBlocks
            ? _buildBlocks(brightness, bodyStyle)
            : _buildSingleContent(brightness, bodyStyle),
      ),
    );

    final effectiveSelectable = widget.selectable && !widget.streaming;
    if (effectiveSelectable) {
      _selectionDelegate ??= StaticSelectionContainerDelegate();
    }

    // Reparent `content` via `_contentKey` across distinct SelectionContainer keys so
    // settled block Elements/States survive streaming <-> settled transitions without
    // triggering Flutter's disabled-container didUpdateWidget assertion.
    final outerRegistrar = SelectionContainer.maybeOf(context);
    if (outerRegistrar != null) {
      return effectiveSelectable
          ? SelectionContainer(
              key: const ValueKey<bool>(true),
              registrar: outerRegistrar,
              delegate: _selectionDelegate!,
              child: content,
            )
          : SelectionContainer.disabled(
              key: const ValueKey<bool>(false),
              child: content,
            );
    }

    return SelectionArea(
      child: Builder(
        builder: (innerContext) => effectiveSelectable
            ? SelectionContainer(
                key: const ValueKey<bool>(true),
                registrar: SelectionContainer.maybeOf(innerContext),
                delegate: _selectionDelegate!,
                child: content,
              )
            : SelectionContainer.disabled(
                key: const ValueKey<bool>(false),
                child: content,
              ),
      ),
    );
  }
}

class _MarkdownBlockColumn extends StatelessWidget {
  const _MarkdownBlockColumn({required this.bodyStyle, required this.children});

  static final Map<TextStyle, GptMarkdownConfig> _configCache = <TextStyle, GptMarkdownConfig>{};

  static GptMarkdownConfig _configFor(TextStyle style) {
    final existing = _configCache[style];
    if (existing != null) return existing;
    if (_configCache.length >= 16) {
      _configCache.clear();
    }
    final config = GptMarkdownConfig(style: style);
    _configCache[style] = config;
    return config;
  }

  final TextStyle bodyStyle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: blockGap(context, _configFor(bodyStyle)),
      children: children,
    );
  }
}

class _MarkdownStreamScope extends InheritedWidget {
  const _MarkdownStreamScope({super.key, required this.streaming, required super.child});

  final bool streaming;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MarkdownStreamScope>()?.streaming ?? false;

  @override
  bool updateShouldNotify(_MarkdownStreamScope oldWidget) => streaming != oldWidget.streaming;
}

class _FeatherCodeBlock extends StatefulWidget {
  const _FeatherCodeBlock({
    required this.language,
    required this.code,
    required this.closed,
  });

  final String language;
  final String code;
  final bool closed;

  @override
  State<_FeatherCodeBlock> createState() => _FeatherCodeBlockState();
}

class _FeatherCodeBlockState extends State<_FeatherCodeBlock> {
  static final TextStyle _lightCodeStyle = FeatherStyle.mono(
    fontSize: 12.5,
    height: 1.5,
    color: FeatherColors.light.ink,
  );
  static final TextStyle _darkCodeStyle = FeatherStyle.mono(
    fontSize: 12.5,
    height: 1.5,
    color: FeatherColors.dark.ink,
  );

  static TextStyle _codeBaseStyle(Brightness brightness, Color inkColor) {
    final cached = brightness == Brightness.dark ? _darkCodeStyle : _lightCodeStyle;
    if (cached.color == inkColor) return cached;
    return FeatherStyle.mono(fontSize: 12.5, height: 1.5, color: inkColor);
  }

  bool _copied = false;
  bool _expandedLongCode = false;
  Timer? _resetTimer;
  Timer? _streamHighlightTimer;
  DateTime? _lastStreamHighlightAt;
  String _streamHighlightedPrefix = '';
  TextSpan? _streamHighlightedSpan;

  Brightness _brightness = Brightness.light;
  Color _inkColor = FeatherColors.light.ink;
  bool _isStreaming = false;

  String? _metricsSource;
  int _lineCount = 1;
  int _previewEndOffset = -1;

  String? _trimmedCodeSource;
  String _trimmedCodeValue = '';

  TextSpan? _cachedSpan;
  List<TextSpan>? _cachedExpandedChunks;
  String? _cachedCode;
  String? _cachedLanguage;
  Brightness? _cachedBrightness;
  Color? _cachedInkColor;
  bool? _cachedDeferred;
  bool? _cachedUnclosedStreaming;
  bool? _cachedExpandedLongCode;
  String _cachedLabel = 'text';

  String get _trimmedCode {
    final raw = widget.code;
    if (identical(raw, _trimmedCodeSource)) return _trimmedCodeValue;
    _trimmedCodeSource = raw;
    return _trimmedCodeValue = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = context.featherColors;
    final brightness = Theme.of(context).brightness;
    final inkColor = c.ink;
    if (widget.closed &&
        _cachedSpan != null &&
        _cachedBrightness == brightness &&
        _cachedInkColor == inkColor) {
      return;
    }
    _brightness = brightness;
    _inkColor = inkColor;
    _isStreaming = _MarkdownStreamScope.of(context);
    _syncHighlight();
  }

  @override
  void didUpdateWidget(_FeatherCodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    final codeChanged = !identical(oldWidget.code, widget.code) && oldWidget.code != widget.code;
    if (codeChanged ||
        oldWidget.language != widget.language ||
        oldWidget.closed != widget.closed) {
      _syncHighlight();
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    _streamHighlightTimer?.cancel();
    super.dispose();
  }

  void _clearStreamHighlightThrottle() {
    _streamHighlightTimer?.cancel();
    _streamHighlightTimer = null;
    _lastStreamHighlightAt = null;
    _streamHighlightedPrefix = '';
    _streamHighlightedSpan = null;
  }

  void _syncCodeMetrics(String code) {
    if (identical(code, _metricsSource) || code == _metricsSource) return;
    _metricsSource = code;
    if (code.isEmpty) {
      _lineCount = 1;
      _previewEndOffset = -1;
      _expandedLongCode = false;
      return;
    }
    var lines = 1;
    var previewEnd = -1;
    var pos = 0;
    while (true) {
      final nl = code.indexOf('\n', pos);
      if (nl < 0) break;
      if (lines == _kInlineCodePreviewLines) {
        previewEnd = nl;
      }
      lines++;
      pos = nl + 1;
    }
    _lineCount = lines;
    _previewEndOffset = lines > _kInlineCodeFoldLineLimit ? previewEnd : -1;
    if (lines <= _kInlineCodeFoldLineLimit) {
      _expandedLongCode = false;
    }
  }

  static List<TextSpan> _splitSpanIntoLineChunks(
    TextSpan rootSpan, {
    required int linesPerChunk,
  }) {
    final baseStyle = rootSpan.style;
    final chunks = <TextSpan>[];
    var currentSpans = <TextSpan>[];
    var linesInChunk = 0;
    var endedOnChunkBoundary = false;

    void flushChunk() {
      if (currentSpans.isEmpty) {
        chunks.add(TextSpan(text: '', style: baseStyle));
      } else if (currentSpans.length == 1 && currentSpans.first.style == null) {
        chunks.add(TextSpan(text: currentSpans.first.text, style: baseStyle));
      } else {
        chunks.add(TextSpan(style: baseStyle, children: List<TextSpan>.unmodifiable(currentSpans)));
      }
      currentSpans = <TextSpan>[];
      linesInChunk = 0;
    }

    void appendLeaf(String text, TextStyle? style) {
      if (text.isEmpty) return;
      var segStart = 0;
      var scan = 0;
      final len = text.length;
      while (scan < len) {
        final nl = text.indexOf('\n', scan);
        if (nl < 0) {
          currentSpans.add(TextSpan(text: segStart == 0 ? text : text.substring(segStart), style: style));
          endedOnChunkBoundary = false;
          return;
        }
        linesInChunk++;
        if (linesInChunk >= linesPerChunk) {
          if (nl > segStart) {
            currentSpans.add(TextSpan(text: text.substring(segStart, nl), style: style));
          }
          flushChunk();
          endedOnChunkBoundary = true;
          segStart = nl + 1;
          scan = nl + 1;
        } else {
          endedOnChunkBoundary = false;
          scan = nl + 1;
        }
      }
      if (segStart < len) {
        currentSpans.add(TextSpan(text: segStart == 0 ? text : text.substring(segStart), style: style));
      }
    }

    void visit(InlineSpan span, TextStyle? inheritedStyle, bool isRoot) {
      if (span is! TextSpan) return;
      final effectiveStyle = isRoot
          ? null
          : (span.style == null
                ? inheritedStyle
                : (inheritedStyle == null ? span.style : inheritedStyle.merge(span.style)));
      final text = span.text;
      if (text != null && text.isNotEmpty) {
        appendLeaf(text, effectiveStyle);
      }
      final children = span.children;
      if (children != null) {
        for (final child in children) {
          visit(child, effectiveStyle, false);
        }
      }
    }

    visit(rootSpan, null, true);
    if (currentSpans.isNotEmpty || endedOnChunkBoundary || chunks.isEmpty) {
      flushChunk();
    }
    return List<TextSpan>.unmodifiable(chunks);
  }

  void _syncExpandedChunks() {
    final span = _cachedSpan;
    if (span != null && _lineCount > _kInlineCodeFoldLineLimit && _expandedLongCode) {
      _cachedExpandedChunks = _splitSpanIntoLineChunks(span, linesPerChunk: _kInlineCodeChunkLines);
    } else {
      _cachedExpandedChunks = null;
    }
  }

  void _syncHighlight() {
    final code = _trimmedCode;
    _syncCodeMetrics(code);
    final isFolded = _lineCount > _kInlineCodeFoldLineLimit && !_expandedLongCode && _previewEndOffset > 0;
    final displayCode = isFolded ? code.substring(0, _previewEndOffset) : code;
    final isUnclosedStreaming = !widget.closed && _isStreaming;
    final deferred = isUnclosedStreaming && displayCode.length > _kStreamingPlainCodeThreshold;

    final sameCode = identical(_cachedCode, displayCode) || _cachedCode == displayCode;
    if (_cachedSpan != null &&
        sameCode &&
        _cachedLanguage == widget.language &&
        _cachedBrightness == _brightness &&
        _cachedInkColor == _inkColor &&
        _cachedDeferred == deferred &&
        _cachedUnclosedStreaming == isUnclosedStreaming &&
        _cachedExpandedLongCode == _expandedLongCode) {
      return;
    }

    if (_cachedLanguage != widget.language) {
      final rawLabel = widget.language.trim().split(FeatherMarkdownView._wsRegex).firstOrNull;
      _cachedLabel = (rawLabel == null || rawLabel.isEmpty) ? 'text' : rawLabel;
    }

    _cachedCode = displayCode;
    _cachedLanguage = widget.language;
    _cachedBrightness = _brightness;
    _cachedInkColor = _inkColor;
    _cachedDeferred = deferred;
    _cachedUnclosedStreaming = isUnclosedStreaming;
    _cachedExpandedLongCode = _expandedLongCode;

    final baseStyle = _codeBaseStyle(_brightness, _inkColor);
    if (deferred) {
      _clearStreamHighlightThrottle();
      _cachedSpan = TextSpan(text: displayCode, style: baseStyle);
      _syncExpandedChunks();
      return;
    }

    final lang = FeatherMarkdownView.resolveLanguage(widget.language);
    if (lang == null || displayCode.length > _kHighlightMaxChars) {
      _clearStreamHighlightThrottle();
      _cachedSpan = TextSpan(text: displayCode, style: baseStyle);
      _syncExpandedChunks();
      return;
    }

    if (isUnclosedStreaming) {
      final now = DateTime.now();
      final lastAt = _lastStreamHighlightAt;
      final prefixSpan = _streamHighlightedSpan;
      if (lastAt != null &&
          prefixSpan != null &&
          displayCode.startsWith(_streamHighlightedPrefix)) {
        final elapsed = now.difference(lastAt);
        if (elapsed < _kStreamingHighlightCooldown) {
          final tail = displayCode.substring(_streamHighlightedPrefix.length);
          _cachedSpan = tail.isEmpty
              ? prefixSpan
              : TextSpan(
                  style: baseStyle,
                  children: <InlineSpan>[
                    prefixSpan,
                    TextSpan(text: tail),
                  ],
                );
          _syncExpandedChunks();
          _streamHighlightTimer ??= Timer(_kStreamingHighlightCooldown - elapsed, () {
            _streamHighlightTimer = null;
            if (!mounted) return;
            _lastStreamHighlightAt = null;
            _cachedCode = null;
            setState(_syncHighlight);
          });
          return;
        }
      }
      _streamHighlightTimer?.cancel();
      _streamHighlightTimer = null;
      final highlighted = FeatherSyntaxCache.highlightUncached(
        lang: lang,
        brightness: _brightness,
        code: displayCode,
        baseStyle: baseStyle,
      );
      _lastStreamHighlightAt = now;
      _streamHighlightedPrefix = displayCode;
      _streamHighlightedSpan = highlighted;
      _cachedSpan = highlighted;
      _syncExpandedChunks();
      return;
    }

    _clearStreamHighlightThrottle();
    _cachedSpan = FeatherSyntaxCache.highlight(
      lang: lang,
      brightness: _brightness,
      code: displayCode,
      baseStyle: baseStyle,
    );
    _syncExpandedChunks();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: _trimmedCode)));
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final span = _cachedSpan!;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.codeBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border, width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              constraints: const BoxConstraints(minHeight: 34),
              padding: const EdgeInsets.only(left: 12, right: 6),
              decoration: BoxDecoration(
                color: c.codeHeader,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
                border: Border(bottom: BorderSide(color: c.border, width: 1)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _cachedLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FeatherStyle.mono(fontSize: 11.5, height: 1.2, color: c.inkSecondary),
                    ),
                  ),
                  Tooltip(
                    message: 'Expand code',
                    child: InkWell(
                      onTap: () => unawaited(
                        showCodeFullscreenSheet(
                          context,
                          language: _cachedLabel,
                          code: _trimmedCode,
                        ),
                      ),
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Icon(
                          Icons.open_in_full_rounded,
                          size: 13.5,
                          color: c.inkSecondary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  InkWell(
                    onTap: _copy,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _copied ? Icons.check_rounded : Icons.copy_rounded,
                            size: 13.5,
                            color: _copied ? c.success : c.inkSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _copied ? 'Copied' : 'Copy',
                            style: TextStyle(
                              fontSize: 12,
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
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(12),
              child: _cachedExpandedChunks != null
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final chunkSpan in _cachedExpandedChunks!) Text.rich(chunkSpan),
                      ],
                    )
                  : Text.rich(span),
            ),
            if (_lineCount > _kInlineCodeFoldLineLimit)
              Container(
                decoration: BoxDecoration(
                  color: c.codeHeader,
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(9)),
                  border: Border(top: BorderSide(color: c.border, width: 1)),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() {
                          _expandedLongCode = !_expandedLongCode;
                          _syncHighlight();
                        }),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _expandedLongCode
                                    ? Icons.unfold_less_rounded
                                    : Icons.unfold_more_rounded,
                                size: 14,
                                color: c.accent,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  _expandedLongCode
                                      ? 'Collapse to $_kInlineCodePreviewLines lines'
                                      : 'Show all $_lineCount lines',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: c.accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () => unawaited(
                        showCodeFullscreenSheet(
                          context,
                          language: _cachedLabel,
                          code: _trimmedCode,
                        ),
                      ),
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: Text(
                          'Fullscreen',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: c.inkSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
