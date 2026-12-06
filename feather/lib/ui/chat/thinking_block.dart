import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/haptics.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';

/// DeepSeek-style collapsible reasoning/thinking block.
///
/// Auto-expands while actively streaming reasoning before answer text arrives,
/// collapses automatically once answered, renders lightweight [Text] while
/// streaming and [SelectableText] once settled, and lets the user toggle anytime.
class ThinkingBlock extends StatefulWidget {
  const ThinkingBlock({
    super.key,
    required this.reasoning,
    required this.streaming,
    required this.hasAnswerText,
  });

  final String reasoning;
  final bool streaming;
  final bool hasAnswerText;

  @override
  State<ThinkingBlock> createState() => _ThinkingBlockState();
}

class _ThinkingBlockState extends State<ThinkingBlock> with SingleTickerProviderStateMixin {
  bool? _userExpanded;
  late final AnimationController _pulse;
  late final Animation<double> _pulseOpacity;

  bool get _isActivelyThinking => widget.streaming && !widget.hasAnswerText;
  bool get _expanded => _userExpanded ?? _isActivelyThinking;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 950));
    _pulseOpacity = Tween<double>(begin: 0.35, end: 1.0).animate(_pulse);
    if (_isActivelyThinking) _pulse.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(ThinkingBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isActivelyThinking) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else if (_pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 1.0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  void _toggleExpanded(bool currentlyExpanded) {
    var hapticsEnabled = true;
    try {
      hapticsEnabled = ProviderScope.containerOf(context, listen: false).read(settingsProvider).hapticsEnabled;
    } on Object {
      // Standalone widget tests may mount ThinkingBlock without a ProviderScope.
    }
    FeatherHaptics.selection(hapticsEnabled);
    setState(() => _userExpanded = !currentlyExpanded);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final expanded = _expanded;
    final active = _isActivelyThinking;
    final reasoningStyle = TextStyle(
      fontSize: 13,
      height: 1.5,
      color: c.inkSecondary,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => _toggleExpanded(expanded),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (active) ...[
                    FadeTransition(
                      opacity: _pulseOpacity,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                      ),
                    ),
                    const SizedBox(width: 7),
                  ] else ...[
                    Icon(Icons.psychology_alt_outlined, size: 15, color: c.inkMuted),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    active ? 'Thinking...' : 'Thought process',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: active ? c.ink : c.inkSecondary,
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
          AnimatedSize(
            duration: FeatherStyle.animMedium,
            curve: FeatherStyle.animCurve,
            alignment: Alignment.topCenter,
            child: expanded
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
                      child: widget.streaming
                          ? Text(widget.reasoning.trim(), style: reasoningStyle)
                          : SelectableText(widget.reasoning.trim(), style: reasoningStyle),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
