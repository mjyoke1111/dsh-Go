import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../runtime/runtime_controller.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';
import 'settings_sections.dart';

/// Unified Settings page composed of independently reactive sections.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  @override
  void initState() {
    super.initState();
    Future<void>.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(settingsProvider.notifier).refreshProviders());
      if (ref.read(featherPlatformProvider).supportsLocalRuntime) {
        unawaited(ref.read(runtimeStatusProvider.notifier).refresh());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final platform = ref.watch(featherPlatformProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(color: c.border, height: 1),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const ApiKeysAndProvidersSection(),
                  const SizedBox(height: 24),
                  if (platform.supportsLocalRuntime) ...const [
                    LocalEngineSection(),
                    SizedBox(height: 24),
                  ],
                  const HostsAndSshSection(),
                  const SizedBox(height: 24),
                  const AppearanceSection(),
                  const SizedBox(height: 24),
                  const AboutSection(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
