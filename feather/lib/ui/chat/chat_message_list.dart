import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent, ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_state.dart';
import '../../theme/feather_theme.dart';
import 'chat_message_items.dart';
import 'empty_chat_canvas.dart';

/// High-performance chat message canvas backed by a multi-sliver [CustomScrollView].
///
/// Splits settled transcript history (`SliverList` with O(1) memoized
/// `findChildIndexCallback`) from the live streaming tail + optimistic pending
/// messages (`SliverToBoxAdapter`) so high-frequency streaming deltas rebuild
/// zero settled message rows.
class ChatMessageList extends ConsumerStatefulWidget {
  const ChatMessageList({
    super.key,
    required this.onViewLogs,
    required this.onConnectRemote,
    required this.onOpenSettings,
    required this.onEditUserMessage,
    required this.onRegenerate,
    required this.onBranchFromItem,
    this.maxContentWidth,
    this.searchMatchKeys = const <String>{},
    this.activeSearchMatchKey,
    this.activeSearchItemIndex = -1,
    this.searchTotalItems = 0,
    this.searchScrollNonce = 0,
    this.jumpTargetKey,
    this.jumpTargetIndex = -1,
    this.jumpTotalItems = 0,
    this.jumpScrollNonce = 0,
  });

  final Future<void> Function() onViewLogs;
  final Future<void> Function() onConnectRemote;
  final VoidCallback onOpenSettings;
  final ValueChanged<UserChatItem> onEditUserMessage;
  final VoidCallback onRegenerate;
  final ValueChanged<ChatItem> onBranchFromItem;
  final double? maxContentWidth;
  final Set<String> searchMatchKeys;
  final String? activeSearchMatchKey;
  final int activeSearchItemIndex;
  final int searchTotalItems;
  final int searchScrollNonce;
  final String? jumpTargetKey;
  final int jumpTargetIndex;
  final int jumpTotalItems;
  final int jumpScrollNonce;

  @override
  ConsumerState<ChatMessageList> createState() => _ChatMessageListState();
}

class _VisibleIndexTracker {
  int? minIndex;
  int? maxIndex;

  bool get hasRange => minIndex != null && maxIndex != null;

  void reset() {
    minIndex = null;
    maxIndex = null;
  }

  void record(int index) {
    final min = minIndex;
    final max = maxIndex;
    if (min == null || index < min) minIndex = index;
    if (max == null || index > max) maxIndex = index;
  }
}

class _ChatMessageListState extends ConsumerState<ChatMessageList> {
  static const int _kMaxSearchScrollPasses = 8;
  static const double _kReengageAutoFollowPixels = 24.0;

  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _showScrollToBottom = ValueNotifier<bool>(false);
  final Map<String, GlobalKey> _searchAnchorKeys = <String, GlobalKey>{};
  final _VisibleIndexTracker _visibleIndexTracker = _VisibleIndexTracker();

  String? _lastSessionId;
  bool _lastWasEmpty = true;
  int _lastSettledCount = 0;
  String? _lastFirstSettledKey;
  int _lastPendingCount = 0;
  bool _scrollScheduled = false;
  bool _scrollImmediate = false;
  bool _scrollForce = false;
  bool _autoFollowBottom = true;
  bool _programmaticJump = false;
  int _searchNavToken = 0;
  double? _preHistoryPixels;
  double? _preHistoryMaxExtent;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScrollChanged);
    _syncSearchAnchorKeys();
    final initial = ref.read(chatProvider);
    _lastSessionId = initial.sessionId;
    _lastSettledCount = initial.settledItems.length;
    _lastFirstSettledKey = initial.settledItems.firstOrNull?.key;
    _lastPendingCount = initial.pendingMessages.length;
    _lastWasEmpty =
        initial.settledItems.isEmpty &&
        initial.liveTailItems.isEmpty &&
        initial.pendingMessages.isEmpty;
    if (!_lastWasEmpty) {
      _scrollToBottomIfNear(immediate: true, force: true);
    }
  }

  @override
  void didUpdateWidget(ChatMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSearchAnchorKeys();
    if (widget.activeSearchMatchKey != null &&
        (widget.activeSearchMatchKey != oldWidget.activeSearchMatchKey ||
            widget.searchScrollNonce != oldWidget.searchScrollNonce)) {
      _scrollToMatch(
        widget.activeSearchMatchKey!,
        widget.activeSearchItemIndex,
        widget.searchTotalItems,
      );
    } else if (widget.jumpTargetKey != null &&
        widget.jumpScrollNonce != oldWidget.jumpScrollNonce) {
      _scrollToMatch(
        widget.jumpTargetKey!,
        widget.jumpTargetIndex,
        widget.jumpTotalItems,
      );
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScrollChanged);
    _scrollController.dispose();
    _showScrollToBottom.dispose();
    super.dispose();
  }

  void _syncSearchAnchorKeys() {
    final activeKey = widget.activeSearchMatchKey;
    final jumpKey = widget.jumpTargetKey;
    if (activeKey == null && jumpKey == null) {
      if (_searchAnchorKeys.isNotEmpty) {
        _searchAnchorKeys.clear();
      }
      return;
    }
    _searchAnchorKeys.removeWhere(
      (k, _) => k != activeKey && k != jumpKey,
    );
    if (activeKey != null) {
      _searchAnchorKeys.putIfAbsent(activeKey, GlobalKey.new);
    }
    if (jumpKey != null) {
      _searchAnchorKeys.putIfAbsent(jumpKey, GlobalKey.new);
    }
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
    _autoFollowBottom = true;
    unawaited(
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: FeatherStyle.animMedium,
        curve: FeatherStyle.animCurve,
      ),
    );
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification) {
      if (notification.direction == ScrollDirection.forward) {
        _autoFollowBottom = false;
      }
      // Do NOT re-enable on ScrollDirection.idle because a ballistic upward
      // fling emits idle immediately when the user lifts their finger.
    } else if (notification is ScrollUpdateNotification && !_programmaticJump) {
      final delta = notification.scrollDelta ?? 0.0;
      if (delta < 0) {
        // Any non-programmatic upward scroll (touch drag, mouse wheel, trackpad,
        // scrollbar, or keyboard) immediately disengages auto-follow.
        _autoFollowBottom = false;
      } else if (delta > 0) {
        final distanceToBottom = notification.metrics.maxScrollExtent - notification.metrics.pixels;
        if (distanceToBottom <= _kReengageAutoFollowPixels) {
          _autoFollowBottom = true;
        }
      }
    }
    return false;
  }

  void _scrollToBottomIfNear({required bool immediate, bool force = false}) {
    if (!force) {
      if (!_autoFollowBottom || !_scrollController.hasClients) return;
    } else {
      _autoFollowBottom = true;
    }
    _scrollImmediate = _scrollImmediate || immediate;
    _scrollForce = _scrollForce || force;
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final useJump = _scrollImmediate;
      final forced = _scrollForce;
      _scrollScheduled = false;
      _scrollImmediate = false;
      _scrollForce = false;
      if (!mounted || !_scrollController.hasClients) return;
      if (!forced && !_autoFollowBottom) return;
      final target = _scrollController.position.maxScrollExtent;
      if (useJump) {
        if (_scrollController.position.pixels != target) {
          _programmaticJump = true;
          try {
            _scrollController.jumpTo(target);
          } finally {
            _programmaticJump = false;
          }
        }
        if (_showScrollToBottom.value) {
          _showScrollToBottom.value = false;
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

  void _scrollToMatch(String matchKey, int itemIndex, int totalItems) {
    _autoFollowBottom = false;
    final token = ++_searchNavToken;
    _convergeScrollToMatch(
      token: token,
      matchKey: matchKey,
      itemIndex: itemIndex,
      totalItems: totalItems,
      pass: 0,
      lastEstimate: null,
    );
  }

  void _convergeScrollToMatch({
    required int token,
    required String matchKey,
    required int itemIndex,
    required int totalItems,
    required int pass,
    required double? lastEstimate,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || token != _searchNavToken) return;
      final anchorCtx = _searchAnchorKeys[matchKey]?.currentContext;
      if (anchorCtx != null) {
        unawaited(
          Scrollable.ensureVisible(
            anchorCtx,
            duration: pass == 0 ? FeatherStyle.animMedium : FeatherStyle.animFast,
            curve: FeatherStyle.animCurve,
            alignment: 0.25,
          ),
        );
        return;
      }
      if (pass >= _kMaxSearchScrollPasses || !_scrollController.hasClients || itemIndex < 0 || totalItems <= 1) {
        return;
      }

      final pos = _scrollController.position;
      if (!pos.hasContentDimensions) return;
      final minExtent = pos.minScrollExtent;
      final maxExtent = pos.maxScrollExtent;
      if (maxExtent <= minExtent) return;
      final span = maxExtent - minExtent;
      final fraction = (itemIndex / (totalItems - 1)).clamp(0.0, 1.0);
      final projected = (minExtent + fraction * span).clamp(minExtent, maxExtent);

      double target;
      if (pass == 0 || lastEstimate == null) {
        target = projected;
      } else if (_visibleIndexTracker.hasRange && itemIndex > _visibleIndexTracker.maxIndex!) {
        final gap = itemIndex - _visibleIndexTracker.maxIndex!;
        final avgHeight = totalItems > 0 ? (span + pos.viewportDimension) / totalItems : 120.0;
        final lower = math.max(0.0, math.min(pos.viewportDimension * 0.75, span));
        final step = (gap * avgHeight).clamp(lower, span);
        target = (pos.pixels + step).clamp(minExtent, maxExtent);
      } else if (_visibleIndexTracker.hasRange && itemIndex < _visibleIndexTracker.minIndex!) {
        final gap = _visibleIndexTracker.minIndex! - itemIndex;
        final avgHeight = totalItems > 0 ? (span + pos.viewportDimension) / totalItems : 120.0;
        final lower = math.max(0.0, math.min(pos.viewportDimension * 0.75, span));
        final step = (gap * avgHeight).clamp(lower, span);
        target = (pos.pixels - step).clamp(minExtent, maxExtent);
      } else if ((projected - lastEstimate).abs() >= 24) {
        target = projected;
      } else {
        final step = math.min(pos.viewportDimension * 0.75, span);
        final direction = fraction >= 0.5 ? 1.0 : -1.0;
        target = (pos.pixels + direction * step).clamp(minExtent, maxExtent);
      }

      _visibleIndexTracker.reset();
      if ((pos.pixels - target).abs() > 0.5) {
        _scrollController.jumpTo(target);
      }
      _convergeScrollToMatch(
        token: token,
        matchKey: matchKey,
        itemIndex: itemIndex,
        totalItems: totalItems,
        pass: pass + 1,
        lastEstimate: target,
      );
    });
  }

  void _preserveReadingPositionAfterPrepend(double oldPixels, double oldMaxExtent) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final pos = _scrollController.position;
      if (!pos.hasContentDimensions || pos.maxScrollExtent < pos.minScrollExtent) return;
      final delta = pos.maxScrollExtent - oldMaxExtent;
      if (delta > 0.5) {
        final target = (oldPixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
        if ((pos.pixels - target).abs() > 0.5) {
          _programmaticJump = true;
          try {
            _scrollController.jumpTo(target);
          } finally {
            _programmaticJump = false;
          }
        }
      }
      _onScrollChanged();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<(String?, int, String?, List<ChatItem>, int, bool, bool)>(
      chatProvider.select(
        (s) => (
          s.sessionId,
          s.settledItems.length,
          s.settledItems.firstOrNull?.key,
          s.liveTailItems,
          s.pendingMessages.length,
          s.running,
          s.loadingHistory,
        ),
      ),
      (previous, next) {
        final (sessionId, settledCount, firstSettledKey, liveTail, pendingCount, running, loadingHistory) = next;
        final hasLiveTail = liveTail.isNotEmpty;
        final isEmpty = settledCount == 0 && !hasLiveTail && pendingCount == 0;
        final prevSessionId = previous != null ? previous.$1 : _lastSessionId;
        final prevSettledCount = previous != null ? previous.$2 : _lastSettledCount;
        final prevFirstSettledKey = previous != null ? previous.$3 : _lastFirstSettledKey;
        final prevWasEmpty = previous != null
            ? (previous.$2 == 0 && previous.$4.isEmpty && previous.$5 == 0)
            : _lastWasEmpty;
        final prevLoadingHistory = previous != null && previous.$7;
        final sessionChanged = sessionId != prevSessionId;
        final becameNonEmpty = prevWasEmpty && !isEmpty;

        if (!prevLoadingHistory && loadingHistory && _scrollController.hasClients) {
          _preHistoryPixels = _scrollController.position.pixels;
          _preHistoryMaxExtent = _scrollController.position.maxScrollExtent;
        }

        final prependedOlderHistory =
            !sessionChanged &&
            !prevWasEmpty &&
            prevFirstSettledKey != null &&
            firstSettledKey != null &&
            firstSettledKey != prevFirstSettledKey &&
            settledCount > prevSettledCount;

        if (isEmpty || sessionChanged) {
          _autoFollowBottom = true;
          if (_showScrollToBottom.value) {
            _showScrollToBottom.value = false;
          }
        }
        if (sessionChanged || isEmpty || (prevLoadingHistory && !loadingHistory && !prependedOlderHistory)) {
          _preHistoryPixels = null;
          _preHistoryMaxExtent = null;
        }
        final addedPending = pendingCount > _lastPendingCount;
        final countChanged = settledCount != _lastSettledCount || pendingCount != _lastPendingCount;
        _lastSessionId = sessionId;
        _lastWasEmpty = isEmpty;
        _lastSettledCount = settledCount;
        _lastFirstSettledKey = firstSettledKey;
        _lastPendingCount = pendingCount;

        if (prependedOlderHistory) {
          final hasLivePos = _scrollController.hasClients && _scrollController.position.hasContentDimensions;
          final oldPixels = hasLivePos ? _scrollController.position.pixels : (_preHistoryPixels ?? 0.0);
          final oldMaxExtent = hasLivePos
              ? _scrollController.position.maxScrollExtent
              : (_preHistoryMaxExtent ?? 0.0);
          _preHistoryPixels = null;
          _preHistoryMaxExtent = null;
          _preserveReadingPositionAfterPrepend(oldPixels, oldMaxExtent);
        } else if (!isEmpty && (sessionChanged || becameNonEmpty)) {
          _scrollToBottomIfNear(immediate: true, force: true);
        } else if (addedPending) {
          _scrollToBottomIfNear(immediate: false, force: true);
        } else if (countChanged || hasLiveTail || running) {
          _scrollToBottomIfNear(immediate: hasLiveTail || running);
        }
      },
    );

    final isEmpty = ref.watch(
      chatProvider.select(
        (s) => s.settledItems.isEmpty && s.liveTailItems.isEmpty && s.pendingMessages.isEmpty,
      ),
    );

    if (isEmpty) {
      return EmptyChatCanvas(
        onViewLogs: widget.onViewLogs,
        onConnectRemote: widget.onConnectRemote,
        onOpenSettings: widget.onOpenSettings,
      );
    }

    return Stack(
      children: [
        Scrollbar(
          controller: _scrollController,
          interactive: true,
          child: NotificationListener<ScrollNotification>(
            onNotification: _handleScrollNotification,
            child: CustomScrollView(
              controller: _scrollController,
              scrollCacheExtent: const ScrollCacheExtent.pixels(600),
              slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: 12)),
                const _HistoryHeaderSliver(),
                _SettledItemsSliver(
                  maxContentWidth: widget.maxContentWidth,
                  searchMatchKeys: widget.searchMatchKeys,
                  activeSearchMatchKey: widget.activeSearchMatchKey,
                  searchAnchorKeys: _searchAnchorKeys,
                  visibleIndexTracker: _visibleIndexTracker,
                  onEditUserMessage: widget.onEditUserMessage,
                  onRegenerate: widget.onRegenerate,
                  onBranchFromItem: widget.onBranchFromItem,
                ),
                _LiveTailSliver(
                  maxContentWidth: widget.maxContentWidth,
                  searchMatchKeys: widget.searchMatchKeys,
                  activeSearchMatchKey: widget.activeSearchMatchKey,
                  searchAnchorKeys: _searchAnchorKeys,
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 16)),
              ],
            ),
          ),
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

class _HistoryHeaderSliver extends ConsumerWidget {
  const _HistoryHeaderSliver();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (hasMoreHistory, loadingHistory) = ref.watch(
      chatProvider.select((s) => (s.hasMoreHistory, s.loadingHistory)),
    );
    if (!hasMoreHistory) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final c = context.featherColors;
    return SliverToBoxAdapter(
      child: Padding(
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
      ),
    );
  }
}

class _SettledItemsSliver extends ConsumerStatefulWidget {
  const _SettledItemsSliver({
    this.maxContentWidth,
    required this.searchMatchKeys,
    required this.activeSearchMatchKey,
    required this.searchAnchorKeys,
    required this.visibleIndexTracker,
    required this.onEditUserMessage,
    required this.onRegenerate,
    required this.onBranchFromItem,
  });

  final double? maxContentWidth;
  final Set<String> searchMatchKeys;
  final String? activeSearchMatchKey;
  final Map<String, GlobalKey> searchAnchorKeys;
  final _VisibleIndexTracker visibleIndexTracker;
  final ValueChanged<UserChatItem> onEditUserMessage;
  final VoidCallback onRegenerate;
  final ValueChanged<ChatItem> onBranchFromItem;

  @override
  ConsumerState<_SettledItemsSliver> createState() => _SettledItemsSliverState();
}

class _SettledItemsSliverState extends ConsumerState<_SettledItemsSliver> {
  List<ChatItem>? _memoizedItems;
  Map<String, int> _indexByKey = const <String, int>{};
  String? _lastAssistantKey;

  void _syncIndexCache(List<ChatItem> items) {
    if (identical(_memoizedItems, items)) return;
    _memoizedItems = items;
    final map = <String, int>{};
    String? lastAssistant;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      map[item.key] = i;
      if (item is AssistantChatItem) {
        lastAssistant = item.key;
      }
    }
    _indexByKey = map;
    _lastAssistantKey = lastAssistant;
  }

  @override
  Widget build(BuildContext context) {
    final settledItems = ref.watch(chatProvider.select((s) => s.settledItems));
    _syncIndexCache(settledItems);

    final indexByKey = _indexByKey;
    final lastAssistantKey = _lastAssistantKey;

    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          widget.visibleIndexTracker.record(index);
          final item = settledItems[index];
          final keyStr = item.key;
          final isMatch = widget.searchMatchKeys.contains(keyStr);
          final isActiveMatch = widget.activeSearchMatchKey == keyStr;
          final anchorKey = widget.searchAnchorKeys[keyStr];
          final itemView = ChatItemView(
            key: ValueKey<String>('item-view:$keyStr'),
            item: item,
            maxContentWidth: widget.maxContentWidth,
            isLastAssistant: keyStr == lastAssistantKey,
            isSearchMatch: isMatch,
            isActiveSearchMatch: isActiveMatch,
            onEditUserMessage: widget.onEditUserMessage,
            onRegenerate: widget.onRegenerate,
            onBranchFromItem: widget.onBranchFromItem,
          );

          // Keep wrapper tree shape invariant so toggling search/jump anchors
          // never unmounts or remounts FeatherMarkdownView/ToolCard/ThinkingBlock.
          return RepaintBoundary(
            key: ValueKey<String>(keyStr),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(key: anchorKey, height: 0),
                itemView,
              ],
            ),
          );
        },
        childCount: settledItems.length,
        addAutomaticKeepAlives: false,
        addRepaintBoundaries: false,
        findChildIndexCallback: (Key key) {
          if (key is ValueKey<String>) {
            return indexByKey[key.value];
          }
          return null;
        },
      ),
    );
  }
}

class _LiveTailSliver extends ConsumerWidget {
  const _LiveTailSliver({
    this.maxContentWidth,
    required this.searchMatchKeys,
    required this.activeSearchMatchKey,
    required this.searchAnchorKeys,
  });

  final double? maxContentWidth;
  final Set<String> searchMatchKeys;
  final String? activeSearchMatchKey;
  final Map<String, GlobalKey> searchAnchorKeys;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (liveTailItems, pendingMessages) = ref.watch(
      chatProvider.select((s) => (s.liveTailItems, s.pendingMessages)),
    );

    if (liveTailItems.isEmpty && pendingMessages.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    String? lastLiveAssistantKey;
    for (var i = liveTailItems.length - 1; i >= 0; i--) {
      final item = liveTailItems[i];
      if (item is AssistantChatItem) {
        lastLiveAssistantKey = item.key;
        break;
      }
    }

    return SliverToBoxAdapter(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final liveItem in liveTailItems)
            RepaintBoundary(
              key: ValueKey<String>(liveItem.key),
              child: _wrapLiveWithAnchor(
                liveItem,
                isLastAssistant: liveItem is AssistantChatItem && liveItem.key == lastLiveAssistantKey,
              ),
            ),
          for (final msg in pendingMessages)
            RepaintBoundary(
              key: ValueKey<String>('pending-${msg.requestId}'),
              child: PendingUserMessageBubble(
                message: msg,
                maxContentWidth: maxContentWidth,
              ),
            ),
        ],
      ),
    );
  }

  Widget _wrapLiveWithAnchor(ChatItem liveItem, {required bool isLastAssistant}) {
    final keyStr = liveItem.key;
    final isMatch = searchMatchKeys.contains(keyStr);
    final isActiveMatch = activeSearchMatchKey == keyStr;
    final anchorKey = searchAnchorKeys[keyStr];
    final view = ChatItemView(
      key: ValueKey<String>('item-view:$keyStr'),
      item: liveItem,
      maxContentWidth: maxContentWidth,
      isLastAssistant: isLastAssistant,
      running: true,
      isSearchMatch: isMatch,
      isActiveSearchMatch: isActiveMatch,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(key: anchorKey, height: 0),
        view,
      ],
    );
  }
}
