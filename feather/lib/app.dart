import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'runtime/engine_hibernate.dart';
import 'state/chat_state.dart';
import 'state/connection_state.dart';
import 'state/drafts_state.dart';
import 'state/sessions_state.dart';
import 'state/settings_state.dart';
import 'theme/feather_theme.dart';
import 'ui/chat/chat_page.dart';
import 'ui/chat/markdown_view.dart';

/// Root widget for DSH Feather.
///
/// Observes app lifecycle & memory pressure to coordinate local engine
/// auto-hibernation, connection recovery, draft flushing, and cache hygiene
/// on mobile devices.
class FeatherApp extends ConsumerStatefulWidget {
  const FeatherApp({super.key});

  @override
  ConsumerState<FeatherApp> createState() => _FeatherAppState();
}

class _FeatherAppState extends ConsumerState<FeatherApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref.read(engineHibernatedProvider.notifier).onAppLifecycleChanged(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(connectionProvider.notifier).onAppResumed());
    } else if (state == AppLifecycleState.paused) {
      ref.read(connectionProvider.notifier).onAppPaused();
      unawaited(ref.read(draftsProvider.notifier).flushNow());
      unawaited(ref.read(chatProvider.notifier).flushCacheNow());
      unawaited(ref.read(sessionsProvider.notifier).flushCacheNow());
      PaintingBinding.instance.imageCache.clear();
      FeatherSyntaxCache.clear();
    } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.detached) {
      ref.read(connectionProvider.notifier).onAppPaused();
      PaintingBinding.instance.imageCache.clear();
    }
  }

  @override
  void didHaveMemoryPressure() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    FeatherSyntaxCache.clear();
    ref.read(chatProvider.notifier).clearMemoryCache();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'DSH Feather',
      theme: FeatherTheme.lightTheme,
      darkTheme: FeatherTheme.darkTheme,
      themeMode: themeMode,
      debugShowCheckedModeBanner: false,
      home: const ChatPage(),
    );
  }
}
