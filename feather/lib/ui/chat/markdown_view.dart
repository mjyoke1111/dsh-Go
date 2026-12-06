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

const int _kHighlightMaxChars = 16000;

/// Focused 21-language highlighter keeping AOT binary size lean.
final Highlight _highlight = Highlight()
  ..registerLanguages({
    'bash': langBash,
    'c': langC,
    'cpp': langCpp,
    'css': langCss,
    'dart': langDart,
    'diff': langDiff,
    'dockerfile': langDockerfile,
    'go': langGo,
    'java': langJava,
    'javascript': langJavascript,
    'json': langJson,
    'kotlin': langKotlin,
    'markdown': langMarkdown,
    'python': langPython,
    'rust': langRust,
    'shell': langShell,
    'sql': langSql,
    'swift': langSwift,
    'typescript': langTypescript,
    'xml': langXml,
    'yaml': langYaml,
  });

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

String? _resolveLanguage(String? raw) {
  if (raw == null) return null;
  final token = raw.trim().toLowerCase().split(RegExp(r'\s+')).firstOrNull;
  if (token == null || token.isEmpty) return null;
  final mapped = _languageAliases[token] ?? token;
  return _highlight.listLanguages().contains(mapped) ? mapped : null;
}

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

/// Clean, lean assistant Markdown renderer using `gpt_markdown` and `re_highlight`.
class FeatherMarkdownView extends StatelessWidget {
  const FeatherMarkdownView({
    super.key,
    required this.text,
    this.selectable = true,
    this.compact = false,
  });

  final String text;
  final bool selectable;
  final bool compact;

  static void _onLinkTap(String url, String title) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https' && scheme != 'mailto') return;
    unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
  }

  static Widget _codeBuilder(BuildContext context, String name, String code, bool closed) {
    return _FeatherCodeBlock(language: name, code: code);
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

  GptMarkdownThemeData _themeData(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.featherColors;
    final scale = compact ? 0.88 : 1.0;

    TextStyle heading(double size) => TextStyle(
      fontSize: size * scale,
      fontWeight: FontWeight.w600,
      height: 1.4,
      color: compact ? c.inkSecondary : c.ink,
    );

    return GptMarkdownThemeData(
      brightness: theme.brightness,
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
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final bodyStyle = TextStyle(
      fontSize: compact ? 13 : 15,
      height: compact ? 1.5 : 1.55,
      color: compact ? c.inkSecondary : c.ink,
    );

    Widget content = GptMarkdownTheme(
      gptThemeData: _themeData(context),
      child: GptMarkdown(
        text,
        style: bodyStyle,
        followLinkColor: false,
        onLinkTap: _onLinkTap,
        codeBuilder: _codeBuilder,
        checkboxBuilder: _checkboxBuilder,
      ),
    );

    if (selectable && SelectionContainer.maybeOf(context) == null) {
      content = SelectionArea(child: content);
    }
    return content;
  }
}

class _FeatherCodeBlock extends StatefulWidget {
  const _FeatherCodeBlock({required this.language, required this.code});

  final String language;
  final String code;

  @override
  State<_FeatherCodeBlock> createState() => _FeatherCodeBlockState();
}

class _FeatherCodeBlockState extends State<_FeatherCodeBlock> {
  bool _copied = false;
  Timer? _resetTimer;

  String get _trimmedCode => widget.code.endsWith('\n') ? widget.code.substring(0, widget.code.length - 1) : widget.code;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: _trimmedCode)));
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  TextSpan _buildSpan(String code, Brightness brightness, TextStyle baseStyle) {
    final lang = _resolveLanguage(widget.language);
    if (lang == null || code.length > _kHighlightMaxChars) {
      return TextSpan(text: code, style: baseStyle);
    }
    try {
      final result = _highlight.highlight(code: code, language: lang);
      final renderer = TextSpanRenderer(baseStyle, brightness == Brightness.dark ? _darkSyntax : _lightSyntax);
      result.render(renderer);
      return renderer.span ?? TextSpan(text: code, style: baseStyle);
    } catch (_) {
      return TextSpan(text: code, style: baseStyle);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final brightness = Theme.of(context).brightness;
    final code = _trimmedCode;
    final rawLabel = widget.language.trim().split(RegExp(r'\s+')).firstOrNull;
    final label = (rawLabel == null || rawLabel.isEmpty) ? 'text' : rawLabel;
    final baseStyle = FeatherStyle.mono(fontSize: 12.5, height: 1.5, color: c.ink);
    final span = _buildSpan(code, brightness, baseStyle);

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
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FeatherStyle.mono(fontSize: 11.5, height: 1.2, color: c.inkSecondary),
                      ),
                    ),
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
            ],
          ),
        ),
      ),
    );
  }
}
