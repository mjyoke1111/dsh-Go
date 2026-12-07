import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/runtime_contract.dart';
import 'runtime/runtime_bridge.dart';
import 'runtime/runtime_controller.dart';
import 'state/shared_prefs_provider.dart';
import 'theme/feather_theme.dart';

/// Pre-warms the monospace font metrics & glyph shaping right after first frame
/// so the very first rendered code block displays with zero rasterization hitch.
void _prewarmMonospaceFont() {
  final painter = TextPainter(
    text: TextSpan(
      text: '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ(){}[]<>:=+-*/',
      style: FeatherStyle.mono(fontSize: 12.5),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.dispose();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Keep decoded image cache bounded for low-RAM mobile devices.
  PaintingBinding.instance.imageCache.maximumSize = 40;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 24 << 20;

  final results = await Future.wait<Object?>([
    SharedPreferences.getInstance(),
    MethodChannelRuntimeBridge()
        .getStatus()
        .timeout(const Duration(seconds: 2))
        .then<RuntimeStatus?>(
          (status) => status,
          onError: (Object _) => null,
        ),
  ]);
  final prefs = results[0]! as SharedPreferences;
  final initialStatus = results[1] as RuntimeStatus?;

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        initialRuntimeStatusProvider.overrideWithValue(initialStatus),
      ],
      child: const FeatherApp(),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
    _prewarmMonospaceFont();
  });
}
