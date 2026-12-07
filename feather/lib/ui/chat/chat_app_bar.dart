import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../core/runtime_contract.dart';
import '../../runtime/engine_hibernate.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../theme/feather_theme.dart';

enum ChatMenuAction { outline, exportStats, compact, copyMarkdown, settings }

/// Top bar for [ChatPage] with drawer/sidebar toggle, host/engine pill,
/// quick switcher shortcut (wide layout), in-chat search toggle, new-chat
/// action, and overflow menu.
class ChatAppBar extends StatelessWidget implements PreferredSizeWidget {
  const ChatAppBar({
    super.key,
    required this.searchOpen,
    required this.onTapHostPill,
    required this.onToggleSearch,
    required this.onNewChat,
    required this.onMenuAction,
    this.isWideLayout = false,
    this.sidebarVisible = false,
    this.onToggleSidebar,
    this.onOpenQuickSwitcher,
  });

  final bool searchOpen;
  final VoidCallback onTapHostPill;
  final VoidCallback onToggleSearch;
  final VoidCallback onNewChat;
  final ValueChanged<ChatMenuAction> onMenuAction;
  final bool isWideLayout;
  final bool sidebarVisible;
  final VoidCallback? onToggleSidebar;
  final VoidCallback? onOpenQuickSwitcher;

  @override
  Size get preferredSize => const Size.fromHeight(53);

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return AppBar(
      toolbarHeight: 52,
      leadingWidth: 48,
      titleSpacing: 4,
      leading: isWideLayout
          ? IconButton(
              tooltip: sidebarVisible ? 'Hide sidebar' : 'Show sidebar',
              onPressed: onToggleSidebar,
              icon: Icon(
                sidebarVisible ? Icons.menu_open_rounded : Icons.view_sidebar_outlined,
                size: 21,
              ),
            )
          : Builder(
              builder: (ctx) => IconButton(
                tooltip: 'Chats',
                onPressed: () => Scaffold.of(ctx).openDrawer(),
                icon: const Icon(Icons.menu_rounded, size: 22),
              ),
            ),
      title: _ChatAppBarTitle(onTap: onTapHostPill),
      actions: [
        if (isWideLayout && onOpenQuickSwitcher != null)
          _QuickSwitcherAction(onTap: onOpenQuickSwitcher!),
        _ChatSearchAction(searchOpen: searchOpen, onToggle: onToggleSearch),
        IconButton(
          tooltip: 'New Chat',
          onPressed: onNewChat,
          icon: const Icon(Icons.add_rounded, size: 23),
        ),
        _ChatAppBarMenu(onSelected: onMenuAction),
        const SizedBox(width: 4),
      ],
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Divider(color: c.border, height: 1),
      ),
    );
  }
}

class _QuickSwitcherAction extends ConsumerWidget {
  const _QuickSwitcherAction({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.featherColors;
    final useMeta = ref.watch(featherPlatformProvider.select((p) => p.usesMetaShortcut));
    final label = useMeta ? '⌘K' : 'Ctrl+K';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      child: Tooltip(
        message: 'Quick Switcher ($label)',
        child: InkWell(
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
                Icon(Icons.bolt_rounded, size: 13.5, color: c.inkSecondary),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: FeatherStyle.mono(fontSize: 11, height: 1.2, color: c.inkSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChatSearchAction extends ConsumerWidget {
  const _ChatSearchAction({required this.searchOpen, required this.onToggle});

  final bool searchOpen;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasItems = ref.watch(chatProvider.select((s) => s.items.isNotEmpty));
    if (!hasItems && !searchOpen) {
      return const SizedBox.shrink();
    }
    final c = context.featherColors;
    return IconButton(
      tooltip: searchOpen ? 'Close search' : 'Search chat',
      onPressed: onToggle,
      icon: Icon(
        searchOpen ? Icons.search_off_rounded : Icons.search_rounded,
        size: 21,
        color: searchOpen ? c.accent : c.inkSecondary,
      ),
    );
  }
}

/// Formats a token count into a concise human-readable label (`1.2k`, `2.4M`).
String formatTokenCount(int count) {
  if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
  if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}k';
  return '$count';
}

int _totalTokenCount(TokenUsage usage) {
  return usage.inputTokens + (usage.cacheReadTokens ?? 0) + (usage.cacheWriteTokens ?? 0) + usage.outputTokens;
}

class _ChatAppBarTitle extends ConsumerWidget {
  const _ChatAppBarTitle({required this.onTap});

  final VoidCallback onTap;

  ({String label, Color dotColor}) _hostPillInfo(
    FeatherColors c,
    FeatherPlatform platform,
    HostProfile host,
    RuntimePhase runtimePhase,
    ConnectionPhase connPhase,
    bool isConnected,
    bool hibernated,
  ) {
    if (host.isLocal) {
      if (!platform.supportsLocalRuntime) {
        return (label: 'No Host · Tap to add', dotColor: c.inkMuted);
      }
      if (isConnected && runtimePhase == RuntimePhase.running) {
        return (label: 'Local · Ready', dotColor: c.success);
      }
      if (hibernated && runtimePhase == RuntimePhase.installed) {
        return (label: 'Local · Hibernated', dotColor: c.warning);
      }
      return switch (runtimePhase) {
        RuntimePhase.notInstalled => (
          label: platform.supportsDesktopLocalEngine ? 'Local · Not started' : 'Local · Not installed',
          dotColor: c.inkMuted,
        ),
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
    final platform = ref.watch(featherPlatformProvider);
    final (title, lastUsage) = ref.watch(
      chatProvider.select((s) => (s.title, s.lastUsage)),
    );
    final host = ref.watch(hostsProvider.select((s) => s.activeHost));
    // Watch ONLY phase so byte-level download progress ticks never rebuild the AppBar.
    final runtimePhase = ref.watch(runtimeStatusProvider.select((r) => r.phase));
    final (connPhase, isConnected) = ref.watch(
      connectionProvider.select((c) => (c.phase, c.isConnected)),
    );
    final hibernated = ref.watch(engineHibernatedProvider);

    final pill = _hostPillInfo(c, platform, host, runtimePhase, connPhase, isConnected, hibernated);
    final sessionTitle = (title?.trim().isNotEmpty ?? false) ? title!.trim() : 'DSH Feather';
    final totalTokens = lastUsage == null ? 0 : _totalTokenCount(lastUsage);
    final compactTokens = totalTokens > 0 ? '${formatTokenCount(totalTokens)} tok' : null;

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
                  flex: 3,
                  child: Text(
                    pill.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.inkSecondary, height: 1.15),
                  ),
                ),
                if (compactTokens != null) ...[
                  Text(
                    ' · ',
                    style: TextStyle(fontSize: 11, color: c.inkMuted, height: 1.15),
                  ),
                  Flexible(
                    flex: 2,
                    child: Text(
                      compactTokens,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FeatherStyle.mono(fontSize: 10.5, height: 1.15, color: c.inkMuted),
                    ),
                  ),
                ],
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

  final ValueChanged<ChatMenuAction> onSelected;

  String _formatUsageSummary(TokenUsage usage) {
    final totalIn = usage.inputTokens + (usage.cacheReadTokens ?? 0) + (usage.cacheWriteTokens ?? 0);
    final total = totalIn + usage.outputTokens;
    return 'Last turn: ${formatTokenCount(total)} tok (${formatTokenCount(totalIn)} in · ${formatTokenCount(usage.outputTokens)} out)';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final menu = ref.watch(
      chatProvider.select(
        (s) => (
          hasItems: s.items.isNotEmpty,
          sessionId: s.sessionId,
          running: s.running,
          sending: s.sending,
          lastUsage: s.lastUsage,
        ),
      ),
    );
    final isConnected = ref.watch(connectionProvider.select((c) => c.isConnected));
    if (!menu.hasItems && !isConnected) {
      return const SizedBox.shrink();
    }

    final c = context.featherColors;
    return PopupMenuButton<ChatMenuAction>(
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
        final canCompact = isConnected && menu.sessionId != null && !menu.running && !menu.sending;
        final canCopy = menu.hasItems;
        return [
          if (menu.lastUsage != null) ...[
            PopupMenuItem<ChatMenuAction>(
              enabled: false,
              height: 32,
              child: Text(
                _formatUsageSummary(menu.lastUsage!),
                style: FeatherStyle.mono(fontSize: 11.5, color: c.inkMuted),
              ),
            ),
            const PopupMenuDivider(height: 8),
          ],
          PopupMenuItem<ChatMenuAction>(
            value: ChatMenuAction.outline,
            enabled: canCopy,
            child: Row(
              children: [
                Icon(
                  Icons.format_list_numbered_rounded,
                  size: 17,
                  color: canCopy ? c.inkSecondary : c.inkMuted,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Outline',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: canCopy ? c.ink : c.inkMuted),
                  ),
                ),
              ],
            ),
          ),
          PopupMenuItem<ChatMenuAction>(
            value: ChatMenuAction.exportStats,
            enabled: canCopy,
            child: Row(
              children: [
                Icon(
                  Icons.ios_share_rounded,
                  size: 17,
                  color: canCopy ? c.inkSecondary : c.inkMuted,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Export & Stats',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: canCopy ? c.ink : c.inkMuted),
                  ),
                ),
              ],
            ),
          ),
          PopupMenuItem<ChatMenuAction>(
            value: ChatMenuAction.compact,
            enabled: canCompact,
            child: Row(
              children: [
                Icon(
                  Icons.compress_rounded,
                  size: 17,
                  color: canCompact ? c.inkSecondary : c.inkMuted,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Compact context (/compact)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: canCompact ? c.ink : c.inkMuted),
                  ),
                ),
              ],
            ),
          ),
          PopupMenuItem<ChatMenuAction>(
            value: ChatMenuAction.copyMarkdown,
            enabled: canCopy,
            child: Row(
              children: [
                Icon(
                  Icons.copy_all_rounded,
                  size: 17,
                  color: canCopy ? c.inkSecondary : c.inkMuted,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Copy chat as Markdown',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: canCopy ? c.ink : c.inkMuted),
                  ),
                ),
              ],
            ),
          ),
          const PopupMenuDivider(height: 8),
          PopupMenuItem<ChatMenuAction>(
            value: ChatMenuAction.settings,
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
