import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../runtime/engine_hibernate.dart';
import '../../state/chat_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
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
import 'engine_host_sheet.dart';

/// Primary DSH Feather chat workspace — decomposed orchestrator connecting the
/// app bar, collapsible in-chat search, banners, settled/live sliver message
/// canvas, pending overlays, and power composer.
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key});

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  bool _searchOpen = false;
  String _searchQuery = '';
  int _activeMatchCursor = 0;
  int _searchScrollNonce = 0;

  UserChatItem? _editingMessage;

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _handleMenuAction(ChatMenuAction action) {
    switch (action) {
      case ChatMenuAction.compact:
        unawaited(ref.read(chatProvider.notifier).sendMessage('/compact'));
      case ChatMenuAction.copyMarkdown:
        _copyMarkdown();
      case ChatMenuAction.settings:
        _openSettings();
    }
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
    if (_editingMessage != null) {
      setState(() => _editingMessage = null);
    }
    ref.read(activeSessionIdProvider.notifier).select(null);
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
      final UserChatItem u => u.text.toLowerCase().contains(lowerQuery),
      final AssistantChatItem a =>
        a.text.toLowerCase().contains(lowerQuery) || a.reasoning.toLowerCase().contains(lowerQuery),
      final ToolChatItem t =>
        t.name.toLowerCase().contains(lowerQuery) ||
            t.arguments.toLowerCase().contains(lowerQuery) ||
            t.resultText.toLowerCase().contains(lowerQuery),
      final NoticeChatItem n => n.text.toLowerCase().contains(lowerQuery),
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

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(activeSessionIdProvider, (previous, next) {
      if (previous != next) {
        if (_searchOpen || _searchQuery.isNotEmpty) {
          _closeSearch();
        }
        if (_editingMessage != null) {
          setState(() => _editingMessage = null);
        }
      }
    });

    // Only watch `items` when search is actively open with a non-empty query;
    // otherwise ChatPage never rebuilds on streaming ticks.
    final trimmedSearch = _searchOpen ? _searchQuery.trim() : '';
    final searchItems = trimmedSearch.isNotEmpty
        ? ref.watch(chatProvider.select((s) => s.items))
        : const <ChatItem>[];
    final matches = trimmedSearch.isNotEmpty
        ? _computeSearchMatches(searchItems, trimmedSearch)
        : const <({String key, int itemIndex})>[];
    final matchCount = matches.length;
    final clampedCursor = matchCount == 0 ? 0 : _activeMatchCursor.clamp(0, matchCount - 1);
    final activeMatch = matchCount > 0 ? matches[clampedCursor] : null;
    final matchKeySet = matchCount > 0 ? <String>{for (final m in matches) m.key} : const <String>{};

    return Scaffold(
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
      body: Column(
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
          const ChatTasksSection(),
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
              searchTotalItems: searchItems.length,
              searchScrollNonce: _searchScrollNonce,
            ),
          ),
          const ChatPendingOverlays(),
          ComposerBar(
            onOpenSettings: _openSettings,
            editingMessage: _editingMessage,
            onCancelEdit: _onCancelEdit,
            onOpenSearch: _openSearch,
            onCopyMarkdown: _copyMarkdown,
            onNewChat: _startNewChat,
            onOpenDiagnostics: _openDiagnostics,
            onViewLogs: () => unawaited(showEngineLogsSheet(context, ref)),
          ),
        ],
      ),
    );
  }
}
