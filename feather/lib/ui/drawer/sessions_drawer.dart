import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../runtime/engine_hibernate.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../../theme/feather_theme.dart';
import '../widgets/feather_mark.dart';

/// Clean 300px slide-over drawer with search, date-grouped sessions,
/// quick host switcher, and Settings entry.
class SessionsDrawer extends ConsumerStatefulWidget {
  const SessionsDrawer({
    super.key,
    required this.onOpenSettings,
    required this.onAddHost,
  });

  final VoidCallback onOpenSettings;
  final Future<void> Function() onAddHost;

  @override
  ConsumerState<SessionsDrawer> createState() => _SessionsDrawerState();
}

class _SessionsDrawerState extends ConsumerState<SessionsDrawer> {
  final TextEditingController _searchController = TextEditingController();
  bool _hostsExpanded = false;

  @override
  void initState() {
    super.initState();
    _searchController.text = ref.read(sessionsProvider).searchQuery;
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
    final title = (session.title?.trim().isNotEmpty ?? false) ? session.title!.trim() : 'Untitled chat';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete chat'),
        content: Text('Delete "$title"?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(sessionsProvider.notifier).deleteOrArchiveSession(session.sessionId);
  }

  Future<void> _showSessionActions(SessionSummary session) async {
    final c = context.featherColors;
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 10, 8, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.drive_file_rename_outline_rounded, size: 20, color: c.ink),
              title: Text('Rename', style: TextStyle(fontSize: 14.5, color: c.ink)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              onTap: () => Navigator.of(sheetContext).pop('rename'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, size: 20, color: c.danger),
              title: Text('Delete', style: TextStyle(fontSize: 14.5, color: c.danger)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              onTap: () => Navigator.of(sheetContext).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      await _renameSession(session);
    } else if (action == 'delete') {
      await _deleteSession(session);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final sessionsState = ref.watch(sessionsProvider);
    final activeId = ref.watch(activeSessionIdProvider);
    final hostsState = ref.watch(hostsProvider);
    final conn = ref.watch(connectionProvider);
    final groups = sessionsState.groupedSessions;

    return Drawer(
      width: 300,
      backgroundColor: c.surface,
      elevation: 0,
      child: Container(
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(right: BorderSide(color: c.border, width: 1)),
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Brand header + New Chat
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
                child: Row(
                  children: [
                    const FeatherMark(size: 24),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        'DSH Feather',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: 15.5),
                      ),
                    ),
                    if (conn.isConnected)
                      IconButton(
                        tooltip: 'Refresh chats',
                        visualDensity: VisualDensity.compact,
                        onPressed: sessionsState.loading
                            ? null
                            : () => unawaited(ref.read(sessionsProvider.notifier).refresh()),
                        icon: sessionsState.loading
                            ? SizedBox.square(
                                dimension: 14,
                                child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                              )
                            : Icon(Icons.refresh_rounded, size: 18, color: c.inkSecondary),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: OutlinedButton.icon(
                  onPressed: () {
                    ref.read(activeSessionIdProvider.notifier).select(null);
                    Navigator.of(context).pop();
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
                    setState(() {});
                  },
                  style: TextStyle(fontSize: 13.5, color: c.ink),
                  decoration: InputDecoration(
                    hintText: 'Search chats',
                    fillColor: c.bg,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    prefixIcon: Icon(Icons.search_rounded, size: 17, color: c.inkMuted),
                    prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    suffixIcon: _searchController.text.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () {
                              _searchController.clear();
                              ref.read(sessionsProvider.notifier).setSearchQuery('');
                              setState(() {});
                            },
                            icon: Icon(Icons.close_rounded, size: 16, color: c.inkMuted),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Divider(color: c.border, height: 1),

              // Grouped sessions list
              Expanded(
                child: _buildSessionsList(context, sessionsState, groups, activeId, conn.isConnected),
              ),

              // Bottom host switcher + settings
              Divider(color: c.border, height: 1),
              AnimatedCrossFade(
                firstChild: const SizedBox.shrink(),
                secondChild: Container(
                  color: c.bg,
                  constraints: const BoxConstraints(maxHeight: 190),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          children: [
                            for (final host in hostsState.hosts)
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
                                          host.name,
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
                          Navigator.of(context).pop();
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
                ),
                crossFadeState: _hostsExpanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                duration: FeatherStyle.animFast,
                sizeCurve: FeatherStyle.animCurve,
              ),
              InkWell(
                onTap: () => setState(() => _hostsExpanded = !_hostsExpanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      Icon(
                        hostsState.activeHost.isLocal
                            ? Icons.smartphone_rounded
                            : hostsState.activeHost.kind == HostKind.sshTunnel
                            ? Icons.terminal_rounded
                            : Icons.lan_outlined,
                        size: 18,
                        color: conn.isConnected ? c.success : c.inkSecondary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              hostsState.activeHost.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: c.ink),
                            ),
                            Text(
                              hostsState.activeHost.subtitle,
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
              Divider(color: c.border, height: 1),
              InkWell(
                onTap: () {
                  Navigator.of(context).pop();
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

  Widget _buildSessionsList(
    BuildContext context,
    SessionsState state,
    Map<String, List<SessionSummary>> groups,
    String? activeId,
    bool connected,
  ) {
    final c = context.featherColors;

    if (!connected && state.sessions.isEmpty) {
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
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            state.searchQuery.trim().isNotEmpty ? 'No matching chats.' : 'No chats yet.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: c.inkMuted),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
      children: [
        for (final entry in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
            child: Text(
              entry.key,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.inkMuted),
            ),
          ),
          for (final session in entry.value)
            _SessionRow(
              session: session,
              active: session.sessionId == activeId,
              onTap: () {
                ref.read(activeSessionIdProvider.notifier).select(session.sessionId);
                Navigator.of(context).pop();
              },
              onMore: () => unawaited(_showSessionActions(session)),
            ),
        ],
      ],
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.session,
    required this.active,
    required this.onTap,
    required this.onMore,
  });

  final SessionSummary session;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final rawTitle = session.title?.trim();
    final title = (rawTitle == null || rawTitle.isEmpty) ? 'New chat' : rawTitle;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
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
                Expanded(
                  child: Text(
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
                InkWell(
                  onTap: onMore,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.more_horiz_rounded, size: 16, color: c.inkMuted),
                  ),
                ),
              ],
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
