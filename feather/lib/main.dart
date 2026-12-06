import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/runtime_contract.dart';
import 'runtime/runtime_bridge.dart';
import 'runtime/runtime_controller.dart';
import 'state/shared_prefs_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Keep decoded image cache bounded for low-RAM mobile devices.
  PaintingBinding.instance.imageCache.maximumSize = 40;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 24 << 20;

  final results = await Future.wait<Object?>([
    SharedPreferences.getInstance(),
    MethodChannelRuntimeBridge().getStatus().then<RuntimeStatus?>(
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
}
