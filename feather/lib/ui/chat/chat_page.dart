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

/// Incremental in-chat search cache that memoizes settled transcript matches
/// independently from the live streaming tail so streaming ticks scan only
/// `liveTailItems` in O(liveTail) instead of rescanning the full transcript.
@visibleForTesting
class ChatSearchCache {
  List<ChatItem>? _settledRef;
  String _settledNormalizedQuery = '';
  List<({String key, int itemIndex})> _settledMatches = const [];

  List<ChatItem>? _liveRef;
  String _liveNormalizedQuery = '';
  int _liveBaseIndex = 0;
  List<({String key, int itemIndex})> _liveMatches = const [];

  List<({String key, int itemIndex})> _combinedMatches = const [];
  Set<String> _combinedMatchKeys = const <String>{};

  @visibleForTesting
  int settledScanCount = 0;

  @visibleForTesting
  int liveScanCount = 0;

  List<({String key, int itemIndex})> get matches => _combinedMatches;

  Set<String> get matchKeys => _combinedMatchKeys;

  static bool itemMatchesQuery(ChatItem item, String lowerQuery) {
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

  void clear() {
    _settledRef = null;
    _settledNormalizedQuery = '';
    _settledMatches = const [];
    _liveRef = null;
    _liveNormalizedQuery = '';
    _liveBaseIndex = 0;
    _liveMatches = const [];
    _combinedMatches = const [];
    _combinedMatchKeys = const <String>{};
  }

  void sync({
    required List<ChatItem> settledItems,
    required List<ChatItem> liveTailItems,
    required String normalizedQuery,
  }) {
    if (normalizedQuery.isEmpty) {
      clear();
      return;
    }

    var changed = false;
    if (!identical(settledItems, _settledRef) || normalizedQuery != _settledNormalizedQuery) {
      settledScanCount++;
      _settledRef = settledItems;
      _settledNormalizedQuery = normalizedQuery;
      final out = <({String key, int itemIndex})>[];
      for (var i = 0; i < settledItems.length; i++) {
        final item = settledItems[i];
        if (itemMatchesQuery(item, normalizedQuery)) {
          out.add((key: item.key, itemIndex: i));
        }
      }
      _settledMatches = out;
      changed = true;
    }

    final baseIndex = settledItems.length;
    if (!identical(liveTailItems, _liveRef) ||
        normalizedQuery != _liveNormalizedQuery ||
        baseIndex != _liveBaseIndex) {
      if (liveTailItems.isNotEmpty) {
        liveScanCount++;
        final out = <({String key, int itemIndex})>[];
        for (var i = 0; i < liveTailItems.length; i++) {
          final item = liveTailItems[i];
          if (itemMatchesQuery(item, normalizedQuery)) {
            out.add((key: item.key, itemIndex: baseIndex + i));
          }
        }
        _liveMatches = out;
      } else {
        _liveMatches = const [];
      }
      _liveRef = liveTailItems;
      _liveNormalizedQuery = normalizedQuery;
      _liveBaseIndex = baseIndex;
      changed = true;
    }

    if (!changed) return;

    if (_settledMatches.isEmpty && _liveMatches.isEmpty) {
      _combinedMatches = const [];
      _combinedMatchKeys = const <String>{};
    } else if (_liveMatches.isEmpty) {
      _combinedMatches = _settledMatches;
      _combinedMatchKeys = Set<String>.unmodifiable({for (final m in _settledMatches) m.key});
    } else if (_settledMatches.isEmpty) {
      _combinedMatches = _liveMatches;
      _combinedMatchKeys = Set<String>.unmodifiable({for (final m in _liveMatches) m.key});
    } else {
      final combined = <({String key, int itemIndex})>[..._settledMatches, ..._liveMatches];
      _combinedMatches = combined;
      _combinedMatchKeys = Set<String>.unmodifiable({for (final m in combined) m.key});
    }
  }
}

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
  static const Duration _kSearchDebounce = Duration(milliseconds: 120);

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ChatSearchCache _searchCache = ChatSearchCache();

  bool _sidebarVisible = true;
  double _sidebarWidth = _kDefaultSidebarWidth;
  bool _quickSwitcherOpen = false;
  bool _isWideLayout = false;

  bool _searchOpen = false;
  String _searchQuery = '';
  String? _pendingSearchQuery;
  Timer? _searchDebounceTimer;
  int _activeMatchCursor = 0;
  int _searchScrollNonce = 0;

  String? _jumpTargetKey;
  int _jumpTargetIndex = -1;
  int _jumpTotalItems = 0;
  int _jumpScrollNonce = 0;

  UserChatItem? _editingMessage;

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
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
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = null;
    _pendingSearchQuery = null;
    if (!_searchOpen && _searchQuery.isEmpty) return;
    _searchController.clear();
    _searchCache.clear();
    setState(() {
      _searchOpen = false;
      _searchQuery = '';
      _activeMatchCursor = 0;
    });
  }

  void _applySearchQuery(String value) {
    setState(() {
      _searchQuery = value;
      _activeMatchCursor = 0;
      _searchScrollNonce++;
    });
  }

  void _flushPendingSearchQuery() {
    _searchDebounceTimer = null;
    final pending = _pendingSearchQuery;
    _pendingSearchQuery = null;
    if (!mounted || pending == null || pending == _searchQuery) return;
    _applySearchQuery(pending);
  }

  void _onSearchQueryChanged(String value) {
    if (value.trim().isEmpty) {
      _searchDebounceTimer?.cancel();
      _searchDebounceTimer = null;
      _pendingSearchQuery = null;
      if (_searchQuery.isNotEmpty) {
        _applySearchQuery('');
      }
      return;
    }
    if (_searchDebounceTimer == null) {
      _pendingSearchQuery = null;
      _applySearchQuery(value);
      _searchDebounceTimer = Timer(_kSearchDebounce, _flushPendingSearchQuery);
      return;
    }
    _pendingSearchQuery = value;
    _searchDebounceTimer!.cancel();
    _searchDebounceTimer = Timer(_kSearchDebounce, _flushPendingSearchQuery);
  }

  void _stepSearchMatch(int delta, int matchCount) {
    var effectiveMatchCount = matchCount;
    if (_pendingSearchQuery != null) {
      _searchDebounceTimer?.cancel();
      _flushPendingSearchQuery();
      final normalized = _searchOpen ? _searchQuery.trim().toLowerCase() : '';
      if (normalized.isNotEmpty) {
        final chat = ref.read(chatProvider);
        _searchCache.sync(
          settledItems: chat.settledItems,
          liveTailItems: chat.liveTailItems,
          normalizedQuery: normalized,
        );
        effectiveMatchCount = _searchCache.matches.length;
      } else {
        effectiveMatchCount = 0;
      }
    }
    if (effectiveMatchCount <= 0) return;
    setState(() {
      _activeMatchCursor = (_activeMatchCursor + delta) % effectiveMatchCount;
      if (_activeMatchCursor < 0) _activeMatchCursor += effectiveMatchCount;
      _searchScrollNonce++;
    });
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
    required int topBannerCount,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availH = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : math.max(0.0, MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom);
        final isCompactHeight = availH < 300;
        final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
        final scaleFactor = math.max(1.0, textScale);
        final editBannerReserve = _editingMessage != null ? (34.0 * scaleFactor) : 0.0;
        final composerReserve = 136.0 + (textScale > 1.0 ? (textScale - 1.0) * 52.0 : 0.0);
        final tasksHeaderReserve = hasTodos ? (42.0 * scaleFactor) : 0.0;
        final searchReserve = _searchOpen ? (50.0 * scaleFactor) : 0.0;
        final topBannerReserve = (topBannerCount * 44.0 * scaleFactor) + editBannerReserve;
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

        final paletteRoom = math.max(
          0.0,
          remainingForOverlays - maxTasksHeight - maxPendingHeight - 16.0,
        );
        final maxPaletteHeight = math.max(
          0.0,
          math.min(
            isCompactHeight ? 110.0 : 220.0,
            math.min(
              availH * (isCompactHeight ? 0.26 : 0.32),
              paletteRoom,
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
                maxContentWidth: constraints.hasBoundedWidth ? constraints.maxWidth : null,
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
              compactHeight: isCompactHeight,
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

    // Only watch `(settledItems, liveTailItems)` when search is actively open
    // with a non-empty query; settled matches stay memoized by list identity so
    // streaming ticks scan only `liveTailItems` in O(liveTail).
    final trimmedSearch = _searchOpen ? _searchQuery.trim() : '';
    final normalizedSearch = trimmedSearch.toLowerCase();
    final (settledSearchItems, liveSearchItems) = normalizedSearch.isNotEmpty
        ? ref.watch(chatProvider.select((s) => (s.settledItems, s.liveTailItems)))
        : (const <ChatItem>[], const <ChatItem>[]);
    _searchCache.sync(
      settledItems: settledSearchItems,
      liveTailItems: liveSearchItems,
      normalizedQuery: normalizedSearch,
    );
    final matches = _searchCache.matches;
    final matchCount = matches.length;
    final clampedCursor = matchCount == 0 ? 0 : _activeMatchCursor.clamp(0, matchCount - 1);
    final activeMatch = matchCount > 0 ? matches[clampedCursor] : null;
    final matchKeySet = _searchCache.matchKeys;
    final searchTotalItems = settledSearchItems.length + liveSearchItems.length;

    final (hasTodos, hasPendingOverlay, topBannerCount) = ref.watch(
      chatProvider.select(
        (s) => (
          s.todos.isNotEmpty,
          s.pendingApprovals.isNotEmpty || s.pendingQuestions.isNotEmpty,
          ((s.error?.trim().isNotEmpty ?? false) ? 1 : 0) +
              ((s.commandNotice?.trim().isNotEmpty ?? false) ? 1 : 0) +
              (s.isCachedPreview ? 1 : 0),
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
      searchTotalItems: searchTotalItems,
      hasTodos: hasTodos,
      hasPendingOverlay: hasPendingOverlay,
      topBannerCount: topBannerCount,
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
