import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../runtime/engine_hibernate.dart';
import '../../state/connection_state.dart';
import '../../state/drafts_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../../theme/feather_theme.dart';
import '../widgets/feather_mark.dart';

/// Clean 300px slide-over mobile drawer wrapping [SessionsSidebarBody].
class SessionsDrawer extends StatelessWidget {
  const SessionsDrawer({
    super.key,
    required this.onOpenSettings,
    required this.onAddHost,
  });

  final VoidCallback onOpenSettings;
  final Future<void> Function() onAddHost;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Drawer(
      width: 300,
      backgroundColor: c.surface,
      elevation: 0,
      child: SessionsSidebarBody(
        embedded: false,
        onOpenSettings: onOpenSettings,
        onAddHost: onAddHost,
      ),
    );
  }
}

/// Shared sessions sidebar body used inside both the mobile [SessionsDrawer]
/// (`embedded: false`) and the desktop/tablet persistent split-pane (`embedded: true`).
class SessionsSidebarBody extends ConsumerStatefulWidget {
  const SessionsSidebarBody({
    super.key,
    required this.embedded,
    required this.onOpenSettings,
    required this.onAddHost,
    this.onNewChat,
    this.onToggleCollapse,
  });

  final bool embedded;
  final VoidCallback onOpenSettings;
  final Future<void> Function() onAddHost;
  final VoidCallback? onNewChat;
  final VoidCallback? onToggleCollapse;

  @override
  ConsumerState<SessionsSidebarBody> createState() => _SessionsSidebarBodyState();
}

class _SessionsSidebarBodyState extends ConsumerState<SessionsSidebarBody> {
  final TextEditingController _searchController = TextEditingController();
  bool _hasQuery = false;

  @override
  void initState() {
    super.initState();
    final initialQuery = ref.read(sessionsProvider).searchQuery;
    _searchController.text = initialQuery;
    _hasQuery = initialQuery.isNotEmpty;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _renameSession(SessionSummary session) async {
    final next = await showDialog<String>(
      context: context,
      builder: (_) => _RenameSessionDialog(initialTitle: session.title ?? ''),
    );
    if (next == null || next.isEmpty || !mounted) return;
    await ref.read(sessionsProvider.notifier).renameSession(session.sessionId, next);
  }

  Future<void> _deleteSession(SessionSummary session) async {
    final c = context.featherColors;
    final title = (session.title?.trim().isNotEmpty ?? false) ? session.title!.trim() : 'Untitled chat';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete chat'),
        content: Text('Delete "$title"?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(sessionsProvider.notifier).deleteOrArchiveSession(session.sessionId);
  }

  Future<void> _applySessionAction(SessionSummary session, String? action) async {
    if (!mounted || action == null) return;
    if (action == 'pin') {
      await ref.read(sessionsProvider.notifier).togglePin(session.sessionId);
    } else if (action == 'rename') {
      await _renameSession(session);
    } else if (action == 'delete') {
      await _deleteSession(session);
    }
  }

  Future<void> _showSessionActions(SessionSummary session) async {
    final c = context.featherColors;
    final isConnected = ref.read(connectionProvider).isConnected;
    final isPinned = ref.read(sessionsProvider).isPinned(session.sessionId);
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(8, 10, 8, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isConnected)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                child: Text(
                  'Connect to a host to rename or delete chats.',
                  style: TextStyle(fontSize: 12, color: c.inkMuted),
                ),
              ),
            ListTile(
              leading: Icon(
                isPinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                size: 20,
                color: isPinned ? c.inkSecondary : c.accent,
              ),
              title: Text(
                isPinned ? 'Unpin' : 'Pin',
                style: TextStyle(fontSize: 14.5, color: c.ink),
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              onTap: () => Navigator.of(sheetContext).pop('pin'),
            ),
            ListTile(
              enabled: isConnected,
              leading: Icon(
                Icons.drive_file_rename_outline_rounded,
                size: 20,
                color: isConnected ? c.ink : c.inkMuted,
              ),
              title: Text(
                'Rename',
                style: TextStyle(fontSize: 14.5, color: isConnected ? c.ink : c.inkMuted),
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              onTap: isConnected ? () => Navigator.of(sheetContext).pop('rename') : null,
            ),
            ListTile(
              enabled: isConnected,
              leading: Icon(
                Icons.delete_outline_rounded,
                size: 20,
                color: isConnected ? c.danger : c.inkMuted,
              ),
              title: Text(
                'Delete',
                style: TextStyle(fontSize: 14.5, color: isConnected ? c.danger : c.inkMuted),
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              onTap: isConnected ? () => Navigator.of(sheetContext).pop('delete') : null,
            ),
          ],
        ),
      ),
    );
    await _applySessionAction(session, action);
  }

  Future<void> _showSessionContextMenu(SessionSummary session, Offset globalPosition) async {
    final c = context.featherColors;
    final isConnected = ref.read(connectionProvider).isConnected;
    final isPinned = ref.read(sessionsProvider).isPinned(session.sessionId);
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final size = overlay?.size ?? MediaQuery.sizeOf(context);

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
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'pin',
          child: Row(
            children: [
              Icon(
                isPinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                size: 17,
                color: isPinned ? c.inkSecondary : c.accent,
              ),
              const SizedBox(width: 10),
              Text(isPinned ? 'Unpin' : 'Pin', style: TextStyle(fontSize: 13.5, color: c.ink)),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'rename',
          enabled: isConnected,
          child: Row(
            children: [
              Icon(
                Icons.drive_file_rename_outline_rounded,
                size: 17,
                color: isConnected ? c.inkSecondary : c.inkMuted,
              ),
              const SizedBox(width: 10),
              Text(
                'Rename',
                style: TextStyle(fontSize: 13.5, color: isConnected ? c.ink : c.inkMuted),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          enabled: isConnected,
          child: Row(
            children: [
              Icon(
                Icons.delete_outline_rounded,
                size: 17,
                color: isConnected ? c.danger : c.inkMuted,
              ),
              const SizedBox(width: 10),
              Text(
                'Delete',
                style: TextStyle(fontSize: 13.5, color: isConnected ? c.danger : c.inkMuted),
              ),
            ],
          ),
        ),
      ],
    );
    await _applySessionAction(session, action);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String>(sessionsProvider.select((s) => s.searchQuery), (_, next) {
      if (_searchController.text != next) {
        _searchController.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
      }
      final nextHasQuery = next.isNotEmpty;
      if (nextHasQuery != _hasQuery) {
        setState(() => _hasQuery = nextHasQuery);
      }
    });

    final c = context.featherColors;
    final (loading, sessionsError, activeFilter) = ref.watch(
      sessionsProvider.select((s) => (s.loading, s.error, s.filter)),
    );
    final isConnected = ref.watch(connectionProvider.select((conn) => conn.isConnected));

    return Material(
      color: c.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: widget.embedded ? null : Border(right: BorderSide(color: c.border, width: 1)),
        ),
        child: SafeArea(
          right: !widget.embedded,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            // Brand header + refresh
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
              child: Row(
                children: [
                  const FeatherMark(size: 24),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      'DSH Feather',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: 15.5),
                    ),
                  ),
                  if (isConnected)
                    IconButton(
                      tooltip: 'Refresh chats',
                      visualDensity: VisualDensity.compact,
                      onPressed: loading
                          ? null
                          : () => unawaited(ref.read(sessionsProvider.notifier).refresh()),
                      icon: loading
                          ? SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                            )
                          : Icon(Icons.refresh_rounded, size: 18, color: c.inkSecondary),
                    ),
                  if (widget.embedded && widget.onToggleCollapse != null)
                    IconButton(
                      tooltip: 'Collapse sidebar',
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onToggleCollapse,
                      icon: Icon(Icons.keyboard_double_arrow_left_rounded, size: 18, color: c.inkSecondary),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: OutlinedButton.icon(
                onPressed: () {
                  if (widget.onNewChat != null) {
                    widget.onNewChat!();
                  } else {
                    ref.read(activeSessionIdProvider.notifier).select(null);
                  }
                  if (!widget.embedded) {
                    Navigator.of(context).pop();
                  }
                },
                style: OutlinedButton.styleFrom(
                  backgroundColor: c.bg,
                  foregroundColor: c.ink,
                  side: BorderSide(color: c.border, width: 1),
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                icon: Icon(Icons.add_rounded, size: 18, color: c.accent),
                label: const Text('New Chat'),
              ),
            ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextField(
                  controller: _searchController,
                  onChanged: (q) {
                    ref.read(sessionsProvider.notifier).setSearchQuery(q);
                    final nextHasQuery = q.isNotEmpty;
                    if (nextHasQuery != _hasQuery) {
                      setState(() => _hasQuery = nextHasQuery);
                    }
                  },
                  style: TextStyle(fontSize: 13.5, color: c.ink),
                  decoration: InputDecoration(
                    hintText: 'Search chats',
                    fillColor: c.bg,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    prefixIcon: Icon(Icons.search_rounded, size: 17, color: c.inkMuted),
                    prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    suffixIcon: !_hasQuery
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _searchController.clear();
                              ref.read(sessionsProvider.notifier).setSearchQuery('');
                              if (_hasQuery) {
                                setState(() => _hasQuery = false);
                              }
                            },
                            icon: Icon(Icons.close_rounded, size: 16, color: c.inkMuted),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _SessionFilterChip(
                      key: const ValueKey<String>('sessions_filter_all'),
                      label: 'All',
                      selected: activeFilter == SessionFilter.all,
                      onTap: () => ref.read(sessionsProvider.notifier).setFilter(SessionFilter.all),
                    ),
                    _SessionFilterChip(
                      key: const ValueKey<String>('sessions_filter_pinned'),
                      label: 'Pinned',
                      icon: Icons.push_pin_outlined,
                      selected: activeFilter == SessionFilter.pinned,
                      onTap: () => ref.read(sessionsProvider.notifier).setFilter(SessionFilter.pinned),
                    ),
                    _SessionFilterChip(
                      key: const ValueKey<String>('sessions_filter_running'),
                      label: 'Running',
                      selected: activeFilter == SessionFilter.running,
                      onTap: () => ref.read(sessionsProvider.notifier).setFilter(SessionFilter.running),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Divider(color: c.border, height: 1),
              if (sessionsError != null && sessionsError.trim().isNotEmpty)
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                  decoration: BoxDecoration(
                    color: c.danger.withValues(alpha: 0.08),
                    border: Border(bottom: BorderSide(color: c.danger.withValues(alpha: 0.25), width: 1)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline_rounded, size: 14, color: c.danger),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          sessionsError.trim(),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, height: 1.35, color: c.danger),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Dismiss error',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                        padding: EdgeInsets.zero,
                        onPressed: () => ref.read(sessionsProvider.notifier).clearError(),
                        icon: Icon(Icons.close_rounded, size: 15, color: c.danger),
                      ),
                    ],
                  ),
                ),

              // Isolated, memoized grouped sessions list
              Expanded(
                child: _DrawerSessionsList(
                  embedded: widget.embedded,
                  onShowSessionActions: _showSessionActions,
                  onShowSessionContextMenu: _showSessionContextMenu,
                ),
              ),

              // Isolated bottom host switcher (toggling never rebuilds session rows)
              Divider(color: c.border, height: 1),
              _DrawerHostSwitcher(
                embedded: widget.embedded,
                onAddHost: widget.onAddHost,
              ),
              Divider(color: c.border, height: 1),
              InkWell(
                onTap: () {
                  if (!widget.embedded) {
                    Navigator.of(context).pop();
                  }
                  widget.onOpenSettings();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Icon(Icons.settings_outlined, size: 18, color: c.inkSecondary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Settings',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.ink),
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 18, color: c.inkMuted),
                    ],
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

typedef _FlatDrawerItem = ({bool isHeader, String? header, SessionSummary? session});

class _DrawerSessionsList extends ConsumerStatefulWidget {
  const _DrawerSessionsList({
    required this.embedded,
    required this.onShowSessionActions,
    required this.onShowSessionContextMenu,
  });

  final bool embedded;
  final Future<void> Function(SessionSummary session) onShowSessionActions;
  final Future<void> Function(SessionSummary session, Offset globalPosition) onShowSessionContextMenu;

  @override
  ConsumerState<_DrawerSessionsList> createState() => _DrawerSessionsListState();
}

class _DrawerSessionsListState extends ConsumerState<_DrawerSessionsList> {
  Map<String, List<SessionSummary>>? _cachedGroups;
  List<_FlatDrawerItem> _cachedFlatItems = const [];
  Map<String, int> _cachedIndexByKey = const <String, int>{};

  void _syncFlattenedGroups(Map<String, List<SessionSummary>> groups) {
    if (identical(_cachedGroups, groups)) return;
    _cachedGroups = groups;
    final flat = <_FlatDrawerItem>[];
    final indexMap = <String, int>{};
    for (final entry in groups.entries) {
      indexMap['hdr:${entry.key}'] = flat.length;
      flat.add((isHeader: true, header: entry.key, session: null));
      for (final session in entry.value) {
        indexMap[session.sessionId] = flat.length;
        flat.add((isHeader: false, header: null, session: session));
      }
    }
    _cachedFlatItems = List<_FlatDrawerItem>.unmodifiable(flat);
    _cachedIndexByKey = indexMap;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final (groups, searchQuery, pinnedIds, previewSnippets, filter, hasSessions) = ref.watch(
      sessionsProvider.select(
        (s) => (s.groupedSessions, s.searchQuery, s.pinnedIds, s.previewSnippets, s.filter, s.sessions.isNotEmpty),
      ),
    );
    final activeId = ref.watch(activeSessionIdProvider);
    final activeHostId = ref.watch(hostsProvider.select((h) => h.activeHostId));
    final isConnected = ref.watch(connectionProvider.select((conn) => conn.isConnected));
    ref.watch(draftKeysProvider);
    final draftKeysNotifier = ref.read(draftKeysProvider.notifier);

    if (!isConnected && !hasSessions) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            'Connect an engine to view your chat history.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: c.inkMuted),
          ),
        ),
      );
    }

    if (groups.isEmpty) {
      final emptyMessage = searchQuery.trim().isNotEmpty
          ? 'No matching chats.'
          : switch (filter) {
              SessionFilter.all => 'No chats yet.',
              SessionFilter.pinned => 'No pinned chats yet.',
              SessionFilter.running => 'No running chats.',
            };
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            emptyMessage,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: c.inkMuted),
          ),
        ),
      );
    }

    _syncFlattenedGroups(groups);
    final flatItems = _cachedFlatItems;
    final indexByKey = _cachedIndexByKey;
    final hasSearch = searchQuery.trim().isNotEmpty;
    final sessionsSnapshot = hasSearch && previewSnippets.isNotEmpty ? ref.read(sessionsProvider) : null;

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
      addAutomaticKeepAlives: false,
      itemCount: flatItems.length,
      findChildIndexCallback: (Key key) {
        if (key is ValueKey<String>) {
          return indexByKey[key.value];
        }
        return null;
      },
      itemBuilder: (context, index) {
        final entry = flatItems[index];
        if (entry.isHeader) {
          final header = entry.header!;
          return Padding(
            key: ValueKey<String>('hdr:$header'),
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
            child: Text(
              header,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.inkMuted),
            ),
          );
        }
        final item = entry.session!;
        final snippet = sessionsSnapshot?.snippetFor(item.sessionId);
        return _SessionRow(
          key: ValueKey<String>(item.sessionId),
          session: item,
          active: item.sessionId == activeId,
          pinned: pinnedIds.contains(item.sessionId),
          hasDraft: draftKeysNotifier.hasDraft(item.sessionId, hostId: activeHostId),
          searchSnippet: snippet,
          onTap: () {
            ref.read(activeSessionIdProvider.notifier).select(item.sessionId);
            if (!widget.embedded) {
              Navigator.of(context).pop();
            }
          },
          onMore: () => unawaited(widget.onShowSessionActions(item)),
          onSecondaryTapUp: (pos) => unawaited(widget.onShowSessionContextMenu(item, pos)),
        );
      },
    );
  }
}

class _DrawerHostSwitcher extends ConsumerStatefulWidget {
  const _DrawerHostSwitcher({
    required this.embedded,
    required this.onAddHost,
  });

  final bool embedded;
  final Future<void> Function() onAddHost;

  @override
  ConsumerState<_DrawerHostSwitcher> createState() => _DrawerHostSwitcherState();
}

class _DrawerHostSwitcherState extends ConsumerState<_DrawerHostSwitcher> {
  bool _hostsExpanded = false;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);
    final hostsState = ref.watch(hostsProvider);
    final isConnected = ref.watch(connectionProvider.select((conn) => conn.isConnected));
    final visibleHosts = platform.supportsLocalRuntime
        ? hostsState.hosts
        : <HostProfile>[
            for (final h in hostsState.hosts)
              if (!h.isLocal) h,
          ];
    final activeHost = hostsState.activeHost;
    final hasActiveHost = platform.supportsLocalRuntime || !activeHost.isLocal;
    final activeHostName = hasActiveHost ? activeHost.displayNameFor(platform) : 'No Host Selected';
    final activeHostSubtitle = hasActiveHost ? activeHost.subtitleFor(platform) : 'Add a remote or SSH host';
    final activeHostIcon = !hasActiveHost
        ? Icons.cloud_off_outlined
        : activeHost.isLocal
        ? (platform.isDesktop ? Icons.computer_rounded : Icons.smartphone_rounded)
        : activeHost.kind == HostKind.sshTunnel
        ? Icons.terminal_rounded
        : Icons.lan_outlined;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedSize(
          duration: FeatherStyle.animFast,
          curve: FeatherStyle.animCurve,
          alignment: Alignment.bottomCenter,
          child: _hostsExpanded
              ? Container(
                  color: c.bg,
                  constraints: const BoxConstraints(maxHeight: 190),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (visibleHosts.isNotEmpty)
                        Flexible(
                          child: ListView(
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            children: [
                              for (final host in visibleHosts)
                                InkWell(
                                  onTap: () {
                                    unawaited(ref.read(hostsProvider.notifier).selectHost(host.id));
                                    ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(host.isLocal);
                                    setState(() => _hostsExpanded = false);
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                    child: Row(
                                      children: [
                                        Icon(
                                          host.id == hostsState.activeHostId
                                              ? Icons.check_circle_rounded
                                              : Icons.circle_outlined,
                                          size: 15,
                                          color: host.id == hostsState.activeHostId ? c.accent : c.inkMuted,
                                        ),
                                        const SizedBox(width: 9),
                                        Expanded(
                                          child: Text(
                                            host.displayNameFor(platform),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: host.id == hostsState.activeHostId
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                              color: c.ink,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      Divider(color: c.border, height: 1),
                      InkWell(
                        onTap: () {
                          setState(() => _hostsExpanded = false);
                          if (!widget.embedded) {
                            Navigator.of(context).pop();
                          }
                          unawaited(widget.onAddHost());
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                          child: Row(
                            children: [
                              Icon(Icons.add_rounded, size: 16, color: c.accent),
                              const SizedBox(width: 8),
                              Text(
                                'Add Host',
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.accent),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Divider(color: c.border, height: 1),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
        InkWell(
          onTap: () => setState(() => _hostsExpanded = !_hostsExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Icon(
                  activeHostIcon,
                  size: 18,
                  color: isConnected ? c.success : c.inkSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        activeHostName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: c.ink),
                      ),
                      Text(
                        activeHostSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FeatherStyle.mono(fontSize: 11, height: 1.2, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                AnimatedRotation(
                  turns: _hostsExpanded ? 0.5 : 0.0,
                  duration: FeatherStyle.animFast,
                  child: Icon(Icons.keyboard_arrow_up_rounded, size: 18, color: c.inkMuted),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SessionFilterChip extends StatelessWidget {
  const _SessionFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: FeatherStyle.animFast,
          curve: FeatherStyle.animCurve,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: selected ? c.accentSoft : c.bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: selected ? c.accent : c.border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 12, color: selected ? c.accent : c.inkMuted),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.2,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? c.accent : c.inkSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    super.key,
    required this.session,
    required this.active,
    required this.pinned,
    required this.hasDraft,
    this.searchSnippet,
    required this.onTap,
    required this.onMore,
    required this.onSecondaryTapUp,
  });

  final SessionSummary session;
  final bool active;
  final bool pinned;
  final bool hasDraft;
  final String? searchSnippet;
  final VoidCallback onTap;
  final VoidCallback onMore;
  final ValueChanged<Offset> onSecondaryTapUp;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final rawTitle = session.title?.trim();
    final title = (rawTitle == null || rawTitle.isEmpty) ? 'New chat' : rawTitle;
    final trimmedSnippet = searchSnippet?.trim();
    final showSnippet = trimmedSnippet != null && trimmedSnippet.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: GestureDetector(
        onSecondaryTapUp: (details) => onSecondaryTapUp(details.globalPosition),
        child: Material(
          color: active ? c.surfaceRaised : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          child: InkWell(
            onTap: onTap,
            onLongPress: onMore,
            borderRadius: BorderRadius.circular(9),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
            child: Row(
              children: [
                if (session.running) ...[
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 7),
                ],
                if (pinned) ...[
                  Tooltip(
                    message: 'Pinned',
                    child: Icon(Icons.push_pin_rounded, size: 13, color: c.accent),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: showSnippet
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                                color: active ? c.ink : c.inkSecondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              trimmedSnippet,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.25,
                                color: c.inkMuted,
                              ),
                            ),
                          ],
                        )
                      : Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                            color: active ? c.ink : c.inkSecondary,
                          ),
                        ),
                ),
                if (hasDraft) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: c.accentSoft,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: c.accent.withValues(alpha: 0.35), width: 1),
                    ),
                    child: Text(
                      'Draft',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: c.accent,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                Tooltip(
                  message: 'Chat options',
                  child: Semantics(
                    button: true,
                    label: 'Chat options for $title',
                    child: InkWell(
                      onTap: onMore,
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.more_horiz_rounded, size: 16, color: c.inkMuted),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class _RenameSessionDialog extends StatefulWidget {
  const _RenameSessionDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameSessionDialog> createState() => _RenameSessionDialogState();
}

class _RenameSessionDialogState extends State<_RenameSessionDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename chat'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Chat title'),
        onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
