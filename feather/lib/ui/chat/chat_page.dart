import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../runtime/engine_hibernate.dart';
import '../../state/chat_state.dart';
import '../../state/crash_log.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../../theme/feather_theme.dart';
import '../drawer/sessions_drawer.dart';
import '../settings/diagnostics_page.dart';
import '../settings/host_editor_dialog.dart';
import '../settings/settings_page.dart';
import '../widgets/engine_logs_sheet.dart';
import 'chat_app_bar.dart';
import 'chat_banners.dart';
import 'chat_message_list.dart';
import 'chat_search_bar.dart';
import 'composer_bar.dart';
import 'conversation_outline_sheet.dart';
import 'engine_host_sheet.dart';
import 'quick_switcher_dialog.dart';
import 'session_export_sheet.dart';

/// Viewport width threshold switching from mobile slide-over [SessionsDrawer]
/// to the persistent resizable desktop/tablet split-pane layout.
const double kDesktopSplitBreakpoint = 900.0;

/// Primary DSH Feather chat workspace — decomposed orchestrator connecting the
/// app bar, collapsible in-chat search, banners, settled/live sliver message
/// canvas, pending overlays, and power composer.
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key});

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  static const double _kMinSidebarWidth = 240.0;
  static const double _kMaxSidebarWidth = 380.0;
  static const double _kDefaultSidebarWidth = 280.0;
  static const double _kMaxReadingWidth = 860.0;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  bool _sidebarVisible = true;
  double _sidebarWidth = _kDefaultSidebarWidth;
  bool _quickSwitcherOpen = false;
  bool _isWideLayout = false;

  bool _searchOpen = false;
  String _searchQuery = '';
  int _activeMatchCursor = 0;
  int _searchScrollNonce = 0;

  List<ChatItem>? _cachedSearchItems;
  String _cachedSearchQuery = '';
  List<({String key, int itemIndex})> _cachedSearchMatches = const [];
  Set<String> _cachedSearchMatchKeys = const <String>{};

  String? _jumpTargetKey;
  int _jumpTargetIndex = -1;
  int _jumpTotalItems = 0;
  int _jumpScrollNonce = 0;

  UserChatItem? _editingMessage;

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final safeMessage = FeatherCrashLog.redact(message);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(safeMessage)));
  }

  void _handleMenuAction(ChatMenuAction action) {
    switch (action) {
      case ChatMenuAction.outline:
        _openOutline();
      case ChatMenuAction.exportStats:
        _openExportSheet();
      case ChatMenuAction.compact:
        unawaited(ref.read(chatProvider.notifier).sendMessage('/compact'));
      case ChatMenuAction.copyMarkdown:
        _copyMarkdown();
      case ChatMenuAction.settings:
        _openSettings();
    }
  }

  void _openOutline() {
    final items = ref.read(chatProvider).items;
    unawaited(
      showConversationOutlineSheet(
        context,
        items: items,
        onJumpToItem: _jumpToItem,
      ),
    );
  }

  void _jumpToItem(String itemKey, int itemIndex) {
    final totalItems = ref.read(chatProvider).items.length;
    if (itemIndex < 0 || itemIndex >= totalItems) return;
    setState(() {
      _jumpTargetKey = itemKey;
      _jumpTargetIndex = itemIndex;
      _jumpTotalItems = totalItems;
      _jumpScrollNonce++;
    });
  }

  void _openExportSheet() {
    final chat = ref.read(chatProvider);
    unawaited(
      showSessionExportSheet(
        context,
        items: chat.items,
        title: chat.title,
        sessionId: chat.sessionId,
      ),
    );
  }

  void _copyMarkdown() {
    final markdown = ref.read(chatProvider.notifier).exportMarkdown();
    if (markdown.trim().isEmpty) {
      _showSnack('Nothing to copy yet.');
      return;
    }
    unawaited(Clipboard.setData(ClipboardData(text: markdown)));
    _showSnack('Copied chat Markdown');
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
      ),
    );
  }

  void _openDiagnostics() {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const DiagnosticsPage()),
      ),
    );
  }

  void _startNewChat() {
    _closeSearch();
    if (_editingMessage != null || _jumpTargetKey != null) {
      setState(() {
        _editingMessage = null;
        _jumpTargetKey = null;
        _jumpTargetIndex = -1;
        _jumpTotalItems = 0;
      });
    }
    ref.read(activeSessionIdProvider.notifier).select(null);
  }

  Future<void> _addAndSelectHost() async {
    final host = await showHostEditorSheet(context);
    if (host == null || !mounted) return;
    try {
      await ref.read(hostsProvider.notifier).saveHost(host);
      if (!mounted) return;
      await ref.read(hostsProvider.notifier).selectHost(host.id);
      if (!mounted) return;
      ref.read(engineHibernatedProvider.notifier).onActiveHostChanged(host.isLocal);
    } on Object catch (e) {
      _showSnack('Could not save host securely: $e');
    }
  }

  Future<void> _showEngineAndHostSheet() {
    return showEngineHostSheet(
      context,
      onOpenSettings: _openSettings,
      onAddHost: _addAndSelectHost,
    );
  }

  void _toggleSearch() {
    if (_searchOpen) {
      _closeSearch();
    } else {
      _openSearch();
    }
  }

  void _openSearch() {
    if (!_searchOpen) {
      setState(() => _searchOpen = true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _closeSearch() {
    if (!_searchOpen && _searchQuery.isEmpty) return;
    _searchController.clear();
    _cachedSearchItems = null;
    _cachedSearchQuery = '';
    _cachedSearchMatches = const [];
    _cachedSearchMatchKeys = const <String>{};
    setState(() {
      _searchOpen = false;
      _searchQuery = '';
      _activeMatchCursor = 0;
    });
  }

  void _onSearchQueryChanged(String value) {
    setState(() {
      _searchQuery = value;
      _activeMatchCursor = 0;
      _searchScrollNonce++;
    });
  }

  void _stepSearchMatch(int delta, int matchCount) {
    if (matchCount <= 0) return;
    setState(() {
      _activeMatchCursor = (_activeMatchCursor + delta) % matchCount;
      if (_activeMatchCursor < 0) _activeMatchCursor += matchCount;
      _searchScrollNonce++;
    });
  }

  static bool _itemMatchesQuery(ChatItem item, String lowerQuery) {
    return switch (item) {
      final UserChatItem u => u.text.isNotEmpty && u.text.toLowerCase().contains(lowerQuery),
      final AssistantChatItem a =>
        (a.text.isNotEmpty && a.text.toLowerCase().contains(lowerQuery)) ||
            (a.reasoning.isNotEmpty && a.reasoning.toLowerCase().contains(lowerQuery)),
      final ToolChatItem t =>
        (t.name.isNotEmpty && t.name.toLowerCase().contains(lowerQuery)) ||
            (t.arguments.isNotEmpty && t.arguments.toLowerCase().contains(lowerQuery)) ||
            (t.resultText.isNotEmpty && t.resultText.toLowerCase().contains(lowerQuery)),
      final NoticeChatItem n => n.text.isNotEmpty && n.text.toLowerCase().contains(lowerQuery),
    };
  }

  List<({String key, int itemIndex})> _computeSearchMatches(List<ChatItem> items, String rawQuery) {
    final query = rawQuery.trim().toLowerCase();
    if (query.isEmpty) return const [];
    final matches = <({String key, int itemIndex})>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (_itemMatchesQuery(item, query)) {
        matches.add((key: item.key, itemIndex: i));
      }
    }
    return matches;
  }

  void _syncMemoizedSearchMatches(List<ChatItem> items, String trimmedQuery) {
    if (trimmedQuery.isEmpty) {
      _cachedSearchItems = null;
      _cachedSearchQuery = '';
      _cachedSearchMatches = const [];
      _cachedSearchMatchKeys = const <String>{};
      return;
    }
    if (identical(items, _cachedSearchItems) && trimmedQuery == _cachedSearchQuery) {
      return;
    }
    final matches = _computeSearchMatches(items, trimmedQuery);
    _cachedSearchItems = items;
    _cachedSearchQuery = trimmedQuery;
    _cachedSearchMatches = matches;
    _cachedSearchMatchKeys = matches.isEmpty
        ? const <String>{}
        : Set<String>.unmodifiable({for (final m in matches) m.key});
  }

  void _onEditUserMessage(UserChatItem item) {
    setState(() => _editingMessage = item);
  }

  void _onCancelEdit() {
    if (_editingMessage != null) {
      setState(() => _editingMessage = null);
    }
  }

  void _onRegenerate() {
    unawaited(ref.read(chatProvider.notifier).regenerateLastTurn());
  }

  Future<void> _onBranchFromItem(ChatItem item) async {
    final forkedId = await ref.read(chatProvider.notifier).branchFromItem(item);
    if (!mounted || forkedId == null) return;
    _showSnack('Branched into a new chat');
  }

  void _toggleSidebar() {
    if (_isWideLayout) {
      setState(() => _sidebarVisible = !_sidebarVisible);
      return;
    }
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null) return;
    if (scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
    } else {
      scaffold.openDrawer();
    }
  }

  Future<void> _openQuickSwitcher() async {
    if (_quickSwitcherOpen || !mounted) return;
    _quickSwitcherOpen = true;
    try {
      await showQuickSwitcherDialog(
        context,
        onNewChat: _startNewChat,
        onToggleSidebar: _toggleSidebar,
        onOpenSearch: _openSearch,
        onOpenExport: _openExportSheet,
        onOpenOutline: _openOutline,
        onOpenDiagnostics: _openDiagnostics,
        onViewLogs: () => showEngineLogsSheet(context, ref),
        onOpenSettings: _openSettings,
      );
    } finally {
      _quickSwitcherOpen = false;
    }
  }

  Widget _buildChatWorkspaceBody({
    required String trimmedSearch,
    required int matchCount,
    required int clampedCursor,
    required ({String key, int itemIndex})? activeMatch,
    required Set<String> matchKeySet,
    required int searchTotalItems,
    required bool hasTodos,
    required bool hasPendingOverlay,
    required bool hasTopBanner,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availH = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : math.max(0.0, MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom);
        final isCompactHeight = availH < 300;
        final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
        final composerReserve = 136.0 + (textScale > 1.0 ? (textScale - 1.0) * 52.0 : 0.0);
        final tasksHeaderReserve = hasTodos ? (42.0 * math.max(1.0, textScale)) : 0.0;
        final searchReserve = _searchOpen ? 50.0 : 0.0;
        final topBannerReserve = hasTopBanner ? 44.0 : 0.0;
        final remainingForOverlays = math.max(
          0.0,
          availH - composerReserve - tasksHeaderReserve - searchReserve - topBannerReserve,
        );

        final double maxTasksHeight;
        final double maxPendingHeight;
        if (hasTodos && hasPendingOverlay) {
          final desiredTasks = isCompactHeight
              ? math.min(80.0, availH * 0.16)
              : math.min(200.0, availH * 0.28);
          final desiredPending = isCompactHeight
              ? math.min(120.0, availH * 0.34)
              : math.min(340.0, availH * 0.42);
          final totalDesired = desiredTasks + desiredPending;
          if (totalDesired > remainingForOverlays && totalDesired > 0) {
            final scale = remainingForOverlays / totalDesired;
            maxTasksHeight = desiredTasks * scale;
            maxPendingHeight = desiredPending * scale;
          } else {
            maxTasksHeight = desiredTasks;
            maxPendingHeight = desiredPending;
          }
        } else if (hasTodos) {
          final cap = isCompactHeight ? 80.0 : 200.0;
          final ratio = isCompactHeight ? 0.24 : 0.28;
          maxTasksHeight = math.min(remainingForOverlays, math.min(cap, availH * ratio));
          maxPendingHeight = 0.0;
        } else if (hasPendingOverlay) {
          final cap = isCompactHeight ? 120.0 : 340.0;
          maxTasksHeight = 0.0;
          maxPendingHeight = math.min(remainingForOverlays, math.min(cap, availH * 0.42));
        } else {
          maxTasksHeight = 0.0;
          maxPendingHeight = 0.0;
        }

        final maxPaletteHeight = math.max(
          0.0,
          math.min(
            isCompactHeight ? 110.0 : 220.0,
            math.min(
              availH * (isCompactHeight ? 0.26 : 0.32),
              math.max(36.0, availH - composerReserve - 16.0),
            ),
          ),
        );

        return Column(
          children: [
            if (_searchOpen)
              ChatSearchBar(
                controller: _searchController,
                focusNode: _searchFocusNode,
                hasQuery: trimmedSearch.isNotEmpty,
                matchCount: matchCount,
                currentMatchIndex: clampedCursor,
                onChanged: _onSearchQueryChanged,
                onPrevious: () => _stepSearchMatch(-1, matchCount),
                onNext: () => _stepSearchMatch(1, matchCount),
                onClose: _closeSearch,
              ),
            const ChatErrorBanner(),
            const ChatCommandNoticeBanner(),
            const ChatCachedPreviewBanner(),
            ChatTasksSection(maxExpandedHeight: maxTasksHeight),
            Expanded(
              child: ChatMessageList(
                onViewLogs: () => showEngineLogsSheet(context, ref),
                onConnectRemote: _addAndSelectHost,
                onOpenSettings: _openSettings,
                onEditUserMessage: _onEditUserMessage,
                onRegenerate: _onRegenerate,
                onBranchFromItem: (item) => unawaited(_onBranchFromItem(item)),
                searchMatchKeys: matchKeySet,
                activeSearchMatchKey: activeMatch?.key,
                activeSearchItemIndex: activeMatch?.itemIndex ?? -1,
                searchTotalItems: searchTotalItems,
                searchScrollNonce: _searchScrollNonce,
                jumpTargetKey: _jumpTargetKey,
                jumpTargetIndex: _jumpTargetIndex,
                jumpTotalItems: _jumpTotalItems,
                jumpScrollNonce: _jumpScrollNonce,
              ),
            ),
            ChatPendingOverlays(maxHeight: maxPendingHeight),
            ComposerBar(
              onOpenSettings: _openSettings,
              editingMessage: _editingMessage,
              onCancelEdit: _onCancelEdit,
              onOpenSearch: _openSearch,
              onOpenOutline: _openOutline,
              onOpenExport: _openExportSheet,
              onCopyMarkdown: _copyMarkdown,
              onNewChat: _startNewChat,
              onOpenDiagnostics: _openDiagnostics,
              onViewLogs: () => unawaited(showEngineLogsSheet(context, ref)),
              maxPaletteHeight: maxPaletteHeight,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(activeSessionIdProvider, (previous, next) {
      if (previous != next) {
        if (_searchOpen || _searchQuery.isNotEmpty) {
          _closeSearch();
        }
        if (_editingMessage != null || _jumpTargetKey != null) {
          setState(() {
            _editingMessage = null;
            _jumpTargetKey = null;
            _jumpTargetIndex = -1;
            _jumpTotalItems = 0;
          });
        }
      }
    });

    // Only watch `items` when search is actively open with a non-empty query;
    // otherwise ChatPage never rebuilds on streaming ticks. Memoized on
    // `(identical(items), trimmedQuery)` so Prev/Next stepping does 0ms work.
    final trimmedSearch = _searchOpen ? _searchQuery.trim() : '';
    final searchItems = trimmedSearch.isNotEmpty
        ? ref.watch(chatProvider.select((s) => s.items))
        : const <ChatItem>[];
    _syncMemoizedSearchMatches(searchItems, trimmedSearch);
    final matches = _cachedSearchMatches;
    final matchCount = matches.length;
    final clampedCursor = matchCount == 0 ? 0 : _activeMatchCursor.clamp(0, matchCount - 1);
    final activeMatch = matchCount > 0 ? matches[clampedCursor] : null;
    final matchKeySet = _cachedSearchMatchKeys;

    final (hasTodos, hasPendingOverlay, hasTopBanner) = ref.watch(
      chatProvider.select(
        (s) => (
          s.todos.isNotEmpty,
          s.pendingApprovals.isNotEmpty || s.pendingQuestions.isNotEmpty,
          (s.error?.trim().isNotEmpty ?? false) ||
              (s.commandNotice?.trim().isNotEmpty ?? false) ||
              s.isCachedPreview,
        ),
      ),
    );
    final useMeta = ref.watch(featherPlatformProvider.select((p) => p.usesMetaShortcut));
    final c = context.featherColors;

    final workspaceBody = _buildChatWorkspaceBody(
      trimmedSearch: trimmedSearch,
      matchCount: matchCount,
      clampedCursor: clampedCursor,
      activeMatch: activeMatch,
      matchKeySet: matchKeySet,
      searchTotalItems: searchItems.length,
      hasTodos: hasTodos,
      hasPendingOverlay: hasPendingOverlay,
      hasTopBanner: hasTopBanner,
    );

    final shortcuts = <ShortcutActivator, VoidCallback>{
      SingleActivator(LogicalKeyboardKey.keyK, meta: useMeta, control: !useMeta): () =>
          unawaited(_openQuickSwitcher()),
      SingleActivator(LogicalKeyboardKey.keyN, meta: useMeta, control: !useMeta): _startNewChat,
      SingleActivator(LogicalKeyboardKey.keyF, meta: useMeta, control: !useMeta): _openSearch,
      SingleActivator(LogicalKeyboardKey.keyB, meta: useMeta, control: !useMeta): _toggleSidebar,
      SingleActivator(LogicalKeyboardKey.comma, meta: useMeta, control: !useMeta): _openSettings,
    };

    return CallbackShortcuts(
      bindings: shortcuts,
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= kDesktopSplitBreakpoint;
            _isWideLayout = isWide;

            if (!isWide) {
              return Scaffold(
                key: _scaffoldKey,
                drawer: SessionsDrawer(
                  onOpenSettings: _openSettings,
                  onAddHost: _addAndSelectHost,
                ),
                appBar: ChatAppBar(
                  searchOpen: _searchOpen,
                  onTapHostPill: _showEngineAndHostSheet,
                  onToggleSearch: _toggleSearch,
                  onNewChat: _startNewChat,
                  onMenuAction: _handleMenuAction,
                ),
                body: workspaceBody,
              );
            }

            return Scaffold(
              key: _scaffoldKey,
              body: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_sidebarVisible) ...[
                    SizedBox(
                      width: _sidebarWidth,
                      child: SessionsSidebarBody(
                        embedded: true,
                        onOpenSettings: _openSettings,
                        onAddHost: _addAndSelectHost,
                        onNewChat: _startNewChat,
                        onToggleCollapse: _toggleSidebar,
                      ),
                    ),
                    MouseRegion(
                      cursor: SystemMouseCursors.resizeColumn,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragUpdate: (details) {
                          setState(() {
                            _sidebarWidth = (_sidebarWidth + details.delta.dx).clamp(
                              _kMinSidebarWidth,
                              _kMaxSidebarWidth,
                            );
                          });
                        },
                        child: SizedBox(
                          width: 4,
                          child: Center(
                            child: VerticalDivider(
                              width: 1,
                              thickness: 1,
                              color: c.border,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  Expanded(
                    child: Scaffold(
                      appBar: ChatAppBar(
                        searchOpen: _searchOpen,
                        isWideLayout: true,
                        sidebarVisible: _sidebarVisible,
                        onToggleSidebar: _toggleSidebar,
                        onOpenQuickSwitcher: () => unawaited(_openQuickSwitcher()),
                        onTapHostPill: _showEngineAndHostSheet,
                        onToggleSearch: _toggleSearch,
                        onNewChat: _startNewChat,
                        onMenuAction: _handleMenuAction,
                      ),
                      body: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: _kMaxReadingWidth),
                          child: workspaceBody,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
