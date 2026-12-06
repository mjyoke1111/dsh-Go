import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'runtime/engine_hibernate.dart';
import 'state/settings_state.dart';
import 'theme/feather_theme.dart';
import 'ui/chat/chat_page.dart';

/// Root widget for DSH Feather.
///
/// Observes app lifecycle & memory pressure to coordinate local engine
/// auto-hibernation and keep image cache memory lean on mobile devices.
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
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      PaintingBinding.instance.imageCache.clear();
    }
  }

  @override
  void didHaveMemoryPressure() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(settingsProvider.select((s) => s.themeMode));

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
