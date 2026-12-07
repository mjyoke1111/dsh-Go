import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../theme/feather_theme.dart';
import 'approval_and_question.dart';

/// Displays active chat or connection errors with tap-to-inspect details,
/// contextual Retry action, and dismiss button.
class ChatErrorBanner extends ConsumerWidget {
  const ChatErrorBanner({super.key});

  Future<void> _showErrorDetails(BuildContext context, String message) {
    final c = context.featherColors;
    var copied = false;
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: c.danger),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Error Details',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.45,
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                message,
                style: FeatherStyle.mono(fontSize: 12.5, height: 1.45, color: c.ink),
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: message)));
                setDialogState(() => copied = true);
              },
              icon: Icon(
                copied ? Icons.check_rounded : Icons.copy_rounded,
                size: 16,
                color: copied ? c.success : c.accent,
              ),
              label: Text(
                copied ? 'Copied' : 'Copy',
                style: TextStyle(color: copied ? c.success : c.accent),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (chatError, lastFailedPrompt, sending) = ref.watch(
      chatProvider.select((s) => (s.error, s.lastFailedPrompt, s.sending)),
    );
    final connError = ref.watch(connectionProvider.select((c) => c.errorMessage));
    final bannerError = chatError ?? connError;
    if (bannerError == null || bannerError.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    final c = context.featherColors;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        decoration: BoxDecoration(
          color: c.danger.withValues(alpha: 0.08),
          border: Border(bottom: BorderSide(color: c.danger.withValues(alpha: 0.25), width: 1)),
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline_rounded, size: 15, color: c.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Tooltip(
                message: 'Tap to inspect error details',
                child: InkWell(
                  onTap: () => unawaited(_showErrorDetails(context, bannerError.trim())),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      bannerError,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: c.danger),
                    ),
                  ),
                ),
              ),
            ),
            if (lastFailedPrompt != null && (chatError != null || connError == null))
              TextButton(
                onPressed: sending ? null : () => unawaited(ref.read(chatProvider.notifier).retryLastFailedPrompt()),
                style: TextButton.styleFrom(
                  foregroundColor: c.danger,
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Retry'),
              )
            else if (connError != null)
              TextButton(
                onPressed: () => unawaited(ref.read(connectionProvider.notifier).reconnect()),
                style: TextButton.styleFrom(
                  foregroundColor: c.danger,
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Retry'),
              ),
            IconButton(
              tooltip: 'Dismiss error',
              onPressed: () {
                if (chatError != null) {
                  ref.read(chatProvider.notifier).dismissError();
                }
                if (connError != null) {
                  ref.read(connectionProvider.notifier).clearError();
                }
              },
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              padding: EdgeInsets.zero,
              icon: Icon(Icons.close_rounded, size: 16, color: c.danger),
            ),
          ],
        ),
      ),
    );
  }
}

/// Dismissible notice strip shown when a slash command returns text output.
class ChatCommandNoticeBanner extends ConsumerWidget {
  const ChatCommandNoticeBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(chatProvider.select((s) => s.commandNotice));
    if (notice == null || notice.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    final c = context.featherColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
        color: c.accentSoft,
        border: Border(bottom: BorderSide(color: c.accent.withValues(alpha: 0.25), width: 1)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.info_outline_rounded, size: 15, color: c.accent),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: ((MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom) * 0.16)
                    .clamp(36.0, 96.0),
              ),
              child: SingleChildScrollView(
                child: Text(
                  notice.trim(),
                  style: TextStyle(fontSize: 12.5, height: 1.4, color: c.ink),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Dismiss notice',
            onPressed: () => ref.read(chatProvider.notifier).clearCommandNotice(),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.close_rounded, size: 16, color: c.inkSecondary),
          ),
        ],
      ),
    );
  }
}

/// Subtle strip indicating an instant cached preview while live transcript syncs.
class ChatCachedPreviewBanner extends ConsumerWidget {
  const ChatCachedPreviewBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isCachedPreview = ref.watch(chatProvider.select((s) => s.isCachedPreview));
    if (!isCachedPreview) return const SizedBox.shrink();

    final (isConnected, isConnecting) = ref.watch(
      connectionProvider.select((conn) => (conn.isConnected, conn.phase == ConnectionPhase.connecting)),
    );
    final isOffline = !isConnected && !isConnecting;

    final c = context.featherColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
      ),
      child: Row(
        children: [
          if (isOffline)
            Icon(Icons.cloud_off_outlined, size: 13, color: c.inkMuted)
          else
            SizedBox.square(
              dimension: 11,
              child: CircularProgressIndicator(strokeWidth: 1.6, color: c.inkMuted),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isOffline ? 'Showing cached preview (offline)' : 'Cached preview · syncing with host...',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.inkMuted),
            ),
          ),
        ],
      ),
    );
  }
}

/// Collapsible agent task checklist header strip (`Tasks · done/total`).
class ChatTasksSection extends ConsumerWidget {
  const ChatTasksSection({super.key, this.maxExpandedHeight = 200});

  final double maxExpandedHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final todos = ref.watch(chatProvider.select((s) => s.todos));
    if (todos.isEmpty) return const SizedBox.shrink();
    return _TasksStrip(todos: todos, maxExpandedHeight: maxExpandedHeight);
  }
}

class _TasksStrip extends StatefulWidget {
  const _TasksStrip({required this.todos, required this.maxExpandedHeight});

  final List<TodoItem> todos;
  final double maxExpandedHeight;

  @override
  State<_TasksStrip> createState() => _TasksStripState();
}

class _TasksStripState extends State<_TasksStrip> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final todos = widget.todos;
    final total = todos.length;
    final done = todos.where((t) => t.status == 'completed').length;
    final allDone = done == total;

    TodoItem? inProgress;
    TodoItem? nextPending;
    for (final item in todos) {
      if (inProgress == null && item.status == 'in_progress') {
        inProgress = item;
      } else if (nextPending == null && item.status != 'completed') {
        nextPending = item;
      }
    }

    final summary = inProgress != null && inProgress.content.trim().isNotEmpty
        ? inProgress.content.trim()
        : allDone
        ? 'All tasks done'
        : (nextPending?.content.trim() ?? '');

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  if (allDone)
                    Icon(Icons.check_circle_outline_rounded, size: 14, color: c.success)
                  else if (inProgress != null)
                    Container(
                      width: 7,
                      height: 7,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                    )
                  else
                    Icon(Icons.checklist_rounded, size: 14, color: c.inkSecondary),
                  const SizedBox(width: 7),
                  Text(
                    'Tasks · $done/$total',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.ink),
                  ),
                  if (summary.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: allDone ? c.success : c.inkSecondary,
                        ),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  const SizedBox(width: 6),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0.0,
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
            child: _expanded
                ? Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: c.bg,
                      border: Border(top: BorderSide(color: c.border, width: 1)),
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: widget.maxExpandedHeight),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < todos.length; i++) ...[
                              if (i > 0) const SizedBox(height: 6),
                              _TaskRow(item: todos[i]),
                            ],
                          ],
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.item});

  final TodoItem item;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final isDone = item.status == 'completed';
    final isInProgress = item.status == 'in_progress';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: SizedBox.square(
            dimension: 14,
            child: Center(
              child: isDone
                  ? Icon(Icons.check_rounded, size: 14, color: c.success)
                  : isInProgress
                  ? Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                    )
                  : Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: c.inkMuted, width: 1.3),
                      ),
                    ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            item.content,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              fontWeight: isInProgress ? FontWeight.w500 : FontWeight.w400,
              color: isDone
                  ? c.inkMuted
                  : isInProgress
                  ? c.ink
                  : c.inkSecondary,
              decoration: isDone ? TextDecoration.lineThrough : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// Renders pending tool approval and user question overlays above the composer.
///
/// "Allow Always" is strictly scoped per `(sessionId, toolName)` with bounded
/// tracking so approving a benign read tool never silently approves unrelated
/// tools like shell execution.
class ChatPendingOverlays extends ConsumerStatefulWidget {
  const ChatPendingOverlays({super.key, this.maxHeight});

  final double? maxHeight;

  @override
  ConsumerState<ChatPendingOverlays> createState() => _ChatPendingOverlaysState();
}

class _ChatPendingOverlaysState extends ConsumerState<ChatPendingOverlays> {
  static const int _kMaxAutoApprovedScopes = 64;
  static const int _kMaxAutoAnsweredEvents = 256;

  final Set<String> _autoApprovedToolScopes = <String>{};
  final Set<String> _autoAnsweredEventIds = <String>{};

  String _scopeKey(ApprovalRequest request) => '${request.sessionId}\u0000${request.toolName}';

  void _addBounded(Set<String> set, String value, int maxEntries) {
    set.remove(value);
    set.add(value);
    while (set.length > maxEntries) {
      set.remove(set.first);
    }
  }

  Future<void> _allowAlways(ApprovalRequest request) async {
    _addBounded(_autoApprovedToolScopes, _scopeKey(request), _kMaxAutoApprovedScopes);
    _addBounded(_autoAnsweredEventIds, request.eventId, _kMaxAutoAnsweredEvents);
    await ref.read(chatProvider.notifier).respondApproval(request, ApprovalDecision.allowOnce);
  }

  String? _argumentsForCall(List<ChatItem> items, String? callId) {
    if (callId == null || callId.isEmpty) return null;
    for (final item in items.reversed) {
      if (item is ToolChatItem && item.callId == callId) {
        return item.arguments;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    // Auto-approve subsequent requests ONLY for the exact (sessionId, toolName)
    // pair where the user explicitly tapped "Allow Always".
    ref.listen<List<ApprovalRequest>>(
      chatProvider.select((s) => s.pendingApprovals),
      (_, next) {
        for (final req in next) {
          if (_autoApprovedToolScopes.contains(_scopeKey(req)) &&
              !_autoAnsweredEventIds.contains(req.eventId)) {
            _addBounded(_autoAnsweredEventIds, req.eventId, _kMaxAutoAnsweredEvents);
            unawaited(ref.read(chatProvider.notifier).respondApproval(req, ApprovalDecision.allowOnce));
          }
        }
      },
    );

    final (pendingApprovals, pendingQuestions) = ref.watch(
      chatProvider.select((s) => (s.pendingApprovals, s.pendingQuestions)),
    );
    if (pendingApprovals.isEmpty && pendingQuestions.isEmpty) {
      return const SizedBox.shrink();
    }

    final items = pendingApprovals.isNotEmpty ? ref.read(chatProvider).items : const <ChatItem>[];
    final maxH = widget.maxHeight;
    final hasBoth = pendingApprovals.isNotEmpty && pendingQuestions.isNotEmpty;
    final childMaxH = maxH == null ? null : (hasBoth ? maxH * 0.5 : maxH);

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pendingApprovals.isNotEmpty)
          ApprovalBanner(
            key: ValueKey('approval-${pendingApprovals.first.eventId}'),
            request: pendingApprovals.first,
            argumentsPreview: _argumentsForCall(items, pendingApprovals.first.callId),
            queueIndex: 1,
            queueTotal: pendingApprovals.length,
            maxHeight: childMaxH,
            onRespond: (req, decision) => ref.read(chatProvider.notifier).respondApproval(req, decision),
            onAllowAlways: _allowAlways,
          ),
        if (pendingQuestions.isNotEmpty)
          QuestionBanner(
            key: ValueKey('question-${pendingQuestions.first.eventId}'),
            request: pendingQuestions.first,
            queueIndex: 1,
            queueTotal: pendingQuestions.length,
            maxHeight: childMaxH,
            onAnswer: (req, answers) => ref.read(chatProvider.notifier).answerQuestion(req, answers),
            onReject: (req) => ref.read(chatProvider.notifier).rejectQuestion(req),
          ),
      ],
    );

    if (maxH == null) return content;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxH),
      child: SingleChildScrollView(child: content),
    );
  }
}
