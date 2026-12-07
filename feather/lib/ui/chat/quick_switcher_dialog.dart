import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../runtime/engine_hibernate.dart';
import '../../state/chat_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../../theme/feather_theme.dart';

/// Opens the centered keyboard-first [QuickSwitcherDialog] (`Ctrl/Cmd+K`) to
/// jump across sessions, saved hosts, models, and workspace commands.
Future<void> showQuickSwitcherDialog(
  BuildContext context, {
  required VoidCallback onNewChat,
  VoidCallback? onToggleSidebar,
  required VoidCallback onOpenSearch,
  required VoidCallback onOpenExport,
  required VoidCallback onOpenOutline,
  required VoidCallback onOpenDiagnostics,
  required Future<void> Function() onViewLogs,
  required VoidCallback onOpenSettings,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => QuickSwitcherDialog(
      onNewChat: onNewChat,
      onToggleSidebar: onToggleSidebar,
      onOpenSearch: onOpenSearch,
      onOpenExport: onOpenExport,
      onOpenOutline: onOpenOutline,
      onOpenDiagnostics: onOpenDiagnostics,
      onViewLogs: onViewLogs,
      onOpenSettings: onOpenSettings,
    ),
  );
}

enum _SwitcherCategory { command, session, host, model }

class _SwitcherItem {
  const _SwitcherItem({
    required this.id,
    required this.category,
    required this.title,
    required this.icon,
    required this.onExecute,
    this.subtitle,
    this.shortcutHint,
    this.active = false,
    this.searchBlob = '',
  });

  final String id;
  final _SwitcherCategory category;
  final String title;
  final String? subtitle;
  final String? shortcutHint;
  final IconData icon;
  final bool active;
  final String searchBlob;
  final VoidCallback onExecute;
}

/// Fuzzy-filtered keyboard command palette across chats, hosts, models, and commands.
class QuickSwitcherDialog extends ConsumerStatefulWidget {
  const QuickSwitcherDialog({
    super.key,
    required this.onNewChat,
    this.onToggleSidebar,
    required this.onOpenSearch,
    required this.onOpenExport,
    required this.onOpenOutline,
    required this.onOpenDiagnostics,
    required this.onViewLogs,
    required this.onOpenSettings,
  });

  final VoidCallback onNewChat;
  final VoidCallback? onToggleSidebar;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenExport;
  final VoidCallback onOpenOutline;
  final VoidCallback onOpenDiagnostics;
  final Future<void> Function() onViewLogs;
  final VoidCallback onOpenSettings;

  @override
  ConsumerState<QuickSwitcherDialog> createState() => _QuickSwitcherDialogState();
}

class _QuickSwitcherDialogState extends ConsumerState<QuickSwitcherDialog> {
  final TextEditingController _queryController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  String _query = '';
  int _selectedIndex = 0;
  List<_SwitcherItem> _currentItems = const <_SwitcherItem>[];

  @override
  void initState() {
    super.initState();
    _focusNode.onKeyEvent = _handleKeyEvent;
  }

  @override
  void dispose() {
    _queryController.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (!_queryController.value.composing.isCollapsed) return KeyEventResult.ignored;

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      unawaited(Navigator.of(context).maybePop());
      return KeyEventResult.handled;
    }

    if (_currentItems.isEmpty) return KeyEventResult.ignored;

    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _selectedIndex = (_selectedIndex + 1) % _currentItems.length);
      _scrollToSelected();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() => _selectedIndex = (_selectedIndex - 1 + _currentItems.length) % _currentItems.length);
      _scrollToSelected();
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) && event is KeyDownEvent) {
      final item = _currentItems[_selectedIndex.clamp(0, _currentItems.length - 1)];
      _activate(item);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _scrollToSelected() {
    if (!_scrollController.hasClients) return;
    const approxRowHeight = 46.0;
    final target = _selectedIndex * approxRowHeight;
    final pos = _scrollController.position;
    if (target < pos.pixels) {
      _scrollController.jumpTo(target.clamp(pos.minScrollExtent, pos.maxScrollExtent));
    } else if (target + approxRowHeight > pos.pixels + pos.viewportDimension) {
      final dest = target + approxRowHeight - pos.viewportDimension;
      _scrollController.jumpTo(dest.clamp(pos.minScrollExtent, pos.maxScrollExtent));
    }
  }

  void _activate(_SwitcherItem item) {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    }
    item.onExecute();
  }

  static int _fuzzyScore(String query, String haystack) {
    if (query.isEmpty) return 1;
    final q = query.toLowerCase();
    final h = haystack.toLowerCase();
    if (h.startsWith(q)) return 100;
    if (h.contains(q)) return 65;

    final tokens = q.split(' ').where((t) => t.isNotEmpty).toList();
    if (tokens.length > 1 && tokens.every(h.contains)) {
      return 45;
    }

    var qi = 0;
    for (var hi = 0; hi < h.length && qi < q.length; hi++) {
      if (h.codeUnitAt(hi) == q.codeUnitAt(qi)) {
        qi++;
      }
    }
    return qi == q.length ? 20 : 0;
  }

  List<_SwitcherItem> _buildFilteredItems(FeatherPlatform platform) {
    final mod = platform.usesMetaShortcut ? '⌘' : 'Ctrl+';
    final sessions = ref.watch(sessionsProvider.select((s) => (s.sessions, s.pinnedIds)));
    final activeSessionId = ref.watch(activeSessionIdProvider);
    final hostsState = ref.watch(hostsProvider);
    final (catalog, currentProvider, currentModel) = ref.watch(
      chatProvider.select((s) => (s.catalog, s.currentProvider, s.currentModel)),
    );

    final all = <_SwitcherItem>[
      _SwitcherItem(
        id: 'cmd:new',
        category: _SwitcherCategory.command,
        title: 'New Chat',
        subtitle: 'Start a fresh conversation',
        shortcutHint: '${mod}N',
        icon: Icons.add_rounded,
        searchBlob: 'new chat conversation fresh command',
        onExecute: widget.onNewChat,
      ),
      if (widget.onToggleSidebar != null)
        _SwitcherItem(
          id: 'cmd:sidebar',
          category: _SwitcherCategory.command,
          title: 'Toggle Sidebar',
          subtitle: 'Show or hide chat history sidebar',
          shortcutHint: '${mod}B',
          icon: Icons.view_sidebar_outlined,
          searchBlob: 'toggle sidebar drawer chats panel command',
          onExecute: widget.onToggleSidebar!,
        ),
      _SwitcherItem(
        id: 'cmd:search',
        category: _SwitcherCategory.command,
        title: 'Search in Chat',
        subtitle: 'Find text inside the active transcript',
        shortcutHint: '${mod}F',
        icon: Icons.search_rounded,
        searchBlob: 'search find chat transcript command',
        onExecute: widget.onOpenSearch,
      ),
      _SwitcherItem(
        id: 'cmd:export',
        category: _SwitcherCategory.command,
        title: 'Export & Stats',
        subtitle: 'Save Markdown/JSON or inspect token metrics',
        icon: Icons.ios_share_rounded,
        searchBlob: 'export markdown json stats tokens command',
        onExecute: widget.onOpenExport,
      ),
      _SwitcherItem(
        id: 'cmd:outline',
        category: _SwitcherCategory.command,
        title: 'Conversation Outline',
        subtitle: 'Jump to any turn in this chat',
        icon: Icons.format_list_numbered_rounded,
        searchBlob: 'outline turns jump navigate command',
        onExecute: widget.onOpenOutline,
      ),
      _SwitcherItem(
        id: 'cmd:diagnostics',
        category: _SwitcherCategory.command,
        title: 'Performance & Diagnostics',
        subtitle: 'Inspect caches, crypto acceleration, and SSH keys',
        icon: Icons.speed_rounded,
        searchBlob: 'performance diagnostics perf caches ssh command',
        onExecute: widget.onOpenDiagnostics,
      ),
      if (platform.supportsLocalRuntime)
        _SwitcherItem(
          id: 'cmd:logs',
          category: _SwitcherCategory.command,
          title: 'Engine Logs',
          subtitle: 'Inspect local DSH engine output',
          icon: Icons.receipt_long_outlined,
          searchBlob: 'engine logs runtime output command',
          onExecute: () => unawaited(widget.onViewLogs()),
        ),
      _SwitcherItem(
        id: 'cmd:settings',
        category: _SwitcherCategory.command,
        title: 'Settings',
        subtitle: 'Providers, hosts, appearance, and updates',
        shortcutHint: '$mod,',
        icon: Icons.settings_outlined,
        searchBlob: 'settings preferences theme api key providers command',
        onExecute: widget.onOpenSettings,
      ),
    ];

    for (final session in sessions.$1) {
      final rawTitle = session.title?.trim();
      final title = (rawTitle == null || rawTitle.isEmpty) ? 'New chat' : rawTitle;
      final pinned = sessions.$2.contains(session.sessionId);
      final badges = <String>[
        if (session.sessionId == activeSessionId) 'Active',
        if (pinned) 'Pinned',
        if (session.running) 'Running',
        if (session.cwd != null && session.cwd!.trim().isNotEmpty) session.cwd!.trim(),
      ];
      all.add(
        _SwitcherItem(
          id: 'session:${session.sessionId}',
          category: _SwitcherCategory.session,
          title: title,
          subtitle: badges.isEmpty ? null : badges.join(' · '),
          icon: pinned ? Icons.push_pin_rounded : Icons.chat_bubble_outline_rounded,
          active: session.sessionId == activeSessionId,
          searchBlob: '$title ${session.sessionId} ${session.cwd ?? ''}',
          onExecute: () => ref.read(activeSessionIdProvider.notifier).select(session.sessionId),
        ),
      );
    }

    for (final host in hostsState.hosts) {
      if (!platform.supportsLocalRuntime && host.isLocal) continue;
      final name = host.displayNameFor(platform);
      final subtitle = host.subtitleFor(platform);
      all.add(
        _SwitcherItem(
          id: 'host:${host.id}',
          category: _SwitcherCategory.host,
          title: name,
          subtitle: subtitle,
          icon: host.isLocal
              ? (platform.isDesktop ? Icons.computer_rounded : Icons.smartphone_rounded)
              : host.kind == HostKind.sshTunnel
              ? Icons.terminal_rounded
              : Icons.lan_outlined,
          active: host.id == hostsState.activeHostId,
          searchBlob: '$name $subtitle host',
          onExecute: () {
            unawaited(ref.read(hostsProvider.notifier).selectHost(host.id));
            ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(host.isLocal);
          },
        ),
      );
    }

    if (catalog != null) {
      for (final model in catalog.models) {
        final isActive = model.id == currentModel && (currentProvider == null || model.provider == currentProvider);
        all.add(
          _SwitcherItem(
            id: 'model:${model.provider}::${model.id}',
            category: _SwitcherCategory.model,
            title: model.name,
            subtitle: model.provider,
            icon: Icons.tune_rounded,
            active: isActive,
            searchBlob: '${model.name} ${model.id} ${model.provider} model',
            onExecute: () => unawaited(
              ref.read(chatProvider.notifier).selectModel(
                provider: model.provider,
                model: model.id,
                reasoningEffort: model.defaultEffort,
              ),
            ),
          ),
        );
      }
    }

    final trimmed = _query.trim();
    if (trimmed.isEmpty) {
      return all;
    }

    final scored = <({_SwitcherItem item, int score})>[];
    for (final item in all) {
      final titleScore = _fuzzyScore(trimmed, item.title);
      final blobScore = titleScore >= 100 ? titleScore : _fuzzyScore(trimmed, item.searchBlob);
      final best = titleScore > blobScore ? titleScore : blobScore;
      if (best > 0) {
        scored.add((item: item, score: best));
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    return [for (final entry in scored) entry.item];
  }

  String _categoryLabel(_SwitcherCategory category) => switch (category) {
    _SwitcherCategory.command => 'Command',
    _SwitcherCategory.session => 'Chat',
    _SwitcherCategory.host => 'Host',
    _SwitcherCategory.model => 'Model',
  };

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final items = _buildFilteredItems(platform);
    _currentItems = items;
    final safeSelected = items.isEmpty ? 0 : _selectedIndex.clamp(0, items.length - 1);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 500),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, size: 19, color: c.inkMuted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _queryController,
                      focusNode: _focusNode,
                      autofocus: true,
                      onChanged: (value) {
                        setState(() {
                          _query = value;
                          _selectedIndex = 0;
                        });
                      },
                      style: TextStyle(fontSize: 14.5, color: c.ink),
                      decoration: InputDecoration(
                        hintText: 'Jump to chat, host, model, or command...',
                        hintStyle: TextStyle(fontSize: 14, color: c.inkMuted),
                        filled: false,
                        isCollapsed: true,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                    ),
                  ),
                  if (_query.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear query',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                      padding: EdgeInsets.zero,
                      onPressed: () {
                        _queryController.clear();
                        setState(() {
                          _query = '';
                          _selectedIndex = 0;
                        });
                      },
                      icon: Icon(Icons.close_rounded, size: 17, color: c.inkMuted),
                    ),
                ],
              ),
            ),
            Divider(color: c.border, height: 1),
            Flexible(
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'No matching chats, hosts, models, or commands.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, color: c.inkMuted),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final selected = index == safeSelected;
                        return Material(
                          color: selected ? c.accentSoft.withValues(alpha: 0.75) : Colors.transparent,
                          borderRadius: BorderRadius.circular(9),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(9),
                            onHover: (hovered) {
                              if (hovered && _selectedIndex != index) {
                                setState(() => _selectedIndex = index);
                              }
                            },
                            onTap: () => _activate(item),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              child: Row(
                                children: [
                                  Icon(
                                    item.icon,
                                    size: 16,
                                    color: selected || item.active ? c.accent : c.inkSecondary,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: selected || item.active ? FontWeight.w600 : FontWeight.w500,
                                            color: c.ink,
                                          ),
                                        ),
                                        if (item.subtitle != null && item.subtitle!.isNotEmpty) ...[
                                          const SizedBox(height: 1),
                                          Text(
                                            item.subtitle!,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  if (item.shortcutHint != null)
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: c.surface,
                                        borderRadius: BorderRadius.circular(5),
                                        border: Border.all(color: c.border, width: 1),
                                      ),
                                      child: Text(
                                        item.shortcutHint!,
                                        style: FeatherStyle.mono(fontSize: 10.5, height: 1.2, color: c.inkSecondary),
                                      ),
                                    )
                                  else
                                    Text(
                                      _categoryLabel(item.category),
                                      style: TextStyle(fontSize: 11, color: c.inkMuted),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            Divider(color: c.border, height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '↑↓ navigate · ↵ select · esc close',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FeatherStyle.mono(fontSize: 10.5, height: 1.2, color: c.inkMuted),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
