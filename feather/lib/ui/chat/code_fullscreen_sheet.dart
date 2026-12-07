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
  static const int _kChunkLineCount = 40;
  static const int _kChunkCacheCapacity = 24;

  final ScrollController _verticalController = ScrollController();
  final _SyncedHorizontalScrollGroup _horizontalSync = _SyncedHorizontalScrollGroup();

  double _fontSize = CodeFullscreenSheet.defaultFontSize;
  bool _softWrap = false;
  bool _copied = false;
  Timer? _copyResetTimer;

  late String _trimmedCode;
  late String _languageLabel;
  String? _resolvedLang;
  late int _lineCount;
  List<({int start, int end, int firstLine, int lineCount})> _chunks = const [];

  final Map<int, TextSpan> _chunkTokenCache = <int, TextSpan>{};
  final Map<int, TextSpan> _chunkStyledCache = <int, TextSpan>{};
  final Map<int, String> _chunkLineNumbersCache = <int, String>{};
  Brightness? _cachedChunkBrightness;
  TextStyle? _cachedStyledBaseStyle;
  TextSpan? _cachedSinglePlainSpan;
  TextStyle? _cachedSinglePlainStyle;

  double? _cachedGutterWidth;
  double? _cachedGutterFontSize;
  double? _cachedGutterTextScale;
  int? _cachedGutterDigits;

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
      _chunkTokenCache.clear();
      _chunkStyledCache.clear();
      _chunkLineNumbersCache.clear();
      _cachedChunkBrightness = null;
      _cachedStyledBaseStyle = null;
      _cachedSinglePlainSpan = null;
      _cachedSinglePlainStyle = null;
      _horizontalSync.resetOffset();
    }
  }

  @override
  void dispose() {
    _copyResetTimer?.cancel();
    _verticalController.dispose();
    _horizontalSync.dispose();
    super.dispose();
  }

  void _prepareCodeMetadata() {
    final raw = widget.code;
    _trimmedCode = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    final trimmedLang = widget.language.trim();
    _languageLabel = trimmedLang.isEmpty ? 'text' : trimmedLang;
    _resolvedLang = FeatherMarkdownView.resolveLanguage(_languageLabel);

    final code = _trimmedCode;
    final len = code.length;
    if (len == 0) {
      _lineCount = 1;
      _chunks = const [(start: 0, end: 0, firstLine: 1, lineCount: 1)];
      return;
    }

    // Index 40-line chunk boundaries in a single indexOf('\n') pass without
    // allocating a per-line String array or full line-number string upfront.
    final chunks = <({int start, int end, int firstLine, int lineCount})>[];
    var pos = 0;
    var chunkStart = 0;
    var chunkFirstLine = 1;
    var linesInChunk = 0;
    var totalLines = 0;
    while (true) {
      final nl = code.indexOf('\n', pos);
      linesInChunk++;
      totalLines++;
      if (nl < 0) {
        chunks.add((start: chunkStart, end: len, firstLine: chunkFirstLine, lineCount: linesInChunk));
        break;
      }
      if (linesInChunk == _kChunkLineCount) {
        chunks.add((start: chunkStart, end: nl, firstLine: chunkFirstLine, lineCount: linesInChunk));
        chunkStart = nl + 1;
        chunkFirstLine = totalLines + 1;
        linesInChunk = 0;
      }
      pos = nl + 1;
    }
    _lineCount = totalLines;
    _chunks = chunks;
  }

  double _measureGutterDigitsWidth(TextStyle lineNumberStyle, TextScaler textScaler) {
    final digits = _lineCount.toString().length;
    final scaleFactor = textScaler.scale(14.0) / 14.0;
    if (_cachedGutterWidth != null &&
        _cachedGutterFontSize == _fontSize &&
        _cachedGutterTextScale == scaleFactor &&
        _cachedGutterDigits == digits) {
      return _cachedGutterWidth!;
    }
    final painter = TextPainter(
      text: TextSpan(text: '8' * digits, style: lineNumberStyle),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final measuredWidth = painter.width;
    painter.dispose();
    _cachedGutterFontSize = _fontSize;
    _cachedGutterTextScale = scaleFactor;
    _cachedGutterDigits = digits;
    return _cachedGutterWidth = measuredWidth;
  }

  String _lineNumbersForChunk(int chunkIndex) {
    final cached = _chunkLineNumbersCache.remove(chunkIndex);
    if (cached != null) {
      _chunkLineNumbersCache[chunkIndex] = cached;
      return cached;
    }
    final chunk = _chunks[chunkIndex];
    final buf = StringBuffer();
    for (var i = 0; i < chunk.lineCount; i++) {
      if (i > 0) buf.write('\n');
      buf.write(chunk.firstLine + i);
    }
    final built = buf.toString();
    _chunkLineNumbersCache[chunkIndex] = built;
    if (_chunkLineNumbersCache.length > _kChunkCacheCapacity) {
      _chunkLineNumbersCache.remove(_chunkLineNumbersCache.keys.first);
    }
    return built;
  }

  TextSpan _spanForChunk(int chunkIndex, Brightness brightness, TextStyle baseStyle) {
    final resolvedLang = _resolvedLang;
    final canHighlight = resolvedLang != null && _trimmedCode.length <= FeatherSyntaxCache.maxHighlightChars;

    if (_chunks.length == 1) {
      if (!canHighlight) {
        if (_cachedSinglePlainSpan != null && _cachedSinglePlainStyle == baseStyle) {
          return _cachedSinglePlainSpan!;
        }
        _cachedSinglePlainStyle = baseStyle;
        return _cachedSinglePlainSpan = TextSpan(text: _trimmedCode, style: baseStyle);
      }
      return FeatherSyntaxCache.highlightWithStyle(
        lang: resolvedLang,
        brightness: brightness,
        code: _trimmedCode,
        baseStyle: baseStyle,
      );
    }

    if (_cachedChunkBrightness != brightness) {
      _chunkTokenCache.clear();
      _chunkStyledCache.clear();
      _cachedChunkBrightness = brightness;
      _cachedStyledBaseStyle = baseStyle;
    } else if (_cachedStyledBaseStyle != baseStyle) {
      _chunkStyledCache.clear();
      _cachedStyledBaseStyle = baseStyle;
    }

    final cachedStyled = _chunkStyledCache.remove(chunkIndex);
    if (cachedStyled != null) {
      _chunkStyledCache[chunkIndex] = cachedStyled;
      final tokenHit = _chunkTokenCache.remove(chunkIndex);
      if (tokenHit != null) {
        _chunkTokenCache[chunkIndex] = tokenHit;
      }
      return cachedStyled;
    }

    TextSpan? tokenSpan = _chunkTokenCache.remove(chunkIndex);
    if (tokenSpan == null) {
      final chunk = _chunks[chunkIndex];
      final chunkText = _trimmedCode.substring(chunk.start, chunk.end);
      tokenSpan = canHighlight
          ? FeatherSyntaxCache.highlightTokenSpanUncached(
              lang: resolvedLang,
              brightness: brightness,
              code: chunkText,
            )
          : TextSpan(text: chunkText);
    }
    _chunkTokenCache[chunkIndex] = tokenSpan;
    if (_chunkTokenCache.length > _kChunkCacheCapacity) {
      final evicted = _chunkTokenCache.keys.first;
      _chunkTokenCache.remove(evicted);
      _chunkStyledCache.remove(evicted);
    }

    final styled = TextSpan(
      text: tokenSpan.text,
      children: tokenSpan.children,
      style: baseStyle,
    );
    _chunkStyledCache[chunkIndex] = styled;
    if (_chunkStyledCache.length > _kChunkCacheCapacity) {
      _chunkStyledCache.remove(_chunkStyledCache.keys.first);
    }
    return styled;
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
    final codeBaseStyle = FeatherStyle.mono(
      fontSize: _fontSize,
      height: 1.55,
      color: c.ink,
    );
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
    final textScaler = MediaQuery.textScalerOf(context);
    final gutterDigitsWidth = _softWrap ? 0.0 : _measureGutterDigitsWidth(lineNumberStyle, textScaler);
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
                    child: _softWrap
                        ? SelectionArea(
                            child: ListView.builder(
                              controller: _verticalController,
                              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                              itemCount: _chunks.length,
                              itemBuilder: (context, index) {
                                final span = _spanForChunk(index, brightness, codeBaseStyle);
                                return Text.rich(
                                  span,
                                  softWrap: true,
                                  strutStyle: strutStyle,
                                );
                              },
                            ),
                          )
                        : ListView.builder(
                            controller: _verticalController,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            itemCount: _chunks.length,
                            itemBuilder: (context, index) {
                              final span = _spanForChunk(index, brightness, codeBaseStyle);
                              final lineNumbers = _lineNumbersForChunk(index);
                              return _CodeChunkRow(
                                key: ValueKey<int>(index),
                                syncGroup: _horizontalSync,
                                lineNumbers: lineNumbers,
                                lineNumberStyle: lineNumberStyle,
                                gutterDigitsWidth: gutterDigitsWidth,
                                borderColor: c.border,
                                span: span,
                                strutStyle: strutStyle,
                              );
                            },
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

class _SyncedHorizontalScrollGroup {
  final Set<ScrollController> _controllers = <ScrollController>{};
  final Map<ScrollController, VoidCallback> _listeners = <ScrollController, VoidCallback>{};
  double _offset = 0.0;
  bool _syncing = false;

  ScrollController attach() {
    final controller = ScrollController(initialScrollOffset: _offset);
    void listener() => _onScroll(controller);
    controller.addListener(listener);
    _controllers.add(controller);
    _listeners[controller] = listener;
    return controller;
  }

  void detach(ScrollController controller) {
    final listener = _listeners.remove(controller);
    if (listener != null) {
      controller.removeListener(listener);
    }
    _controllers.remove(controller);
    controller.dispose();
  }

  void resetOffset() {
    _offset = 0.0;
  }

  void dispose() {
    for (final entry in _listeners.entries) {
      entry.key.removeListener(entry.value);
    }
    _listeners.clear();
    _controllers.clear();
  }

  void _onScroll(ScrollController source) {
    if (_syncing || !source.hasClients) return;
    final next = source.offset;
    if ((next - _offset).abs() < 0.5) return;
    _offset = next;
    _syncing = true;
    try {
      for (final other in _controllers) {
        if (identical(other, source) || !other.hasClients) continue;
        final pos = other.position;
        if (!pos.hasContentDimensions) continue;
        final clamped = next.clamp(pos.minScrollExtent, pos.maxScrollExtent);
        if ((pos.pixels - clamped).abs() > 0.5) {
          other.jumpTo(clamped);
        }
      }
    } finally {
      _syncing = false;
    }
  }
}

class _CodeChunkRow extends StatefulWidget {
  const _CodeChunkRow({
    super.key,
    required this.syncGroup,
    required this.lineNumbers,
    required this.lineNumberStyle,
    required this.gutterDigitsWidth,
    required this.borderColor,
    required this.span,
    required this.strutStyle,
  });

  final _SyncedHorizontalScrollGroup syncGroup;
  final String lineNumbers;
  final TextStyle lineNumberStyle;
  final double gutterDigitsWidth;
  final Color borderColor;
  final TextSpan span;
  final StrutStyle strutStyle;

  @override
  State<_CodeChunkRow> createState() => _CodeChunkRowState();
}

class _CodeChunkRowState extends State<_CodeChunkRow> {
  late ScrollController _horizontalController;

  @override
  void initState() {
    super.initState();
    _horizontalController = widget.syncGroup.attach();
  }

  @override
  void didUpdateWidget(_CodeChunkRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.syncGroup, widget.syncGroup)) {
      oldWidget.syncGroup.detach(_horizontalController);
      _horizontalController = widget.syncGroup.attach();
    }
  }

  @override
  void dispose() {
    widget.syncGroup.detach(_horizontalController);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.only(left: 12, right: 10),
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: widget.borderColor, width: 1)),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: widget.gutterDigitsWidth),
            child: Text(
              widget.lineNumbers,
              textAlign: TextAlign.right,
              style: widget.lineNumberStyle,
              strutStyle: widget.strutStyle,
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            controller: _horizontalController,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: SelectionArea(
              child: Text.rich(
                widget.span,
                softWrap: false,
                strutStyle: widget.strutStyle,
              ),
            ),
          ),
        ),
      ],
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
