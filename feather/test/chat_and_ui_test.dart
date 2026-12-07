import 'dart:async';

import 'package:dsh_feather/app.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/settings_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/update_checker.dart' show kFeatherAppVersion;
import 'package:dsh_feather/ui/chat/chat_page.dart';
import 'package:dsh_feather/ui/settings/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeRuntimeBridge implements FeatherRuntimeBridge {
  FakeRuntimeBridge({
    RuntimeStatus? initialStatus,
    this.logs = const [],
  }) : _currentStatus = initialStatus ?? RuntimeStatus.initial();

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _currentStatus;
  final List<String> logs;

  int installAndStartCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  int uninstallCalls = 0;
  bool? lastTurnRunning;

  void emit(RuntimeStatus status) {
    _currentStatus = status;
    if (!_controller.isClosed) {
      _controller.add(status);
    }
  }

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => _currentStatus;

  @override
  Future<RuntimeStatus> installAndStart() async {
    installAndStartCalls++;
    return _currentStatus;
  }

  @override
  Future<RuntimeStatus> start() async {
    startCalls++;
    return _currentStatus;
  }

  @override
  Future<RuntimeStatus> stop() async {
    stopCalls++;
    return _currentStatus;
  }

  @override
  Future<void> setTurnRunning(bool running) async {
    lastTurnRunning = running;
  }

  @override
  Future<List<String>> getLogs() async => logs;

  @override
  Future<RuntimeStatus> uninstall() async {
    uninstallCalls++;
    _currentStatus = RuntimeStatus.initial();
    return _currentStatus;
  }
}

Future<({SharedPreferences prefs, FakeRuntimeBridge bridge})> _pumpFeatherApp(
  WidgetTester tester,
) async {
  SharedPreferences.setMockInitialValues(const {});
  final prefs = await SharedPreferences.getInstance();
  final bridge = FakeRuntimeBridge();
  addTearDown(bridge.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        runtimeBridgeProvider.overrideWithValue(bridge),
      ],
      child: const FeatherApp(),
    ),
  );
  await tester.pumpAndSettle();

  return (prefs: prefs, bridge: bridge);
}

void main() {
  group('FeatherApp & ChatPage UI', () {
    testWidgets('renders empty state with local engine install card when notInstalled', (tester) async {
      final env = await _pumpFeatherApp(tester);

      expect(find.byType(ChatPage), findsOneWidget);
      expect(find.text("Hi, I'm DSH Feather."), findsOneWidget);
      expect(find.text('Inspired by DeepSeek Harness'), findsOneWidget);
      expect(find.text('Install Local Engine (~163 MB)'), findsOneWidget);
      expect(find.text('Connect Remote / SSH Host'), findsOneWidget);
      expect(find.text('Local · Not installed'), findsOneWidget);

      await tester.tap(find.text('Install Local Engine (~163 MB)'));
      await tester.pump();
      expect(env.bridge.installAndStartCalls, 1);
    });

    testWidgets('shows live download progress bar and detail text when runtime emits downloading', (tester) async {
      final env = await _pumpFeatherApp(tester);

      expect(find.byType(LinearProgressIndicator), findsNothing);

      env.bridge.emit(
        const RuntimeStatus(
          phase: RuntimePhase.downloading,
          progress: 0.42,
          detail: 'Downloading 62 / 163 MB',
        ),
      );
      await tester.pump();
      await tester.pump();

      final progressFinder = find.byType(LinearProgressIndicator);
      expect(progressFinder, findsOneWidget);
      final indicator = tester.widget<LinearProgressIndicator>(progressFinder);
      expect(indicator.value, closeTo(0.42, 0.0001));

      expect(find.text('Downloading 62 / 163 MB'), findsOneWidget);
      expect(find.text('Installing...'), findsOneWidget);
      expect(find.text('Local · Downloading...'), findsOneWidget);

      final installButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Installing...'),
      );
      expect(installButton.onPressed, isNull);
    });
  });

  group('SettingsPage UI', () {
    testWidgets('renders all 5 sections, switches Appearance themeMode, and shows AGPL-3.0 + attribution', (
      tester,
    ) async {
      final env = await _pumpFeatherApp(tester);

      // Navigate to Settings through the sessions drawer.
      await tester.tap(find.byTooltip('Chats'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();

      expect(find.byType(SettingsPage), findsOneWidget);

      final settingsScrollable = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byWidgetPredicate(
          (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
        ),
      );

      // Section 1 & 2 visible at the top.
      expect(find.text('API Keys & Providers'), findsOneWidget);
      expect(find.text('Local Engine'), findsOneWidget);

      // Section 3: Hosts & SSH.
      await tester.scrollUntilVisible(
        find.text('Hosts & SSH'),
        150,
        scrollable: settingsScrollable,
      );
      expect(find.text('Hosts & SSH'), findsOneWidget);

      // Section 4: Appearance + interactive themeMode switch.
      await tester.scrollUntilVisible(
        find.text('Dark'),
        150,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(find.text('Dark'));
      await tester.pumpAndSettle();

      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('System'), findsOneWidget);
      expect(find.text('Light'), findsOneWidget);
      expect(find.text('Dark'), findsOneWidget);

      final container = ProviderScope.containerOf(tester.element(find.byType(SettingsPage)));
      expect(container.read(settingsProvider).themeMode, ThemeMode.system);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.system);

      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).themeMode, ThemeMode.dark);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.dark);
      expect(env.prefs.getString('feather.theme_mode.v1'), 'dark');

      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).themeMode, ThemeMode.light);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.light);
      expect(env.prefs.getString('feather.theme_mode.v1'), 'light');

      // Section 5: About + license & upstream attribution.
      await tester.scrollUntilVisible(
        find.text('github.com/deepseek-ai/deepseek-harness'),
        150,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(find.text('github.com/deepseek-ai/deepseek-harness'));
      await tester.pumpAndSettle();

      expect(find.text('About'), findsOneWidget);
      expect(find.text('DSH Feather v$kFeatherAppVersion'), findsOneWidget);
      expect(find.text('Check for Updates'), findsOneWidget);
      expect(find.text('AGPL-3.0'), findsOneWidget);
      expect(find.text('github.com/mjyoke1111/dsh-Go'), findsOneWidget);
      expect(find.textContaining('ccch1mneyyy/dsh-Go'), findsOneWidget);
      expect(find.textContaining('deepseek-ai/deepseek-harness'), findsOneWidget);
    });
  });

  group('computeChatCoalesceDelay', () {
    test('scales streaming coalesce delay for 120Hz cadence by transcript length', () {
      expect(computeChatCoalesceDelay(0), const Duration(milliseconds: 16));
      expect(computeChatCoalesceDelay(39), const Duration(milliseconds: 16));
      expect(computeChatCoalesceDelay(40), const Duration(milliseconds: 32));
      expect(computeChatCoalesceDelay(199), const Duration(milliseconds: 32));
      expect(computeChatCoalesceDelay(200), const Duration(milliseconds: 120));
      expect(computeChatCoalesceDelay(500), const Duration(milliseconds: 120));
    });
  });
}
