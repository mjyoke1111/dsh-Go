import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../runtime/runtime_controller.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';
import 'settings_sections.dart';

/// Single unified Settings page for DSH Feather composed of 5 independently
/// reactive sections: API Keys & Providers, Local Engine, Hosts & SSH,
/// Appearance, and About.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(settingsProvider.notifier).refreshProviders());
      unawaited(ref.read(runtimeStatusProvider.notifier).refresh());
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;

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
        children: const [
          ApiKeysAndProvidersSection(),
          SizedBox(height: 24),
          LocalEngineSection(),
          SizedBox(height: 24),
          HostsAndSshSection(),
          SizedBox(height: 24),
          AppearanceSection(),
          SizedBox(height: 24),
          AboutSection(),
        ],
      ),
    );
  }
}
