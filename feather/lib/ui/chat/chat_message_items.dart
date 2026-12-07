import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_state.dart';
import '../../state/chat_telemetry.dart';
import '../../state/haptics.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';
import 'markdown_view.dart';
import 'thinking_block.dart';
import 'tool_card.dart';

bool _hasNonWhitespace(String s) {
  final len = s.length;
  for (var i = 0; i < len; i++) {
    final cu = s.codeUnitAt(i);
    if (cu != 0x20 && cu != 0x09 && cu != 0x0A && cu != 0x0D && cu != 0x0B && cu != 0x0C) {
      return true;
    }
  }
  return false;
}

/// Dispatches a [ChatItem] to its corresponding message bubble or turn widget,
/// with optional in-chat search highlight border.
class ChatItemView extends StatelessWidget {
  const ChatItemView({
    super.key,
    required this.item,
    this.isLastAssistant = false,
    this.running,
    this.isSearchMatch = false,
    this.isActiveSearchMatch = false,
    this.onEditUserMessage,
    this.onRegenerate,
    this.onBranchFromItem,
  });

  final ChatItem item;
  final bool isLastAssistant;
  final bool? running;
  final bool isSearchMatch;
  final bool isActiveSearchMatch;
  final ValueChanged<UserChatItem>? onEditUserMessage;
  final VoidCallback? onRegenerate;
  final ValueChanged<ChatItem>? onBranchFromItem;

  @override
  Widget build(BuildContext context) {
    final Widget child = switch (item) {
      final UserChatItem u => UserBubble(
        item: u,
        running: running,
        onEdit: onEditUserMessage != null ? () => onEditUserMessage!(u) : null,
        onBranch: onBranchFromItem != null ? () => onBranchFromItem!(u) : null,
      ),
      final AssistantChatItem a => AssistantTurn(
        item: a,
        isLastAssistant: isLastAssistant,
        running: running,
        onRegenerate: onRegenerate,
        onBranch: onBranchFromItem != null ? () => onBranchFromItem!(a) : null,
      ),
      final ToolChatItem t => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: ToolCard(item: t),
      ),
      final NoticeChatItem n => NoticeLine(item: n),
    };

    final highlighted = isSearchMatch || isActiveSearchMatch;
    final c = context.featherColors;
    // Keep wrapper depth & widget types invariant so search highlight changes
    // never unmount or remount child stateful subtrees.
    return Padding(
      padding: highlighted
          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2)
          : EdgeInsets.zero,
      child: DecoratedBox(
        decoration: highlighted
            ? BoxDecoration(
                color: isActiveSearchMatch ? c.accentSoft.withValues(alpha: 0.4) : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isActiveSearchMatch ? c.accent : c.accent.withValues(alpha: 0.45),
                  width: isActiveSearchMatch ? 1.5 : 1,
                ),
              )
            : const BoxDecoration(),
        child: child,
      ),
    );
  }
}

/// Optimistic local echo bubble for a prompt currently in flight or failed.
class PendingUserMessageBubble extends ConsumerWidget {
  const PendingUserMessageBubble({super.key, required this.message});

  final PendingUserMessage message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final hasError = message.error != null && _hasNonWhitespace(message.error!);
    final trimmedText = message.text.trim();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availWidth = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final maxWidth = math.min(availWidth * 0.78, 640.0);
          return Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (message.imageCount > 0 || message.fileCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        alignment: WrapAlignment.end,
                        children: [
                          if (message.imageCount > 0)
                            _SentAttachmentTag(
                              icon: Icons.image_outlined,
                              label:
                                  '${message.imageCount} ${message.imageCount == 1 ? 'image' : 'images'}',
                            ),
                          if (message.fileCount > 0)
                            _SentAttachmentTag(
                              icon: Icons.description_outlined,
                              label: '${message.fileCount} ${message.fileCount == 1 ? 'file' : 'files'}',
                            ),
                        ],
                      ),
                    ),
                  if (trimmedText.isNotEmpty)
                    Container(
                      decoration: BoxDecoration(
                        color: c.userBubble.withValues(alpha: hasError ? 1.0 : 0.82),
                        borderRadius: BorderRadius.circular(18),
                        border: hasError
                            ? Border.all(color: c.danger.withValues(alpha: 0.55), width: 1)
                            : null,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Text(
                        trimmedText,
                        style: TextStyle(fontSize: 15, height: 1.55, color: c.ink),
                      ),
                    ),
                  const SizedBox(height: 5),
                  if (!hasError)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox.square(
                          dimension: 10,
                          child: CircularProgressIndicator(strokeWidth: 1.5, color: c.inkMuted),
                        ),
                        const SizedBox(width: 6),
                        Text('Sending...', style: TextStyle(fontSize: 11.5, color: c.inkMuted)),
                      ],
                    )
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          message.error!.trim(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: TextStyle(fontSize: 11.5, color: c.danger),
                        ),
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          alignment: WrapAlignment.end,
                          children: [
                            _InlineChipAction(
                              label: 'Retry',
                              icon: Icons.refresh_rounded,
                              color: c.accent,
                              onTap: () => unawaited(
                                ref.read(chatProvider.notifier).retryPendingMessage(message.requestId),
                              ),
                            ),
                            _InlineChipAction(
                              label: 'Dismiss',
                              icon: Icons.close_rounded,
                              color: c.inkSecondary,
                              onTap: () =>
                                  ref.read(chatProvider.notifier).dismissPendingMessage(message.requestId),
                            ),
                          ],
                        ),
                      ],
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _InlineChipAction extends StatelessWidget {
  const _InlineChipAction({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.border, width: 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// Right-aligned user message bubble with long-press action sheet and desktop
/// right-click context menu (`Copy`, `Edit & Resend`, and `Branch from here`).
class UserBubble extends StatelessWidget {
  const UserBubble({
    super.key,
    required this.item,
    this.running,
    this.onEdit,
    this.onBranch,
  });

  final UserChatItem item;
  final bool? running;
  final VoidCallback? onEdit;
  final VoidCallback? onBranch;

  ({bool hapticsEnabled, bool isRunning}) _readActionState(BuildContext context) {
    var hapticsEnabled = true;
    var isRunning = running ?? false;
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      hapticsEnabled = container.read(settingsProvider).hapticsEnabled;
      if (running == null) {
        isRunning = container.read(chatProvider).running;
      }
    } on Object {
      // Standalone widget tests may mount without ProviderScope.
    }
    return (hapticsEnabled: hapticsEnabled, isRunning: isRunning);
  }

  void _applyAction(BuildContext context, String? action, String text) {
    if (!context.mounted || action == null) return;
    if (action == 'copy') {
      unawaited(Clipboard.setData(ClipboardData(text: text)));
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Copied')));
    } else if (action == 'edit') {
      onEdit?.call();
    } else if (action == 'branch') {
      onBranch?.call();
    }
  }

  Future<void> _showActions(BuildContext context) async {
    final state = _readActionState(context);
    FeatherHaptics.selection(state.hapticsEnabled);

    final c = context.featherColors;
    final text = item.text.trim();
    final isRunning = state.isRunning;
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 10, 8, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (text.isNotEmpty)
              ListTile(
                leading: Icon(Icons.copy_rounded, size: 20, color: c.ink),
                title: Text('Copy', style: TextStyle(fontSize: 14.5, color: c.ink)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                onTap: () => Navigator.of(sheetContext).pop('copy'),
              ),
            if (onEdit != null && text.isNotEmpty)
              ListTile(
                enabled: !isRunning,
                leading: Icon(
                  Icons.edit_outlined,
                  size: 20,
                  color: isRunning ? c.inkMuted : c.ink,
                ),
                title: Text(
                  'Edit & Resend',
                  style: TextStyle(fontSize: 14.5, color: isRunning ? c.inkMuted : c.ink),
                ),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                onTap: isRunning ? null : () => Navigator.of(sheetContext).pop('edit'),
              ),
            if (onBranch != null)
              ListTile(
                enabled: !isRunning,
                leading: Icon(
                  Icons.call_split_rounded,
                  size: 20,
                  color: isRunning ? c.inkMuted : c.ink,
                ),
                title: Text(
                  'Branch from here',
                  style: TextStyle(fontSize: 14.5, color: isRunning ? c.inkMuted : c.ink),
                ),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                onTap: isRunning ? null : () => Navigator.of(sheetContext).pop('branch'),
              ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    _applyAction(context, action, text);
  }

  Future<void> _showContextMenu(BuildContext context, Offset globalPosition) async {
    final state = _readActionState(context);
    final c = context.featherColors;
    final text = item.text.trim();
    final isRunning = state.isRunning;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final size = overlay?.size ?? MediaQuery.sizeOf(context);
    final entries = <PopupMenuEntry<String>>[
      if (text.isNotEmpty)
        PopupMenuItem<String>(
          value: 'copy',
          child: Row(
            children: [
              Icon(Icons.copy_rounded, size: 17, color: c.inkSecondary),
              const SizedBox(width: 10),
              Text('Copy', style: TextStyle(fontSize: 13.5, color: c.ink)),
            ],
          ),
        ),
      if (onEdit != null && text.isNotEmpty)
        PopupMenuItem<String>(
          value: 'edit',
          enabled: !isRunning,
          child: Row(
            children: [
              Icon(Icons.edit_outlined, size: 17, color: isRunning ? c.inkMuted : c.inkSecondary),
              const SizedBox(width: 10),
              Text(
                'Edit & Resend',
                style: TextStyle(fontSize: 13.5, color: isRunning ? c.inkMuted : c.ink),
              ),
            ],
          ),
        ),
      if (onBranch != null)
        PopupMenuItem<String>(
          value: 'branch',
          enabled: !isRunning,
          child: Row(
            children: [
              Icon(Icons.call_split_rounded, size: 17, color: isRunning ? c.inkMuted : c.inkSecondary),
              const SizedBox(width: 10),
              Text(
                'Branch from here',
                style: TextStyle(fontSize: 13.5, color: isRunning ? c.inkMuted : c.ink),
              ),
            ],
          ),
        ),
    ];
    if (entries.isEmpty) return;

    final action = await showMenu<String>(
      context: context,
      color: c.bg,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border, width: 1),
      ),
      position: RelativeRect.fromLTRB(
        globalPosition.dx,
        globalPosition.dy,
        math.max(0.0, size.width - globalPosition.dx),
        math.max(0.0, size.height - globalPosition.dy),
      ),
      items: entries,
    );
    if (!context.mounted) return;
    _applyAction(context, action, text);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final hasText = _hasNonWhitespace(item.text);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availWidth = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final maxWidth = math.min(availWidth * 0.78, 640.0);
          return Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (item.images.isNotEmpty || item.files.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        alignment: WrapAlignment.end,
                        children: [
                          for (final img in item.images)
                            _SentAttachmentTag(
                              icon: Icons.image_outlined,
                              label: img.name ?? 'image',
                            ),
                          for (final file in item.files)
                            _SentAttachmentTag(
                              icon: Icons.description_outlined,
                              label: file.name ?? 'file',
                            ),
                        ],
                      ),
                    ),
                  if (hasText)
                    GestureDetector(
                      onSecondaryTapUp: (details) => unawaited(
                        _showContextMenu(context, details.globalPosition),
                      ),
                      child: Material(
                        color: c.userBubble,
                        borderRadius: BorderRadius.circular(18),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(18),
                          onLongPress: () => unawaited(_showActions(context)),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Text(
                              item.text.trim(),
                              style: TextStyle(fontSize: 15, height: 1.55, color: c.ink),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SentAttachmentTag extends StatelessWidget {
  const _SentAttachmentTag({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: c.inkSecondary),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.inkSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Assistant turn with thinking block, incremental Markdown body, compact action
/// strip (`Copy`, `Regenerate`, `Branch`), and tabular-figures telemetry pill.
class AssistantTurn extends StatelessWidget {
  const AssistantTurn({
    super.key,
    required this.item,
    this.isLastAssistant = false,
    this.running,
    this.onRegenerate,
    this.onBranch,
  });

  final AssistantChatItem item;
  final bool isLastAssistant;
  final bool? running;
  final VoidCallback? onRegenerate;
  final VoidCallback? onBranch;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final hasReasoning = _hasNonWhitespace(item.reasoning);
    final hasText = _hasNonWhitespace(item.text);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasReasoning)
            ThinkingBlock(
              storageKey: ValueKey<String>('thinking:${item.key}'),
              reasoning: item.reasoning,
              streaming: item.streaming,
              hasAnswerText: hasText,
            ),
          if (hasText)
            FeatherMarkdownView(
              text: item.text,
              streaming: item.streaming,
              selectable: !item.streaming,
            ),
          if (item.interrupted)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Interrupted',
                style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: c.inkMuted),
              ),
            ),
          if (item.streaming)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _AssistantTelemetryPill(),
              ),
            )
          else if (hasText || item.interrupted)
            _AssistantActionStrip(
              text: item.text,
              hasText: hasText,
              isLastAssistant: isLastAssistant,
              runningOverride: running,
              onRegenerate: onRegenerate,
              onBranch: onBranch,
            ),
        ],
      ),
    );
  }
}

class _AssistantActionStrip extends ConsumerWidget {
  const _AssistantActionStrip({
    required this.text,
    required this.hasText,
    required this.isLastAssistant,
    this.runningOverride,
    this.onRegenerate,
    this.onBranch,
  });

  final String text;
  final bool hasText;
  final bool isLastAssistant;
  final bool? runningOverride;
  final VoidCallback? onRegenerate;
  final VoidCallback? onBranch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool running;
    final bool hasLiveTail;
    if (runningOverride != null) {
      running = runningOverride!;
      hasLiveTail = false;
    } else {
      final state = ref.watch(chatProvider.select((s) => (s.running, s.liveTailItems.isNotEmpty)));
      running = state.$1;
      hasLiveTail = state.$2;
    }
    final effectiveLastAssistant = isLastAssistant && !hasLiveTail;

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (hasText) _CopyReplyButton(text: text),
          if (effectiveLastAssistant && onRegenerate != null)
            _TurnActionButton(
              icon: Icons.refresh_rounded,
              label: 'Regenerate',
              onTap: running ? null : onRegenerate,
            ),
          if (onBranch != null)
            _TurnActionButton(
              icon: Icons.call_split_rounded,
              label: 'Branch',
              onTap: running ? null : onBranch,
            ),
          if (effectiveLastAssistant) const _AssistantTelemetryPill(),
        ],
      ),
    );
  }
}

class _AssistantTelemetryPill extends ConsumerWidget {
  const _AssistantTelemetryPill();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(chatTelemetryProvider.select((t) => t.formattedSummary));
    if (summary == null || summary.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    final c = context.featherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Text(
        summary,
        style: FeatherStyle.mono(
          fontSize: 10.5,
          height: 1.25,
          color: c.inkMuted,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _TurnActionButton extends StatelessWidget {
  const _TurnActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final disabled = onTap == null;
    final fg = disabled ? c.inkMuted.withValues(alpha: 0.45) : c.inkMuted;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: fg),
            ),
          ],
        ),
      ),
    );
  }
}

class _CopyReplyButton extends StatefulWidget {
  const _CopyReplyButton({required this.text});

  final String text;

  @override
  State<_CopyReplyButton> createState() => _CopyReplyButtonState();
}

class _CopyReplyButtonState extends State<_CopyReplyButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.text)));
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return InkWell(
      onTap: _copy,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _copied ? Icons.check_rounded : Icons.copy_rounded,
              size: 13.5,
              color: _copied ? c.success : c.inkMuted,
            ),
            const SizedBox(width: 4),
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
    );
  }
}

/// Subtle left-bordered notice line for retries, token limits, and errors.
class NoticeLine extends StatelessWidget {
  const NoticeLine({super.key, required this.item});

  final NoticeChatItem item;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final isError = item.kind == 'error';
    final isWarning = item.kind == 'blocked' || item.kind == 'max-tokens' || item.kind == 'retry';
    final accentColor = isError ? c.danger : (isWarning ? c.warning : c.inkMuted);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Container(
        padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: accentColor, width: 2)),
        ),
        child: Text(
          item.text,
          style: TextStyle(fontSize: 12.5, height: 1.45, color: isError ? c.danger : c.inkSecondary),
        ),
      ),
    );
  }
}
