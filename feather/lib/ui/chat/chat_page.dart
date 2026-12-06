import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/runtime_contract.dart';
import '../../runtime/engine_hibernate.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';
import '../drawer/sessions_drawer.dart';
import '../settings/host_editor_dialog.dart';
import '../settings/settings_page.dart';
import '../widgets/feather_mark.dart';
import 'approval_and_question.dart';
import 'composer_bar.dart';
import 'markdown_view.dart';
import 'thinking_block.dart';
import 'tool_card.dart';

/// Primary DSH Feather chat canvas — launches directly into a calm, ultra-crisp
/// DeepSeek-inspired workspace with zero onboarding maze.
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key});

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

enum _ChatMenuAction { compact, copyMarkdown, settings }

class _ChatPageState extends ConsumerState<ChatPage> {
  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _showEngineLogs() async {
    String logs;
    try {
      final lines = await ref.read(runtimeStatusProvider.notifier).fetchLogs();
      logs = lines.join('\n');
    } catch (e) {
      logs = 'Failed to fetch logs: $e';
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = dialogContext.featherColors;
        return AlertDialog(
          title: const Text('Local Engine Logs'),
          content: SizedBox(
            width: double.maxFinite,
            height: 320,
            child: SingleChildScrollView(
              child: SelectableText(
                logs.trim().isEmpty ? '(No engine logs yet)' : logs.trim(),
                style: FeatherStyle.mono(fontSize: 11.5, color: c.ink),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Close')),
          ],
        );
      },
    );
  }

  void _handleMenuAction(_ChatMenuAction action) {
    switch (action) {
      case _ChatMenuAction.compact:
        unawaited(ref.read(chatProvider.notifier).sendMessage('/compact'));
      case _ChatMenuAction.copyMarkdown:
        final markdown = ref.read(chatProvider.notifier).exportMarkdown();
        unawaited(Clipboard.setData(ClipboardData(text: markdown)));
        _showSnack('Copied chat Markdown');
      case _ChatMenuAction.settings:
        _openSettings();
    }
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
      ),
    );
  }

  Future<void> _addAndSelectHost() async {
    final host = await showHostEditorSheet(context);
    if (host == null || !mounted) return;
    await ref.read(hostsProvider.notifier).saveHost(host);
    if (!mounted) return;
    await ref.read(hostsProvider.notifier).selectHost(host.id);
    if (!mounted) return;
    ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(host.isLocal);
  }

  Future<void> _showEngineAndHostSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _EngineHostControlSheet(
        onOpenSettings: _openSettings,
        onAddHost: _addAndSelectHost,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;

    return Scaffold(
      drawer: SessionsDrawer(
        onOpenSettings: _openSettings,
        onAddHost: _addAndSelectHost,
      ),
      appBar: AppBar(
        toolbarHeight: 52,
        leadingWidth: 48,
        titleSpacing: 4,
        leading: Builder(
          builder: (ctx) => IconButton(
            tooltip: 'Chats',
            onPressed: () => Scaffold.of(ctx).openDrawer(),
            icon: const Icon(Icons.menu_rounded, size: 22),
          ),
        ),
        title: _ChatAppBarTitle(onTap: _showEngineAndHostSheet),
        actions: [
          IconButton(
            tooltip: 'New Chat',
            onPressed: () => ref.read(activeSessionIdProvider.notifier).select(null),
            icon: const Icon(Icons.add_rounded, size: 23),
          ),
          _ChatAppBarMenu(onSelected: _handleMenuAction),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(color: c.border, height: 1),
        ),
      ),
      body: Column(
        children: [
          const _ChatErrorBanner(),
          const _ChatTasksSection(),
          Expanded(
            child: _ChatBodySection(
              onViewLogs: _showEngineLogs,
              onConnectRemote: _addAndSelectHost,
              onOpenSettings: _openSettings,
            ),
          ),
          const _ChatPendingOverlays(),
          ComposerBar(onOpenSettings: _openSettings),
        ],
      ),
    );
  }
}

class _ChatAppBarTitle extends ConsumerWidget {
  const _ChatAppBarTitle({required this.onTap});

  final VoidCallback onTap;

  ({String label, Color dotColor}) _hostPillInfo(
    FeatherColors c,
    HostProfile host,
    RuntimeStatus runtime,
    ConnectionPhase connPhase,
    bool isConnected,
    bool hibernated,
  ) {
    if (host.isLocal) {
      if (isConnected && runtime.phase == RuntimePhase.running) {
        return (label: 'Local · Ready', dotColor: c.success);
      }
      if (hibernated && runtime.phase == RuntimePhase.installed) {
        return (label: 'Local · Hibernated', dotColor: c.warning);
      }
      return switch (runtime.phase) {
        RuntimePhase.notInstalled => (label: 'Local · Not installed', dotColor: c.inkMuted),
        RuntimePhase.downloading => (label: 'Local · Downloading...', dotColor: c.accent),
        RuntimePhase.extracting => (label: 'Local · Extracting...', dotColor: c.accent),
        RuntimePhase.starting => (label: 'Local · Starting...', dotColor: c.accent),
        RuntimePhase.stopping => (label: 'Local · Stopping...', dotColor: c.inkMuted),
        RuntimePhase.running => connPhase == ConnectionPhase.error
            ? (label: 'Local · Error', dotColor: c.danger)
            : (label: 'Local · Connecting...', dotColor: c.accent),
        RuntimePhase.installed => (label: 'Local · Stopped', dotColor: c.inkMuted),
        RuntimePhase.error => (label: 'Local · Error', dotColor: c.danger),
      };
    }

    final prefix = host.kind == HostKind.sshTunnel ? 'SSH' : 'Remote';
    return switch (connPhase) {
      ConnectionPhase.connected => (label: '$prefix · ${host.name}', dotColor: c.success),
      ConnectionPhase.connecting => (label: '$prefix · Connecting...', dotColor: c.accent),
      ConnectionPhase.error => (label: '$prefix · Error', dotColor: c.danger),
      ConnectionPhase.disconnected => (label: '$prefix · ${host.name}', dotColor: c.inkMuted),
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final title = ref.watch(chatProvider.select((s) => s.title));
    final host = ref.watch(hostsProvider.select((s) => s.activeHost));
    final runtime = ref.watch(runtimeStatusProvider);
    final (connPhase, isConnected) = ref.watch(
      connectionProvider.select((c) => (c.phase, c.isConnected)),
    );
    final hibernated = ref.watch(engineHibernatedProvider);

    final pill = _hostPillInfo(c, host, runtime, connPhase, isConnected, hibernated);
    final sessionTitle = (title?.trim().isNotEmpty ?? false) ? title!.trim() : 'DSH Feather';

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              sessionTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: c.ink, height: 1.2),
            ),
            const SizedBox(height: 2),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: pill.dotColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    pill.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.inkSecondary, height: 1.15),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: c.inkMuted),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ChatAppBarMenu extends ConsumerWidget {
  const _ChatAppBarMenu({required this.onSelected});

  final ValueChanged<_ChatMenuAction> onSelected;

  String _formatTokenCount(int count) {
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}k';
    return '$count';
  }

  String _formatUsageSummary(TokenUsage usage) {
    final totalIn = usage.inputTokens + (usage.cacheReadTokens ?? 0) + (usage.cacheWriteTokens ?? 0);
    return 'Last turn: ${_formatTokenCount(totalIn)} in · ${_formatTokenCount(usage.outputTokens)} out';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final menu = ref.watch(
      chatProvider.select(
        (s) => (
          hasItems: s.items.isNotEmpty,
          sessionId: s.sessionId,
          running: s.running,
          lastUsage: s.lastUsage,
        ),
      ),
    );
    final isConnected = ref.watch(connectionProvider.select((c) => c.isConnected));
    if (!menu.hasItems && !isConnected) {
      return const SizedBox.shrink();
    }

    final c = context.featherColors;
    return PopupMenuButton<_ChatMenuAction>(
      tooltip: 'More options',
      icon: Icon(Icons.more_horiz_rounded, size: 21, color: c.ink),
      color: c.bg,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border, width: 1),
      ),
      onSelected: onSelected,
      itemBuilder: (_) {
        final canCompact = menu.sessionId != null && !menu.running;
        final canCopy = menu.hasItems;
        return [
          if (menu.lastUsage != null) ...[
            PopupMenuItem<_ChatMenuAction>(
              enabled: false,
              height: 32,
              child: Text(
                _formatUsageSummary(menu.lastUsage!),
                style: FeatherStyle.mono(fontSize: 11.5, color: c.inkMuted),
              ),
            ),
            const PopupMenuDivider(height: 8),
          ],
          PopupMenuItem<_ChatMenuAction>(
            value: _ChatMenuAction.compact,
            enabled: canCompact,
            child: Row(
              children: [
                Icon(
                  Icons.compress_rounded,
                  size: 17,
                  color: canCompact ? c.inkSecondary : c.inkMuted,
                ),
                const SizedBox(width: 10),
                Text(
                  'Compact context (/compact)',
                  style: TextStyle(fontSize: 13.5, color: canCompact ? c.ink : c.inkMuted),
                ),
              ],
            ),
          ),
          PopupMenuItem<_ChatMenuAction>(
            value: _ChatMenuAction.copyMarkdown,
            enabled: canCopy,
            child: Row(
              children: [
                Icon(
                  Icons.copy_all_rounded,
                  size: 17,
                  color: canCopy ? c.inkSecondary : c.inkMuted,
                ),
                const SizedBox(width: 10),
                Text(
                  'Copy chat as Markdown',
                  style: TextStyle(fontSize: 13.5, color: canCopy ? c.ink : c.inkMuted),
                ),
              ],
            ),
          ),
          const PopupMenuDivider(height: 8),
          PopupMenuItem<_ChatMenuAction>(
            value: _ChatMenuAction.settings,
            child: Row(
              children: [
                Icon(Icons.settings_outlined, size: 17, color: c.inkSecondary),
                const SizedBox(width: 10),
                Text('Settings', style: TextStyle(fontSize: 13.5, color: c.ink)),
              ],
            ),
          ),
        ];
      },
    );
  }
}

class _ChatErrorBanner extends ConsumerWidget {
  const _ChatErrorBanner();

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
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: c.danger.withValues(alpha: 0.08),
        border: Border(bottom: BorderSide(color: c.danger.withValues(alpha: 0.25), width: 1)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 15, color: c.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              bannerError,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: c.danger),
            ),
          ),
          if (lastFailedPrompt != null && (chatError != null || connError == null))
            TextButton(
              onPressed: sending ? null : () => unawaited(ref.read(chatProvider.notifier).retryLastFailedPrompt()),
              style: TextButton.styleFrom(
                foregroundColor: c.danger,
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 8),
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
              ),
              child: const Text('Retry'),
            ),
        ],
      ),
    );
  }
}

class _ChatTasksSection extends ConsumerWidget {
  const _ChatTasksSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final todos = ref.watch(chatProvider.select((s) => s.todos));
    if (todos.isEmpty) return const SizedBox.shrink();
    return _TasksStrip(todos: todos);
  }
}

class _ChatBodySection extends ConsumerStatefulWidget {
  const _ChatBodySection({
    required this.onViewLogs,
    required this.onConnectRemote,
    required this.onOpenSettings,
  });

  final Future<void> Function() onViewLogs;
  final Future<void> Function() onConnectRemote;
  final VoidCallback onOpenSettings;

  @override
  ConsumerState<_ChatBodySection> createState() => _ChatBodySectionState();
}

class _ChatBodySectionState extends ConsumerState<_ChatBodySection> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _showScrollToBottom = ValueNotifier<bool>(false);
  int _lastItemCount = 0;
  bool _scrollScheduled = false;
  bool _scrollImmediate = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScrollChanged);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScrollChanged);
    _scrollController.dispose();
    _showScrollToBottom.dispose();
    super.dispose();
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final shouldShow = pos.maxScrollExtent - pos.pixels > 220;
    if (shouldShow != _showScrollToBottom.value) {
      _showScrollToBottom.value = shouldShow;
    }
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    unawaited(
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: FeatherStyle.animMedium,
        curve: FeatherStyle.animCurve,
      ),
    );
  }

  void _scrollToBottomIfNear({required bool immediate}) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.maxScrollExtent - pos.pixels >= 180) return;
    _scrollImmediate = _scrollImmediate || immediate;
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final useJump = _scrollImmediate;
      _scrollScheduled = false;
      _scrollImmediate = false;
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (useJump) {
        if (_scrollController.position.pixels != target) {
          _scrollController.jumpTo(target);
        }
      } else {
        unawaited(
          _scrollController.animateTo(
            target,
            duration: FeatherStyle.animFast,
            curve: FeatherStyle.animCurve,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<(List<ChatItem>, bool)>(
      chatProvider.select((s) => (s.items, s.running)),
      (_, next) {
        final (nextItems, nextRunning) = next;
        if (nextItems.isEmpty && _showScrollToBottom.value) {
          _showScrollToBottom.value = false;
        }
        if (nextItems.length != _lastItemCount || nextRunning) {
          _lastItemCount = nextItems.length;
          _scrollToBottomIfNear(immediate: nextRunning);
        }
      },
    );

    final (items, hasMoreHistory, loadingHistory, _) = ref.watch(
      chatProvider.select((s) => (s.items, s.hasMoreHistory, s.loadingHistory, s.running)),
    );

    if (items.isEmpty) {
      return _EmptyChatCanvas(
        onViewLogs: widget.onViewLogs,
        onConnectRemote: widget.onConnectRemote,
        onOpenSettings: widget.onOpenSettings,
      );
    }

    final c = context.featherColors;
    return Stack(
      children: [
        ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.only(top: 12, bottom: 16),
          addAutomaticKeepAlives: false,
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          itemCount: items.length + (hasMoreHistory ? 1 : 0),
          itemBuilder: (context, index) {
            if (hasMoreHistory && index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Center(
                  child: OutlinedButton(
                    onPressed: loadingHistory
                        ? null
                        : () => unawaited(ref.read(chatProvider.notifier).loadOlderHistory()),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                    child: loadingHistory
                        ? SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                          )
                        : const Text('Load earlier messages'),
                  ),
                ),
              );
            }
            final item = items[hasMoreHistory ? index - 1 : index];
            return RepaintBoundary(
              key: ValueKey(item.key),
              child: _ChatItemView(item: item),
            );
          },
        ),
        Positioned(
          bottom: 12,
          left: 0,
          right: 0,
          child: ValueListenableBuilder<bool>(
            valueListenable: _showScrollToBottom,
            builder: (context, show, _) {
              if (!show) return const SizedBox.shrink();
              final colors = context.featherColors;
              return Center(
                child: Tooltip(
                  message: 'Scroll to bottom',
                  child: Material(
                    color: colors.surface,
                    shape: CircleBorder(side: BorderSide(color: colors.border, width: 1)),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _scrollToBottom,
                      child: SizedBox.square(
                        dimension: 34,
                        child: Icon(Icons.arrow_downward_rounded, size: 18, color: colors.inkSecondary),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ChatPendingOverlays extends ConsumerStatefulWidget {
  const _ChatPendingOverlays();

  @override
  ConsumerState<_ChatPendingOverlays> createState() => _ChatPendingOverlaysState();
}

class _ChatPendingOverlaysState extends ConsumerState<_ChatPendingOverlays> {
  final Set<String> _autoApprovedSessions = {};
  final Set<String> _autoAnsweredEventIds = {};

  Future<void> _allowAlways(ApprovalRequest request) async {
    _autoApprovedSessions.add(request.sessionId);
    _autoAnsweredEventIds.add(request.eventId);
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
    // Auto-approve subsequent approvals for sessions where the user tapped "Allow Always".
    ref.listen<List<ApprovalRequest>>(
      chatProvider.select((s) => s.pendingApprovals),
      (_, next) {
        for (final req in next) {
          if (_autoApprovedSessions.contains(req.sessionId) && _autoAnsweredEventIds.add(req.eventId)) {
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pendingApprovals.isNotEmpty)
          ApprovalBanner(
            key: ValueKey('approval-${pendingApprovals.first.eventId}'),
            request: pendingApprovals.first,
            argumentsPreview: _argumentsForCall(items, pendingApprovals.first.callId),
            onRespond: (req, decision) => ref.read(chatProvider.notifier).respondApproval(req, decision),
            onAllowAlways: _allowAlways,
          ),
        if (pendingQuestions.isNotEmpty)
          QuestionBanner(
            key: ValueKey('question-${pendingQuestions.first.eventId}'),
            request: pendingQuestions.first,
            onAnswer: (req, answers) => ref.read(chatProvider.notifier).answerQuestion(req, answers),
            onReject: (req) => ref.read(chatProvider.notifier).rejectQuestion(req),
          ),
      ],
    );
  }
}

class _TasksStrip extends StatefulWidget {
  const _TasksStrip({required this.todos});

  final List<TodoItem> todos;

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
                      constraints: const BoxConstraints(maxHeight: 200),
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

class _EmptyChatCanvas extends ConsumerWidget {
  const _EmptyChatCanvas({
    required this.onViewLogs,
    required this.onConnectRemote,
    required this.onOpenSettings,
  });

  final Future<void> Function() onViewLogs;
  final Future<void> Function() onConnectRemote;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final host = ref.watch(hostsProvider.select((s) => s.activeHost));
    final runtime = ref.watch(runtimeStatusProvider);
    final conn = ref.watch(connectionProvider);
    final hibernated = ref.watch(engineHibernatedProvider);
    final (deepseekKeyConfigured, hasCustomProviders) = ref.watch(
      settingsProvider.select((s) => (s.deepseekKeyConfigured, s.customProviders.isNotEmpty)),
    );

    final hasInstalledFiles = runtime.phase.isInstalled || runtime.runtimeVersion != null;
    final showInstallCard = host.isLocal &&
        !hasInstalledFiles &&
        (runtime.phase == RuntimePhase.notInstalled ||
            runtime.phase == RuntimePhase.downloading ||
            runtime.phase == RuntimePhase.extracting ||
            runtime.phase == RuntimePhase.error);
    final isInstalledError = host.isLocal && runtime.phase == RuntimePhase.error && hasInstalledFiles;
    final showStartButton = host.isLocal && (runtime.phase == RuntimePhase.installed || isInstalledError);
    final showStarting = host.isLocal && runtime.phase == RuntimePhase.starting;
    final showRemoteReconnect = !host.isLocal && !conn.isConnected;
    final showAddKeyHint = conn.isConnected && !deepseekKeyConfigured && !hasCustomProviders;

    void onInstallLocal() => unawaited(ref.read(runtimeStatusProvider.notifier).installAndStart());
    void onStartLocal() {
      if (hibernated && runtime.phase == RuntimePhase.installed) {
        unawaited(ref.read(engineHibernatedProvider.notifier).wakeIfHibernated());
      } else {
        unawaited(ref.read(runtimeStatusProvider.notifier).start());
      }
    }
    void onReconnect() => unawaited(ref.read(connectionProvider.notifier).reconnect());

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: (constraints.maxHeight - 48).clamp(0, double.infinity)),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const FeatherMark(size: 42),
                  const SizedBox(height: 16),
                  Text(
                    "Hi, I'm DSH Feather.",
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Inspired by DeepSeek Harness',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13.5, color: c.inkMuted),
                  ),
                  if (showInstallCard) ...[
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: c.border, width: 1),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Local Engine (Optional)',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Download the ~148 MB Linux + Node + DSH runtime once to run agents '
                            'directly on this phone, or connect a remote/SSH host.',
                            style: TextStyle(fontSize: 13, height: 1.5, color: c.inkSecondary),
                          ),
                          if (runtime.phase == RuntimePhase.downloading ||
                              runtime.phase == RuntimePhase.extracting) ...[
                            const SizedBox(height: 14),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: runtime.progress > 0 ? runtime.progress : null,
                                minHeight: 5,
                                backgroundColor: c.surfaceRaised,
                                color: c.accent,
                              ),
                            ),
                            if (runtime.detail != null && runtime.detail!.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                runtime.detail!,
                                style: FeatherStyle.mono(fontSize: 11.5, color: c.inkSecondary),
                              ),
                            ],
                          ],
                          if (runtime.phase == RuntimePhase.error &&
                              runtime.errorMessage != null &&
                              runtime.errorMessage!.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              runtime.errorMessage!,
                              style: TextStyle(fontSize: 12.5, color: c.danger),
                            ),
                          ],
                          const SizedBox(height: 14),
                          FilledButton(
                            onPressed: runtime.phase.isBusy ? null : onInstallLocal,
                            child: Text(
                              runtime.phase.isBusy ? 'Installing...' : 'Install Local Engine (~148 MB)',
                            ),
                          ),
                          const SizedBox(height: 4),
                          TextButton(
                            onPressed: () => unawaited(onConnectRemote()),
                            child: const Text('Connect Remote / SSH Host'),
                          ),
                        ],
                      ),
                    ),
                  ] else if (showStartButton) ...[
                    const SizedBox(height: 22),
                    FilledButton(
                      onPressed: onStartLocal,
                      child: Text(hibernated && !isInstalledError ? 'Wake Local Engine' : 'Start Local Engine'),
                    ),
                    if (isInstalledError) ...[
                      if (runtime.errorMessage != null && runtime.errorMessage!.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          runtime.errorMessage!,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: c.danger),
                        ),
                      ],
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: () => unawaited(onViewLogs()),
                        child: const Text('View Logs'),
                      ),
                    ],
                  ] else if (showStarting) ...[
                    const SizedBox(height: 22),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                        ),
                        const SizedBox(width: 10),
                        Text('Starting local engine...', style: TextStyle(fontSize: 13.5, color: c.inkSecondary)),
                      ],
                    ),
                  ] else if (showRemoteReconnect) ...[
                    const SizedBox(height: 22),
                    FilledButton(
                      onPressed: conn.phase == ConnectionPhase.connecting ? null : onReconnect,
                      child: Text(
                        conn.phase == ConnectionPhase.connecting ? 'Connecting...' : 'Connect to ${host.name}',
                      ),
                    ),
                  ] else if (showAddKeyHint) ...[
                    const SizedBox(height: 18),
                    TextButton(
                      onPressed: onOpenSettings,
                      child: const Text('Add DeepSeek API key or custom provider in Settings'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChatItemView extends StatelessWidget {
  const _ChatItemView({required this.item});

  final ChatItem item;

  @override
  Widget build(BuildContext context) {
    return switch (item) {
      final UserChatItem u => _UserBubble(item: u),
      final AssistantChatItem a => _AssistantTurn(item: a),
      final ToolChatItem t => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: ToolCard(item: t),
      ),
      final NoticeChatItem n => _NoticeLine(item: n),
    };
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.item});

  final UserChatItem item;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final maxWidth = MediaQuery.sizeOf(context).width * 0.82;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Align(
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
              if (item.text.trim().isNotEmpty)
                Material(
                  color: c.userBubble,
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onLongPress: () {
                      unawaited(Clipboard.setData(ClipboardData(text: item.text.trim())));
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(const SnackBar(content: Text('Copied')));
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Text(
                        item.text.trim(),
                        style: TextStyle(fontSize: 15, height: 1.55, color: c.ink),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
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

class _AssistantTurn extends StatelessWidget {
  const _AssistantTurn({required this.item});

  final AssistantChatItem item;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final hasReasoning = item.reasoning.trim().isNotEmpty;
    final hasText = item.text.trim().isNotEmpty;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasReasoning)
            ThinkingBlock(
              reasoning: item.reasoning,
              streaming: item.streaming,
              hasAnswerText: hasText,
            ),
          if (hasText) FeatherMarkdownView(text: item.text, streaming: item.streaming),
          if (item.interrupted)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Interrupted',
                style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: c.inkMuted),
              ),
            ),
          if (!item.streaming && hasText)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _CopyReplyButton(text: item.text),
              ),
            ),
        ],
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
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _copied ? Icons.check_rounded : Icons.copy_rounded,
              size: 14,
              color: _copied ? c.success : c.inkMuted,
            ),
            if (_copied) ...[
              const SizedBox(width: 4),
              Text('Copied', style: TextStyle(fontSize: 11.5, color: c.success)),
            ],
          ],
        ),
      ),
    );
  }
}

class _NoticeLine extends StatelessWidget {
  const _NoticeLine({required this.item});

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

class _EngineHostControlSheet extends ConsumerWidget {
  const _EngineHostControlSheet({
    required this.onOpenSettings,
    required this.onAddHost,
  });

  final VoidCallback onOpenSettings;
  final Future<void> Function() onAddHost;

  Future<void> _showLogs(BuildContext context, WidgetRef ref) async {
    String logs;
    try {
      final lines = await ref.read(runtimeStatusProvider.notifier).fetchLogs();
      logs = lines.join('\n');
    } catch (e) {
      logs = 'Failed to fetch logs: $e';
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = dialogContext.featherColors;
        return AlertDialog(
          title: const Text('Local Engine Logs'),
          content: SizedBox(
            width: double.maxFinite,
            height: 320,
            child: SingleChildScrollView(
              child: SelectableText(
                logs.trim().isEmpty ? '(No engine logs yet)' : logs.trim(),
                style: FeatherStyle.mono(fontSize: 11.5, color: c.ink),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Close')),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final hostsState = ref.watch(hostsProvider);
    final runtime = ref.watch(runtimeStatusProvider);
    final conn = ref.watch(connectionProvider);
    final hibernated = ref.watch(engineHibernatedProvider);
    final host = hostsState.activeHost;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
            child: Row(
              children: [
                Text('Host & Engine', style: Theme.of(context).textTheme.titleMedium),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                ),
              ],
            ),
          ),
          Divider(color: c.border, height: 1),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Active host controls
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.border, width: 1),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(host.name, style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 2),
                        Text(host.subtitle, style: FeatherStyle.mono(fontSize: 11.5, color: c.inkMuted)),
                        if (host.isLocal &&
                            (runtime.phase == RuntimePhase.downloading ||
                                runtime.phase == RuntimePhase.extracting)) ...[
                          const SizedBox(height: 10),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: runtime.progress > 0 ? runtime.progress : null,
                              minHeight: 5,
                              backgroundColor: c.surfaceRaised,
                              color: c.accent,
                            ),
                          ),
                          if (runtime.detail != null) ...[
                            const SizedBox(height: 4),
                            Text(runtime.detail!, style: FeatherStyle.mono(fontSize: 11, color: c.inkSecondary)),
                          ],
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (host.isLocal) ...[
                              if (!(runtime.phase.isInstalled || runtime.runtimeVersion != null) && !runtime.phase.isBusy)
                                FilledButton(
                                  onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).installAndStart()),
                                  child: const Text('Install (~148 MB)'),
                                ),
                              if (runtime.phase == RuntimePhase.installed ||
                                  (runtime.phase == RuntimePhase.error && runtime.runtimeVersion != null))
                                FilledButton(
                                  onPressed: () {
                                    if (hibernated) {
                                      unawaited(ref.read(engineHibernatedProvider.notifier).wakeIfHibernated());
                                    } else {
                                      unawaited(ref.read(runtimeStatusProvider.notifier).start());
                                    }
                                  },
                                  child: Text(hibernated ? 'Wake' : 'Start'),
                                ),
                              if (runtime.phase == RuntimePhase.running) ...[
                                OutlinedButton(
                                  onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).stop()),
                                  child: const Text('Stop'),
                                ),
                                OutlinedButton(
                                  onPressed: () => unawaited(ref.read(runtimeStatusProvider.notifier).restart()),
                                  child: const Text('Restart'),
                                ),
                              ],
                              if (runtime.phase.isInstalled || runtime.phase == RuntimePhase.error)
                                OutlinedButton(
                                  onPressed: () => unawaited(_showLogs(context, ref)),
                                  child: const Text('Logs'),
                                ),
                            ] else ...[
                              FilledButton(
                                onPressed: () => unawaited(ref.read(connectionProvider.notifier).reconnect()),
                                child: Text(conn.isConnected ? 'Reconnect' : 'Connect'),
                              ),
                              if (conn.isConnected)
                                OutlinedButton(
                                  onPressed: () => unawaited(ref.read(connectionProvider.notifier).disconnect()),
                                  child: const Text('Disconnect'),
                                ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text('Switch Host', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.inkMuted)),
                  const SizedBox(height: 8),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.border, width: 1),
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < hostsState.hosts.length; i++) ...[
                          if (i > 0) Divider(color: c.border, height: 1),
                          InkWell(
                            onTap: () {
                              final target = hostsState.hosts[i];
                              unawaited(ref.read(hostsProvider.notifier).selectHost(target.id));
                              ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(target.isLocal);
                              Navigator.of(context).pop();
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                              child: Row(
                                children: [
                                  Icon(
                                    hostsState.hosts[i].id == hostsState.activeHostId
                                        ? Icons.check_circle_rounded
                                        : Icons.circle_outlined,
                                    size: 17,
                                    color: hostsState.hosts[i].id == hostsState.activeHostId ? c.accent : c.border,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      hostsState.hosts[i].name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 14, color: c.ink),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          unawaited(onAddHost());
                        },
                        icon: const Icon(Icons.add_rounded, size: 17),
                        label: const Text('Add Host'),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).pop();
                          onOpenSettings();
                        },
                        child: const Text('Settings'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
