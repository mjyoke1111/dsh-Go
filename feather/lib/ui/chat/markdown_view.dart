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
const int _kInlineCodeFoldLineLimit = 80;
const int _kInlineCodePreviewLines = 40;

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

/// Bounded LRU cache for syntax-highlighted code [TextSpan]s.
///
/// Keyed by record `(lang, brightness, code)` (avoiding large string-concat
/// copies per lookup) with a hard cap of [capacity] entries so scrolling and
/// widget recycling reuse highlighted spans in O(1) without unbounded growth.
abstract final class FeatherSyntaxCache {
  static const int capacity = 96;

  static final Map<(String, Brightness, String), TextSpan> _entries =
      <(String, Brightness, String), TextSpan>{};
  static final Map<(String, Brightness, String), TextSpan> _styledCache =
      <(String, Brightness, String), TextSpan>{};

  /// Live telemetry counters for [DiagnosticsController] and unit tests.
  static int hits = 0;

  static int misses = 0;

  static int get length => _entries.length;

  static const int maxHighlightChars = _kHighlightMaxChars;

  /// Clears all cached syntax-highlighted spans (called on memory pressure and tests).
  static void clear() {
    _entries.clear();
    _styledCache.clear();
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
      final renderer = TextSpanRenderer(
        null,
        brightness == Brightness.dark ? _darkSyntax : _lightSyntax,
      );
      result.render(renderer);
      final rendered = renderer.span;
      return rendered != null ? TextSpan(children: [rendered]) : TextSpan(text: code);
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
  final List<({String text, Widget widget})> _builtBlocks = [];
  Brightness? _builtBrightness;
  bool? _builtCompact;

  bool _wantsBlocks() => widget.streaming || widget.text.length >= FeatherMarkdownView.blockThreshold;

  @override
  void didUpdateWidget(FeatherMarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _useBlocks = _useBlocks || _wantsBlocks();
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

  Widget _buildBlocks(Brightness brightness, TextStyle bodyStyle) {
    // Only clear cached blocks on theme/compact changes; `widget.selectable`
    // only affects the outer `SelectionArea` wrapper so turn completion never
    // re-parses settled prefix blocks.
    if (_builtBrightness != brightness || _builtCompact != widget.compact) {
      _builtBlocks.clear();
      _builtBrightness = brightness;
      _builtCompact = widget.compact;
    }

    final blocks = _splitter.update(widget.text, exactPrefixVerify: !widget.streaming);
    final children = <Widget>[];
    for (var i = 0; i < blocks.length; i++) {
      final blockText = blocks[i];
      var built = i < _builtBlocks.length ? _builtBlocks[i] : null;
      if (built == null || !(identical(built.text, blockText) || built.text == blockText)) {
        final blockWidget = _buildMarkdown(blockText, bodyStyle);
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
    final bodyStyle = TextStyle(
      fontSize: widget.compact ? 13 : 15,
      height: widget.compact ? 1.5 : 1.55,
      color: widget.compact ? c.inkSecondary : c.ink,
    );

    Widget content = _MarkdownStreamScope(
      streaming: widget.streaming,
      child: GptMarkdownTheme(
        gptThemeData: FeatherMarkdownView._themeData(brightness, c, widget.compact),
        child: _useBlocks
            ? _buildBlocks(brightness, bodyStyle)
            : _buildMarkdown(widget.text, bodyStyle),
      ),
    );

    final effectiveSelectable = widget.selectable && !widget.streaming;
    if (effectiveSelectable && SelectionContainer.maybeOf(context) == null) {
      content = SelectionArea(child: content);
    }
    return content;
  }
}

class _MarkdownBlockColumn extends StatelessWidget {
  const _MarkdownBlockColumn({required this.bodyStyle, required this.children});

  final TextStyle bodyStyle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: blockGap(context, GptMarkdownConfig(style: bodyStyle)),
      children: children,
    );
  }
}

class _MarkdownStreamScope extends InheritedWidget {
  const _MarkdownStreamScope({required this.streaming, required super.child});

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
  bool _copied = false;
  bool _expandedLongCode = false;
  Timer? _resetTimer;

  Brightness _brightness = Brightness.light;
  Color _inkColor = FeatherColors.light.ink;
  bool _isStreaming = false;

  String? _metricsSource;
  int _lineCount = 1;
  int _previewEndOffset = -1;

  TextSpan? _cachedSpan;
  String? _cachedCode;
  String? _cachedLanguage;
  Brightness? _cachedBrightness;
  Color? _cachedInkColor;
  bool? _cachedDeferred;
  bool? _cachedUnclosedStreaming;
  bool? _cachedExpandedLongCode;
  String _cachedLabel = 'text';

  String get _trimmedCode => widget.code.endsWith('\n') ? widget.code.substring(0, widget.code.length - 1) : widget.code;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = context.featherColors;
    _brightness = Theme.of(context).brightness;
    _inkColor = c.ink;
    _isStreaming = _MarkdownStreamScope.of(context);
    _syncHighlight();
  }

  @override
  void didUpdateWidget(_FeatherCodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code ||
        oldWidget.language != widget.language ||
        oldWidget.closed != widget.closed) {
      _syncHighlight();
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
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

  void _syncHighlight() {
    final code = _trimmedCode;
    _syncCodeMetrics(code);
    final isFolded = _lineCount > _kInlineCodeFoldLineLimit && !_expandedLongCode && _previewEndOffset > 0;
    final displayCode = isFolded ? code.substring(0, _previewEndOffset) : code;
    final isUnclosedStreaming = !widget.closed && _isStreaming;
    final deferred = isUnclosedStreaming && displayCode.length > _kStreamingPlainCodeThreshold;

    if (_cachedSpan != null &&
        _cachedCode == displayCode &&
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

    final baseStyle = FeatherStyle.mono(fontSize: 12.5, height: 1.5, color: _inkColor);
    if (deferred) {
      _cachedSpan = TextSpan(text: displayCode, style: baseStyle);
      return;
    }

    final lang = FeatherMarkdownView.resolveLanguage(widget.language);
    if (lang == null || displayCode.length > _kHighlightMaxChars) {
      _cachedSpan = TextSpan(text: displayCode, style: baseStyle);
      return;
    }

    // Never insert unclosed streaming prefixes into the global LRU cache.
    if (isUnclosedStreaming || isFolded) {
      _cachedSpan = FeatherSyntaxCache.highlightUncached(
        lang: lang,
        brightness: _brightness,
        code: displayCode,
        baseStyle: baseStyle,
      );
      return;
    }

    _cachedSpan = FeatherSyntaxCache.highlight(
      lang: lang,
      brightness: _brightness,
      code: displayCode,
      baseStyle: baseStyle,
    );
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
        child: ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 34,
                padding: const EdgeInsets.only(left: 12, right: 6),
                decoration: BoxDecoration(
                  color: c.codeHeader,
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
                child: Text.rich(span),
              ),
              if (_lineCount > _kInlineCodeFoldLineLimit)
                Container(
                  decoration: BoxDecoration(
                    color: c.codeHeader,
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
      ),
    );
  }
}
