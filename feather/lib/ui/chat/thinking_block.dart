import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/haptics.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';

/// DeepSeek-style collapsible reasoning/thinking block.
///
/// Auto-expands while actively streaming reasoning before answer text arrives,
/// collapses automatically once answered, persists user expand/collapse choices
/// via [PageStorage] across sliver transitions, renders lightweight [Text]
/// while streaming and [SelectableText] once settled, and provides 1-tap copy.
class ThinkingBlock extends StatefulWidget {
  const ThinkingBlock({
    super.key,
    required this.reasoning,
    required this.streaming,
    required this.hasAnswerText,
    this.storageKey,
  });

  final String reasoning;
  final bool streaming;
  final bool hasAnswerText;

  /// Optional [PageStorage] identifier to preserve expand/collapse state across
  /// `_LiveTailSliver` -> `_SettledItemsSliver` transitions.
  final Object? storageKey;

  @override
  State<ThinkingBlock> createState() => _ThinkingBlockState();
}

class _ThinkingBlockState extends State<ThinkingBlock> {
  bool? _userExpanded;
  Object? _restoredStorageKey;
  bool _copied = false;
  Timer? _copyTimer;
  String? _cachedRawReasoning;
  String _cachedTrimmedReasoning = '';

  bool get _isActivelyThinking => widget.streaming && !widget.hasAnswerText;
  bool get _expanded => _userExpanded ?? _isActivelyThinking;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _restoreStoredExpandedState();
  }

  @override
  void didUpdateWidget(ThinkingBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.storageKey != widget.storageKey) {
      _restoredStorageKey = null;
      _userExpanded = null;
      _restoreStoredExpandedState();
    }
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  static bool _hasNonWhitespace(String s) {
    final len = s.length;
    for (var i = 0; i < len; i++) {
      final c = s.codeUnitAt(i);
      if (c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) return true;
    }
    return false;
  }

  String _settledTrimmedReasoning() {
    final raw = widget.reasoning;
    if (identical(raw, _cachedRawReasoning)) {
      return _cachedTrimmedReasoning;
    }
    _cachedRawReasoning = raw;
    return _cachedTrimmedReasoning = raw.trim();
  }

  void _restoreStoredExpandedState() {
    final key = widget.storageKey;
    if (key == null || key == _restoredStorageKey) return;
    _restoredStorageKey = key;
    final stored = PageStorage.maybeOf(context)?.readState(context, identifier: key);
    if (stored is bool) {
      _userExpanded = stored;
    }
  }

  void _toggleExpanded(bool currentlyExpanded) {
    var hapticsEnabled = true;
    try {
      hapticsEnabled = ProviderScope.containerOf(context, listen: false).read(settingsProvider).hapticsEnabled;
    } on Object {
      // Standalone widget tests may mount ThinkingBlock without a ProviderScope.
    }
    FeatherHaptics.selection(hapticsEnabled);
    final next = !currentlyExpanded;
    setState(() => _userExpanded = next);
    final key = widget.storageKey;
    if (key != null) {
      PageStorage.maybeOf(context)?.writeState(context, next, identifier: key);
    }
  }

  void _copyReasoning() {
    final trimmed = widget.reasoning.trim();
    if (trimmed.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: trimmed)));
    setState(() => _copied = true);
    _copyTimer?.cancel();
    _copyTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final expanded = _expanded;
    final active = _isActivelyThinking;
    final streaming = widget.streaming;
    final hasReasoning = streaming
        ? _hasNonWhitespace(widget.reasoning)
        : _settledTrimmedReasoning().isNotEmpty;
    final reasoningStyle = TextStyle(
      fontSize: 13,
      height: 1.5,
      color: c.inkSecondary,
    );

    final Widget reasoningBody = expanded
        ? Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: active ? c.accent : c.border,
                    width: 2,
                  ),
                ),
              ),
              child: streaming
                  ? Text(widget.reasoning, style: reasoningStyle)
                  : SelectableText(_settledTrimmedReasoning(), style: reasoningStyle),
            ),
          )
        : const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: InkWell(
                  onTap: () => _toggleExpanded(expanded),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (active) ...[
                          _ActivePulseDot(color: c.accent),
                          const SizedBox(width: 7),
                        ] else ...[
                          Icon(Icons.psychology_alt_outlined, size: 15, color: c.inkMuted),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            active ? 'Thinking...' : 'Thought process',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: active ? c.ink : c.inkSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 3),
                        AnimatedRotation(
                          turns: expanded ? 0.5 : 0.0,
                          duration: FeatherStyle.animFast,
                          curve: FeatherStyle.animCurve,
                          child: Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: c.inkMuted),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (hasReasoning) ...[
                const SizedBox(width: 4),
                Tooltip(
                  message: _copied ? 'Copied' : 'Copy reasoning',
                  child: InkWell(
                    onTap: _copyReasoning,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _copied ? Icons.check_rounded : Icons.copy_rounded,
                            size: 12.5,
                            color: _copied ? c.success : c.inkMuted,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            _copied ? 'Copied' : 'Copy',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: _copied ? c.success : c.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          // Avoid restarting AnimatedSize tickers on every streaming line wrap.
          if (active && expanded)
            reasoningBody
          else
            AnimatedSize(
              duration: FeatherStyle.animMedium,
              curve: FeatherStyle.animCurve,
              alignment: Alignment.topCenter,
              child: reasoningBody,
            ),
        ],
      ),
    );
  }
}

/// Isolated pulsing status dot mounted only while reasoning is actively
/// streaming so settled [ThinkingBlock] history holds zero [Ticker]s.
class _ActivePulseDot extends StatefulWidget {
  const _ActivePulseDot({required this.color});

  final Color color;

  @override
  State<_ActivePulseDot> createState() => _ActivePulseDotState();
}

class _ActivePulseDotState extends State<_ActivePulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 950),
  )..repeat(reverse: true);
  late final Animation<double> _opacity = Tween<double>(begin: 0.35, end: 1.0).animate(_pulse);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
    );
  }
}
