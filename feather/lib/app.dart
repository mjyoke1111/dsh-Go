import 'dart:async';
import 'dart:ui' show AppExitResponse, PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/feather_platform.dart';
import 'runtime/desktop_runtime_bridge.dart';
import 'runtime/engine_hibernate.dart';
import 'runtime/runtime_bridge.dart';
import 'state/chat_state.dart';
import 'state/connection_state.dart';
import 'state/drafts_state.dart';
import 'state/sessions_state.dart';
import 'state/settings_state.dart';
import 'theme/feather_theme.dart';
import 'ui/chat/chat_page.dart';
import 'ui/chat/markdown_view.dart';

/// Scroll behavior enabling drag scrolling across mouse, trackpad, touch, and stylus.
class FeatherScrollBehavior extends MaterialScrollBehavior {
  const FeatherScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const <PointerDeviceKind>{
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.unknown,
  };
}

/// Root widget for DSH Feather.
///
/// Observes app lifecycle & memory pressure to coordinate local engine
/// auto-hibernation, desktop child-process teardown, connection recovery,
/// draft flushing, and cache hygiene across mobile and desktop platforms.
class FeatherApp extends ConsumerStatefulWidget {
  const FeatherApp({super.key});

  @override
  ConsumerState<FeatherApp> createState() => _FeatherAppState();
}

class _FeatherAppState extends ConsumerState<FeatherApp> with WidgetsBindingObserver {
  AppLifecycleListener? _lifecycleListener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: _onExitRequested,
    );
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<AppExitResponse> _onExitRequested() async {
    final platform = ref.read(featherPlatformProvider);
    if (platform.supportsDesktopLocalEngine) {
      await _stopDesktopRuntimeIfOwned();
    }
    return AppExitResponse.exit;
  }

  Future<void> _stopDesktopRuntimeIfOwned() async {
    try {
      final bridge = ref.read(runtimeBridgeProvider);
      if (bridge is DesktopProcessRuntimeBridge) {
        await bridge.stop();
      }
    } on Object {
      // Ignore teardown failures during application exit.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final platform = ref.read(featherPlatformProvider);
    ref.read(engineHibernatedProvider.notifier).onAppLifecycleChanged(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(connectionProvider.notifier).onAppResumed());
    } else if (state == AppLifecycleState.paused) {
      ref.read(connectionProvider.notifier).onAppPaused();
      unawaited(ref.read(draftsProvider.notifier).flushNow());
      unawaited(ref.read(chatProvider.notifier).flushCacheNow());
      unawaited(ref.read(sessionsProvider.notifier).flushCacheNow());
      if (!platform.isDesktop) {
        PaintingBinding.instance.imageCache.clear();
      }
    } else if (state == AppLifecycleState.hidden) {
      ref.read(connectionProvider.notifier).onAppPaused();
      if (!platform.isDesktop) {
        PaintingBinding.instance.imageCache.clear();
      }
    } else if (state == AppLifecycleState.detached) {
      ref.read(connectionProvider.notifier).onAppPaused();
      if (platform.supportsDesktopLocalEngine) {
        unawaited(_stopDesktopRuntimeIfOwned());
      } else {
        PaintingBinding.instance.imageCache.clear();
      }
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
      scrollBehavior: const FeatherScrollBehavior(),
      debugShowCheckedModeBanner: false,
      home: const ChatPage(),
    );
  }
}
