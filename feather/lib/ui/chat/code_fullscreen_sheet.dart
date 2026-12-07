import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/feather_theme.dart';
import 'markdown_view.dart';

/// Opens a full-height zoomable code viewer sheet with line numbers,
/// bidirectional scrolling, syntax highlighting, and 1-tap copy.
Future<void> showCodeFullscreenSheet(
  BuildContext context, {
  required String language,
  required String code,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => CodeFullscreenSheet(language: language, code: code),
  );
}

/// Full-height zoomable code viewer sheet with language pill, line count,
/// `A-` / `A+` font-size controls, 1-tap copy, pinned line-number gutter,
/// and smooth bidirectional scrolling.
class CodeFullscreenSheet extends StatefulWidget {
  const CodeFullscreenSheet({
    super.key,
    required this.language,
    required this.code,
  });

  static const double minFontSize = 9.0;
  static const double maxFontSize = 23.0;
  static const double defaultFontSize = 13.0;
  static const double fontSizeStep = 2.0;

  final String language;
  final String code;

  @override
  State<CodeFullscreenSheet> createState() => _CodeFullscreenSheetState();
}

class _CodeFullscreenSheetState extends State<CodeFullscreenSheet> {
  final ScrollController _verticalController = ScrollController();
  final ScrollController _horizontalController = ScrollController();

  double _fontSize = CodeFullscreenSheet.defaultFontSize;
  bool _softWrap = false;
  bool _copied = false;
  Timer? _copyResetTimer;

  late String _trimmedCode;
  late String _languageLabel;
  late int _lineCount;
  late String _lineNumbersText;

  TextSpan? _cachedSpan;
  Brightness? _cachedBrightness;
  double? _cachedFontSize;
  Color? _cachedInkColor;

  @override
  void initState() {
    super.initState();
    _prepareCodeMetadata();
  }

  @override
  void didUpdateWidget(CodeFullscreenSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code || oldWidget.language != widget.language) {
      _prepareCodeMetadata();
      _cachedSpan = null;
    }
  }

  @override
  void dispose() {
    _copyResetTimer?.cancel();
    _verticalController.dispose();
    _horizontalController.dispose();
    super.dispose();
  }

  void _prepareCodeMetadata() {
    final raw = widget.code;
    _trimmedCode = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    final trimmedLang = widget.language.trim();
    _languageLabel = trimmedLang.isEmpty ? 'text' : trimmedLang;
    _lineCount = _trimmedCode.isEmpty ? 1 : '\n'.allMatches(_trimmedCode).length + 1;
    _lineNumbersText = List<String>.generate(_lineCount, (i) => '${i + 1}').join('\n');
  }

  TextSpan _highlightedSpan(Brightness brightness, Color inkColor) {
    if (_cachedSpan != null &&
        _cachedBrightness == brightness &&
        _cachedFontSize == _fontSize &&
        _cachedInkColor == inkColor) {
      return _cachedSpan!;
    }

    _cachedBrightness = brightness;
    _cachedFontSize = _fontSize;
    _cachedInkColor = inkColor;

    final baseStyle = FeatherStyle.mono(
      fontSize: _fontSize,
      height: 1.55,
      color: inkColor,
    );
    final resolvedLang = FeatherMarkdownView.resolveLanguage(_languageLabel);
    if (resolvedLang == null || _trimmedCode.length > FeatherSyntaxCache.maxHighlightChars) {
      return _cachedSpan = TextSpan(text: _trimmedCode, style: baseStyle);
    }
    return _cachedSpan = FeatherSyntaxCache.highlightWithStyle(
      lang: resolvedLang,
      brightness: brightness,
      code: _trimmedCode,
      baseStyle: baseStyle,
    );
  }

  void _zoomOut() {
    if (_fontSize <= CodeFullscreenSheet.minFontSize) return;
    setState(() {
      _fontSize = (_fontSize - CodeFullscreenSheet.fontSizeStep).clamp(
        CodeFullscreenSheet.minFontSize,
        CodeFullscreenSheet.maxFontSize,
      );
    });
  }

  void _zoomIn() {
    if (_fontSize >= CodeFullscreenSheet.maxFontSize) return;
    setState(() {
      _fontSize = (_fontSize + CodeFullscreenSheet.fontSizeStep).clamp(
        CodeFullscreenSheet.minFontSize,
        CodeFullscreenSheet.maxFontSize,
      );
    });
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: _trimmedCode)));
    setState(() => _copied = true);
    _copyResetTimer?.cancel();
    _copyResetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final brightness = Theme.of(context).brightness;
    final span = _highlightedSpan(brightness, c.ink);
    final lineNumberStyle = FeatherStyle.mono(
      fontSize: _fontSize,
      height: 1.55,
      color: c.inkMuted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final strutStyle = StrutStyle.fromTextStyle(
      lineNumberStyle,
      forceStrutHeight: true,
    );
    final canZoomOut = _fontSize > CodeFullscreenSheet.minFontSize;
    final canZoomIn = _fontSize < CodeFullscreenSheet.maxFontSize;
    final lineLabel = '$_lineCount ${_lineCount == 1 ? 'line' : 'lines'}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;
        final textScale = MediaQuery.textScalerOf(context).scale(14) / 14.0;
        final useCompactHeader = constraints.maxWidth < 460 || textScale > 1.15;

        final langPill = Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: c.border, width: 1),
          ),
          child: Text(
            _languageLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: FeatherStyle.mono(
              fontSize: 11.5,
              height: 1.2,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
        );

        final lineCountText = Text(
          lineLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: FeatherStyle.mono(
            fontSize: 11,
            height: 1.2,
            color: c.inkMuted,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );

        final zoomControl = Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ZoomButton(
                label: 'A-',
                tooltip: 'Decrease font size',
                enabled: canZoomOut,
                onTap: _zoomOut,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '${_fontSize.round()}px',
                  style: FeatherStyle.mono(
                    fontSize: 10.5,
                    height: 1.2,
                    color: c.inkMuted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              _ZoomButton(
                label: 'A+',
                tooltip: 'Increase font size',
                enabled: canZoomIn,
                onTap: _zoomIn,
              ),
            ],
          ),
        );

        final wrapToggle = Tooltip(
          message: _softWrap ? 'Disable line wrap' : 'Enable line wrap',
          child: Semantics(
            button: true,
            toggled: _softWrap,
            label: _softWrap ? 'Disable line wrap' : 'Enable line wrap',
            child: InkWell(
              onTap: () => setState(() => _softWrap = !_softWrap),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: _softWrap ? c.accentSoft : c.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: _softWrap ? c.accent : c.border, width: 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.wrap_text_rounded,
                      size: 13.5,
                      color: _softWrap ? c.accent : c.inkSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Wrap',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: _softWrap ? FontWeight.w600 : FontWeight.w500,
                        color: _softWrap ? c.accent : c.inkSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final copyButton = Tooltip(
          message: _copied ? 'Copied' : 'Copy code',
          child: InkWell(
            onTap: _copy,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.border, width: 1),
              ),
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
        );

        final closeButton = IconButton(
          tooltip: 'Close',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          padding: EdgeInsets.zero,
          onPressed: () {
            final nav = Navigator.of(context);
            if (nav.canPop()) nav.pop();
          },
          icon: Icon(Icons.close_rounded, size: 19, color: c.inkSecondary),
        );

        return SizedBox(
          height: maxHeight * 0.92,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                child: useCompactHeader
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Flexible(child: langPill),
                              const SizedBox(width: 8),
                              Expanded(child: lineCountText),
                              const SizedBox(width: 4),
                              closeButton,
                            ],
                          ),
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [zoomControl, wrapToggle, copyButton],
                            ),
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(flex: 2, child: langPill),
                                const SizedBox(width: 8),
                                Flexible(child: lineCountText),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          zoomControl,
                          const SizedBox(width: 6),
                          wrapToggle,
                          const SizedBox(width: 6),
                          copyButton,
                          closeButton,
                        ],
                      ),
              ),
              Divider(color: c.border, height: 1),
              Expanded(
                child: Container(
                  color: c.codeBg,
                  child: Scrollbar(
                    controller: _verticalController,
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      controller: _verticalController,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: _softWrap
                          ? Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                              child: SelectionArea(
                                child: Text.rich(
                                  span,
                                  softWrap: true,
                                  strutStyle: strutStyle,
                                ),
                              ),
                            )
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  padding: const EdgeInsets.only(left: 12, right: 10),
                                  decoration: BoxDecoration(
                                    border: Border(right: BorderSide(color: c.border, width: 1)),
                                  ),
                                  child: Text(
                                    _lineNumbersText,
                                    textAlign: TextAlign.right,
                                    style: lineNumberStyle,
                                    strutStyle: strutStyle,
                                  ),
                                ),
                                Expanded(
                                  child: SingleChildScrollView(
                                    controller: _horizontalController,
                                    scrollDirection: Axis.horizontal,
                                    padding: const EdgeInsets.symmetric(horizontal: 14),
                                    child: SelectionArea(
                                      child: Text.rich(
                                        span,
                                        softWrap: false,
                                        strutStyle: strutStyle,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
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

class _ZoomButton extends StatelessWidget {
  const _ZoomButton({
    required this.label,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(7),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
          child: Text(
            label,
            style: FeatherStyle.mono(
              fontSize: 11.5,
              height: 1.2,
              fontWeight: FontWeight.w600,
              color: enabled ? c.ink : c.inkMuted.withValues(alpha: 0.45),
            ),
          ),
        ),
      ),
    );
  }
}
