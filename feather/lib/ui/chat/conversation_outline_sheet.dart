import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../theme/feather_theme.dart';

/// Summarized metadata for a single User turn and its following Assistant/Tool
/// activity inside a conversation.
class ConversationTurnEntry {
  const ConversationTurnEntry({
    required this.turnNumber,
    required this.itemIndex,
    required this.itemKey,
    required this.promptPreview,
    required this.time,
    this.toolCount = 0,
    this.failedToolCount = 0,
    this.hasReasoning = false,
    this.hasError = false,
    this.assistantCount = 0,
    this.attachmentCount = 0,
  });

  final int turnNumber;
  final int itemIndex;
  final String itemKey;
  final String promptPreview;
  final DateTime time;
  final int toolCount;
  final int failedToolCount;
  final bool hasReasoning;
  final bool hasError;
  final int assistantCount;
  final int attachmentCount;
}

final RegExp _kOutlineWhitespace = RegExp(r'\s+');
const int _kOutlinePreviewSliceChars = 300;

bool _outlineIsWhitespace(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C;

bool _outlineHasNonWhitespace(String s) {
  final len = s.length;
  for (var i = 0; i < len; i++) {
    if (!_outlineIsWhitespace(s.codeUnitAt(i))) return true;
  }
  return false;
}

String _outlinePromptPreview(String text) {
  final len = text.length;
  var start = 0;
  while (start < len && _outlineIsWhitespace(text.codeUnitAt(start))) {
    start++;
  }
  if (start >= len) return '';
  var end = math.min(len, start + _kOutlinePreviewSliceChars);
  if (end > start && end < len) {
    final prev = text.codeUnitAt(end - 1);
    if (prev >= 0xD800 && prev <= 0xDBFF) {
      end--;
    }
  }
  final slice = (start == 0 && end == len) ? text : text.substring(start, end);
  return slice.replaceAll(_kOutlineWhitespace, ' ').trim();
}

/// Extracts an ordered list of User turns and per-turn activity badges from [items].
List<ConversationTurnEntry> buildConversationOutline(List<ChatItem> items) {
  final turns = <ConversationTurnEntry>[];
  var index = 0;
  while (index < items.length) {
    final item = items[index];
    if (item is! UserChatItem) {
      index++;
      continue;
    }

    final userIndex = index;
    var toolCount = 0;
    var failedToolCount = 0;
    var hasReasoning = false;
    var hasError = false;
    var assistantCount = 0;

    var next = index + 1;
    while (next < items.length && items[next] is! UserChatItem) {
      final child = items[next];
      switch (child) {
        case AssistantChatItem():
          assistantCount++;
          if (!hasReasoning && _outlineHasNonWhitespace(child.reasoning)) {
            hasReasoning = true;
          }
        case ToolChatItem():
          toolCount++;
          if (child.status == ToolStatus.failed ||
              child.status == ToolStatus.denied ||
              child.failure != null) {
            failedToolCount++;
            hasError = true;
          }
        case NoticeChatItem():
          if (child.kind == 'error' || child.kind == 'blocked' || child.failure != null) {
            hasError = true;
          }
        case UserChatItem():
          break;
      }
      next++;
    }

    final attachmentCount = item.images.length + item.files.length;
    final cleaned = _outlinePromptPreview(item.text);
    final preview = cleaned.isNotEmpty
        ? cleaned
        : attachmentCount > 0
            ? '[$attachmentCount ${attachmentCount == 1 ? 'attachment' : 'attachments'}]'
            : '(Empty prompt)';

    turns.add(
      ConversationTurnEntry(
        turnNumber: turns.length + 1,
        itemIndex: userIndex,
        itemKey: item.key,
        promptPreview: preview,
        time: item.time,
        toolCount: toolCount,
        failedToolCount: failedToolCount,
        hasReasoning: hasReasoning,
        hasError: hasError,
        assistantCount: assistantCount,
        attachmentCount: attachmentCount,
      ),
    );
    index = next;
  }

  return List<ConversationTurnEntry>.unmodifiable(turns);
}

/// Opens the [ConversationOutlineSheet] modal bottom sheet and jumps to the
/// selected turn's item in the message list.
Future<void> showConversationOutlineSheet(
  BuildContext context, {
  required List<ChatItem> items,
  required void Function(String itemKey, int itemIndex) onJumpToItem,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => ConversationOutlineSheet(
      items: items,
      onJumpToItem: (itemKey, itemIndex) {
        Navigator.of(sheetContext).pop();
        onJumpToItem(itemKey, itemIndex);
      },
    ),
  );
}

/// Lists every User turn in the active conversation with prompt preview,
/// tool counts, and reasoning/error badges for instant turn navigation.
class ConversationOutlineSheet extends StatefulWidget {
  const ConversationOutlineSheet({
    super.key,
    required this.items,
    required this.onJumpToItem,
  });

  final List<ChatItem> items;
  final void Function(String itemKey, int itemIndex) onJumpToItem;

  @override
  State<ConversationOutlineSheet> createState() => _ConversationOutlineSheetState();
}

class _ConversationOutlineSheetState extends State<ConversationOutlineSheet> {
  static const int _kCompactOutlineThreshold = 10;

  late List<ConversationTurnEntry> _turns;

  @override
  void initState() {
    super.initState();
    _turns = buildConversationOutline(widget.items);
  }

  @override
  void didUpdateWidget(ConversationOutlineSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.items, widget.items)) {
      _turns = buildConversationOutline(widget.items);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final turns = _turns;

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenHeight = MediaQuery.sizeOf(context).height;
        final usableHeight = constraints.hasBoundedHeight
            ? math.max(0.0, constraints.maxHeight)
            : math.max(0.0, screenHeight);
        final preferredMax = math.min(usableHeight * 0.82, screenHeight * 0.78);
        final sheetMaxHeight = math.min(
          usableHeight,
          math.max(math.min(160.0, usableHeight), preferredMax),
        );

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: sheetMaxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              'Conversation Outline',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: c.surfaceRaised,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: c.border, width: 1),
                            ),
                            child: Text(
                              '${turns.length} ${turns.length == 1 ? 'turn' : 'turns'}',
                              style: FeatherStyle.mono(
                                fontSize: 11,
                                height: 1.25,
                                fontWeight: FontWeight.w500,
                                color: c.inkSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                    ),
                  ],
                ),
              ),
              Divider(color: c.border, height: 1),
              if (turns.isEmpty)
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.format_list_numbered_rounded, size: 28, color: c.inkMuted),
                        const SizedBox(height: 10),
                        Text(
                          'No turns yet',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Send a message to navigate turns in this conversation.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, height: 1.45, color: c.inkSecondary),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: turns.length <= _kCompactOutlineThreshold,
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
                    itemCount: turns.length,
                    itemBuilder: (context, index) {
                      final entry = turns[index];
                      return Padding(
                        padding: EdgeInsets.only(bottom: index == turns.length - 1 ? 0 : 8),
                        child: _OutlineTurnTile(
                          entry: entry,
                          onTap: () => widget.onJumpToItem(entry.itemKey, entry.itemIndex),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _OutlineTurnTile extends StatelessWidget {
  const _OutlineTurnTile({
    required this.entry,
    required this.onTap,
  });

  final ConversationTurnEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border, width: 1),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _TurnBadge(
                          label: 'Turn #${entry.turnNumber}',
                          bgColor: c.accentSoft,
                          borderColor: c.accent.withValues(alpha: 0.35),
                          textColor: c.accent,
                          mono: true,
                        ),
                        if (entry.toolCount > 0)
                          _TurnBadge(
                            icon: Icons.build_outlined,
                            label: '${entry.toolCount} ${entry.toolCount == 1 ? 'tool' : 'tools'}',
                            bgColor: c.surfaceRaised,
                            borderColor: c.border,
                            textColor: c.inkSecondary,
                          ),
                        if (entry.hasReasoning)
                          _TurnBadge(
                            icon: Icons.psychology_alt_outlined,
                            label: 'Reasoning',
                            bgColor: c.accentSoft,
                            borderColor: c.accent.withValues(alpha: 0.3),
                            textColor: c.accent,
                          ),
                        if (entry.hasError)
                          _TurnBadge(
                            icon: Icons.error_outline_rounded,
                            label: entry.failedToolCount > 0
                                ? '${entry.failedToolCount} failed'
                                : 'Error',
                            bgColor: c.danger.withValues(alpha: 0.12),
                            borderColor: c.danger.withValues(alpha: 0.35),
                            textColor: c.danger,
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      entry.promptPreview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                        color: c.ink,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.chevron_right_rounded, size: 18, color: c.inkMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class _TurnBadge extends StatelessWidget {
  const _TurnBadge({
    required this.label,
    required this.bgColor,
    required this.borderColor,
    required this.textColor,
    this.icon,
    this.mono = false,
  });

  final String label;
  final Color bgColor;
  final Color borderColor;
  final Color textColor;
  final IconData? icon;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11.5, color: textColor),
            const SizedBox(width: 3.5),
          ],
          Text(
            label,
            style: mono
                ? FeatherStyle.mono(
                    fontSize: 10.5,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  )
                : TextStyle(
                    fontSize: 10.5,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  ),
          ),
        ],
      ),
    );
  }
}
