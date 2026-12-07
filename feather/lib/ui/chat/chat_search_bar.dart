import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/feather_theme.dart';

/// Collapsible in-chat search strip with live match counter and prev/next navigation.
class ChatSearchBar extends StatelessWidget {
  const ChatSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hasQuery,
    required this.matchCount,
    required this.currentMatchIndex,
    required this.onChanged,
    required this.onPrevious,
    required this.onNext,
    required this.onClose,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool hasQuery;
  final int matchCount;
  final int currentMatchIndex;
  final ValueChanged<String> onChanged;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final canNavigate = matchCount > 0;
    final counterLabel = !hasQuery
        ? ''
        : (matchCount == 0 ? '0 / 0' : '${currentMatchIndex + 1} / $matchCount');

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): onClose,
      },
      child: Container(
        height: 44,
        padding: const EdgeInsets.only(left: 12, right: 6),
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(bottom: BorderSide(color: c.border, width: 1)),
        ),
        child: Row(
          children: [
            Icon(Icons.search_rounded, size: 17, color: c.inkMuted),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                onChanged: onChanged,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) {
                  if (canNavigate) onNext();
                },
                style: TextStyle(fontSize: 13.5, color: c.ink),
                decoration: InputDecoration(
                  hintText: 'Search messages...',
                  hintStyle: TextStyle(fontSize: 13.5, color: c.inkMuted),
                  filled: false,
                  isCollapsed: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
            if (counterLabel.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(
                counterLabel,
                style: FeatherStyle.mono(
                  fontSize: 11.5,
                  height: 1.2,
                  color: matchCount == 0 ? c.inkMuted : c.inkSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Previous match',
              onPressed: canNavigate ? onPrevious : null,
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 19,
                color: canNavigate ? c.inkSecondary : c.inkMuted.withValues(alpha: 0.45),
              ),
            ),
            IconButton(
              tooltip: 'Next match',
              onPressed: canNavigate ? onNext : null,
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 19,
                color: canNavigate ? c.inkSecondary : c.inkMuted.withValues(alpha: 0.45),
              ),
            ),
            IconButton(
              tooltip: 'Close search',
              onPressed: onClose,
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              padding: EdgeInsets.zero,
              icon: Icon(Icons.close_rounded, size: 17, color: c.inkSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
