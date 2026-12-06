import 'dart:convert';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/runtime/engine_hibernate.dart';
import 'package:dsh_app/runtime/runtime_bridge.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/appearance_state.dart';
import 'package:dsh_app/state/feather_ui_flags.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/common/status_dot.dart';
import 'package:dsh_app/ui/companion/companion_drawer_row.dart';
import 'package:dsh_app/ui/engine/engine_status.dart';
import 'package:dsh_app/ui/features/feature_catalog.dart';
import 'package:dsh_app/ui/forum/forum_link_host.dart';
import 'package:dsh_app/ui/modes/mode_switch.dart';
import 'package:dsh_app/ui/pets/pet_settings_page.dart';
import 'package:dsh_app/ui/settings/settings_screen.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/shell/sessions_drawer.dart';
import 'package:dsh_app/ui/tavern/tavern_intake.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/ui/web/mode_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart' show ChatHarness, mockClipboard, pumpFrames, testApp, usePhoneView;
import '../phone/support.dart' show FixedActiveHost, FixedHosts;
import '../shell/golden_harness.dart' show FakeRuntime, FakeSettings, goldenApp, runningStatus, usePhoneSurface;

class _HibernatedNotifier extends LocalEngineHibernatedNotifier {
  _HibernatedNotifier(this.initial);

  final bool initial;

  @override
  bool build() => initial;
}

class _WakeTrackingRuntime extends FakeRuntime {
  _WakeTrackingRuntime(super.initial);

  int startCalls = 0;

  @override
  Future<void> start() async {
    startCalls++;
    state = state.copyWith(status: const RuntimeStatus(phase: RuntimePhase.starting));
  }
}

Future<void> _waitAppearanceLoaded(ProviderContainer container) async {
  container.read(appearanceProvider);
  for (var i = 0; i < 20 && !container.read(appearanceProvider).loaded; i++) {
    await pumpEventQueue();
    await container.pump();
  }
  expect(container.read(appearanceProvider).loaded, isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('ThemePack.featherDesktop', () {
    test('round-trips cleanly through JSON and is registered in builtIns', () {
      const pack = ThemePack.featherDesktop;
      expect(pack.id, 'feather-desktop');
      expect(pack.displayName('en'), 'DSH Feather');
      expect(pack.displayName('zh'), '轻羽桌面');
      expect(ThemePack.builtInById('feather-desktop'), pack);

      final roundTripped = ThemePack.parse(jsonDecode(jsonEncode(pack.toJson())) as Map<String, Object?>);
      expect(roundTripped, pack);
    });

    test('produces zero blur, zero glow, zero shadow, zero rim, and flat surfaces in light and dark', () {
      const pack = ThemePack.featherDesktop;
      final accent = AppAccent.fromThemePack(pack);

      for (final dark in [false, true]) {
        final theme = dark
            ? buildDarkTheme(accent: accent, themePack: pack)
            : buildLightTheme(accent: accent, themePack: pack);
        final scheme = theme.colorScheme;
        final surfaces = theme.extension<DshSurfaces>()!;
        final style = theme.extension<DshThemeStyle>()!;

        expect(style.pack, pack);
        expect(surfaces.glowPrimary, Colors.transparent);
        expect(surfaces.glowSecondary, Colors.transparent);

        for (final tier in GlassTier.values) {
          final glass = surfaces.glass(tier);
          expect(glass.blurs, isFalse, reason: '${dark ? 'dark' : 'light'} $tier must not blur');
          expect(glass.blurSigma, 0.0);
          expect(glass.rim, Colors.transparent);
          expect(glass.shadows, isEmpty);
          expect(glass.hairlineWidth, 1.0);
        }

        if (!dark) {
          expect(scheme.surface, const Color(0xFFFFFFFF));
          expect(scheme.surfaceContainerLowest, const Color(0xFFFFFFFF));
          expect(scheme.surfaceContainerLow, const Color(0xFFF8FAFC));
          expect(scheme.surfaceContainer, isNot(DshPalette.mistContainer));
          expect(scheme.surfaceContainerHigh, isNot(DshPalette.mistHigh));
          expect(scheme.surfaceContainerHighest, isNot(DshPalette.mistHighest));
          expect(surfaces.backdropTop, const Color(0xFFFFFFFF));
          expect(surfaces.backdropBottom, const Color(0xFFF8FAFC));
        } else {
          expect(scheme.surface, const Color(0xFF111317));
          expect(scheme.surfaceContainerLow, const Color(0xFF16191F));
          expect(scheme.surfaceContainer, const Color(0xFF181C23));
          expect(scheme.surfaceContainerHigh, isNot(DshPalette.nightHigh));
          expect(scheme.surfaceContainerHighest, isNot(DshPalette.nightHighest));
          expect(surfaces.backdropTop, const Color(0xFF111317));
          expect(surfaces.backdropBottom, const Color(0xFF16191F));
        }

        // Every derived surface container stays neutral (not Mist Blue tinted).
        for (final container in [
          scheme.surface,
          scheme.surfaceContainerLowest,
          scheme.surfaceContainerLow,
          scheme.surfaceContainer,
          scheme.surfaceContainerHigh,
          scheme.surfaceContainerHighest,
        ]) {
          expect(Oklch.fromColor(container).c, lessThan(0.025), reason: '${dark ? 'dark' : 'light'} $container');
        }
      }
    });

    test('meets WCAG AA contrast on every text, accent, bubble, and code surface in light and dark', () {
      const pack = ThemePack.featherDesktop;
      final accent = AppAccent.fromThemePack(pack);

      for (final dark in [false, true]) {
        final mode = dark ? 'dark' : 'light';
        final theme = dark
            ? buildDarkTheme(accent: accent, themePack: pack)
            : buildLightTheme(accent: accent, themePack: pack);
        final scheme = theme.colorScheme;
        final surfaces = theme.extension<DshSurfaces>()!;
        final colors = theme.extension<DshColors>()!;
        final style = theme.extension<DshThemeStyle>()!;

        final grounds = [
          surfaces.backdropTop,
          surfaces.backdropBottom,
          scheme.surface,
          surfaces.card.fill,
          surfaces.sheet.fill,
          scheme.surfaceContainerHigh,
          scheme.surfaceContainerHighest,
        ];

        for (final ground in grounds) {
          expect(contrastRatio(scheme.onSurface, ground), greaterThanOrEqualTo(7.0), reason: '$mode onSurface/$ground');
          expect(
            contrastRatio(scheme.onSurfaceVariant, ground),
            greaterThanOrEqualTo(4.5),
            reason: '$mode onSurfaceVariant/$ground',
          );
          expect(contrastRatio(scheme.primary, ground), greaterThanOrEqualTo(3.0), reason: '$mode primary/$ground');
        }

        for (final ground in [
          surfaces.backdropTop,
          surfaces.backdropBottom,
          scheme.surface,
          surfaces.card.fill,
          surfaces.sheet.fill,
        ]) {
          expect(
            contrastRatio(colors.textTertiary, ground),
            greaterThanOrEqualTo(4.5),
            reason: '$mode textTertiary/$ground',
          );
        }

        expect(contrastRatio(scheme.onPrimary, scheme.primary), greaterThanOrEqualTo(4.5), reason: '$mode onPrimary');
        expect(
          contrastRatio(scheme.onPrimaryContainer, scheme.primaryContainer),
          greaterThanOrEqualTo(7.0),
          reason: '$mode onPrimaryContainer',
        );
        expect(
          contrastRatio(surfaces.onUserBubble, surfaces.userBubble),
          greaterThanOrEqualTo(7.0),
          reason: '$mode userBubble',
        );
        expect(contrastRatio(colors.codeWellFg, colors.codeWellBg), greaterThanOrEqualTo(10.0), reason: '$mode code');
        expect(contrastRatio(style.onSendButton!, style.sendButton!), greaterThanOrEqualTo(4.5), reason: '$mode send');
      }
    });
  });

  group('AppearanceSettings.featherDesktopDefault', () {
    late bool previousDefault;

    setUp(() {
      previousDefault = AppearanceSettings.featherDesktopDefault;
      SharedPreferences.setMockInitialValues({});
    });

    tearDown(() {
      AppearanceSettings.featherDesktopDefault = previousDefault;
    });

    test('defaults to feather-desktop when flag is true and no prefs are saved', () async {
      AppearanceSettings.featherDesktopDefault = true;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(appearanceProvider).themePackId, ThemePack.featherDesktop.id);
      await _waitAppearanceLoaded(container);
      expect(container.read(appearanceProvider).themePackId, ThemePack.featherDesktop.id);
      expect(container.read(activeThemePackProvider), ThemePack.featherDesktop);
    });

    test('respects explicit preset, explicit theme pack, and explicit Mist Glass reset across reloads', () async {
      AppearanceSettings.featherDesktopDefault = true;

      // Explicit preset selection overrides featherDesktopDefault on reload.
      final c1 = ProviderContainer();
      await c1.read(appearanceProvider.notifier).selectPreset('amber');
      expect(c1.read(activeThemePackProvider), isNull);
      expect(c1.read(accentProvider), AppAccent.amber);
      c1.dispose();

      final c2 = ProviderContainer();
      await _waitAppearanceLoaded(c2);
      expect(c2.read(appearanceProvider).themePackId, isNull);
      expect(c2.read(accentProvider), AppAccent.amber);

      // Explicit theme pack selection persists across reload.
      await c2.read(appearanceProvider.notifier).selectThemePack(ThemePack.paper.id);
      c2.dispose();

      final c3 = ProviderContainer();
      await _waitAppearanceLoaded(c3);
      expect(c3.read(activeThemePackProvider), ThemePack.paper);
      c3.dispose();

      // Explicit return to Mist Glass (selectThemePack(null)) from a fresh install persists.
      SharedPreferences.setMockInitialValues({});
      final c4 = ProviderContainer();
      await c4.read(appearanceProvider.notifier).selectThemePack(null);
      expect(c4.read(appearanceProvider).themePackId, isNull);
      c4.dispose();

      final c5 = ProviderContainer();
      await _waitAppearanceLoaded(c5);
      expect(c5.read(appearanceProvider).themePackId, isNull);
      expect(c5.read(activeThemePackProvider), isNull);
      c5.dispose();
    });

    test('keeps Mist Glass default when flag is false', () async {
      AppearanceSettings.featherDesktopDefault = false;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(appearanceProvider).themePackId, isNull);
      await _waitAppearanceLoaded(container);
      expect(container.read(appearanceProvider).themePackId, isNull);
      expect(container.read(activeThemePackProvider), isNull);
    });
  });

  group('EngineStatusView hibernated status', () {
    tearDown(() => AppLocale.use(AppLocale.zhCN));

    test('returns calm Hibernated status distinct from Stopped in zh and en', () {
      const installed = LocalRuntimeState(loaded: true, status: RuntimeStatus(phase: RuntimePhase.installed));

      AppLocale.use(AppLocale.zhCN);
      final stoppedZh = EngineStatusView.of(installed);
      final hibernatedZh = EngineStatusView.of(installed, hibernated: true);
      expect(hibernatedZh.tone, StatusTone.idle);
      expect(hibernatedZh.label, '休眠中');
      expect(hibernatedZh.label, isNot(stoppedZh.label));

      AppLocale.use(AppLocale.en);
      final stoppedEn = EngineStatusView.of(installed);
      final hibernatedEn = EngineStatusView.of(installed, hibernated: true);
      expect(hibernatedEn.tone, StatusTone.idle);
      expect(hibernatedEn.label, 'Hibernated');
      expect(hibernatedEn.label, isNot(stoppedEn.label));

      // Running or safe-mode states are not masked by hibernated: true.
      const running = LocalRuntimeState(loaded: true, status: RuntimeStatus(phase: RuntimePhase.running));
      expect(EngineStatusView.of(running, hibernated: true).tone, StatusTone.ok);
    });

    testWidgets('ChatHeader shows Hibernated status pill and tapping it wakes the local engine', (tester) async {
      SharedPreferences.setMockInitialValues({});
      usePhoneView(tester);
      mockClipboard(tester);
      final runtime = _WakeTrackingRuntime(
        const LocalRuntimeState(loaded: true, status: RuntimeStatus(phase: RuntimePhase.installed)),
      );
      final harness = ChatHarness(
        connected: false,
        runtime: () => runtime,
        extra: [
          activeHostProvider.overrideWith(() => FixedActiveHost(HostRef.local)),
          hostsProvider.overrideWith(FixedHosts.new),
          localEngineHibernatedProvider.overrideWith(() => _HibernatedNotifier(true)),
        ],
      );
      await tester.pumpWidget(testApp(const ChatScreen(), overrides: harness.overrides));
      await pumpFrames(tester, 4);

      expect(find.text('休眠中'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-title-pill')));
      await pumpFrames(tester, 2);
      expect(runtime.startCalls, 1);
    });
  });

  group('FeatherUiFlags.minimalShell', () {
    late bool previousMinimal;

    setUp(() {
      previousMinimal = FeatherUiFlags.minimalShell;
      SharedPreferences.setMockInitialValues({});
    });

    tearDown(() {
      FeatherUiFlags.minimalShell = previousMinimal;
    });

    testWidgets('hides CompanionDrawerRow, ModeKey, TavernIntakeHost, and ForumLinkHost when minimalShell is true', (
      tester,
    ) async {
      FeatherUiFlags.minimalShell = true;
      usePhoneSurface(tester);
      await tester.pumpWidget(
        goldenApp(
          brightness: Brightness.light,
          home: HomeShell(chatBuilder: (_) => const SizedBox.expand(), initiallyOpen: true),
          overrides: [
            activeHostProvider.overrideWith(() => FixedActiveHost(HostRef.local)),
            hostsProvider.overrideWith(FixedHosts.new),
            localRuntimeProvider.overrideWith(
              () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
            ),
            settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(CompanionDrawerRow), findsNothing);
      expect(find.byType(ModeKey), findsNothing);
      expect(find.byType(TavernIntakeHost), findsNothing);
      expect(find.byType(ForumLinkHost), findsNothing);
      expect(find.byType(WebModeKey), findsOneWidget);
      expect(find.byType(NewChatButton), findsOneWidget);
      expect(find.byType(IdentityBar), findsOneWidget);
    });

    testWidgets('hides PetEntryTile in SettingsScreen when minimalShell is true', (tester) async {
      FeatherUiFlags.minimalShell = true;
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(390 * 2, 2600 * 2);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        goldenApp(
          brightness: Brightness.light,
          home: const SettingsScreen(),
          overrides: [
            activeHostProvider.overrideWith(() => FixedActiveHost(HostRef.local)),
            hostsProvider.overrideWith(FixedHosts.new),
            localRuntimeProvider.overrideWith(
              () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
            ),
            settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PetEntryTile), findsNothing);
    });

    test('featureSectionsProvider omits forum only when minimalShell is true', () {
      FeatherUiFlags.minimalShell = false;
      final normal = ProviderContainer();
      addTearDown(normal.dispose);
      final normalIds = normal.read(featureSectionsProvider).expand((s) => s.items).map((i) => i.id).toSet();
      expect(normalIds, contains('forum'));

      FeatherUiFlags.minimalShell = true;
      final minimal = ProviderContainer();
      addTearDown(minimal.dispose);
      final minimalIds = minimal.read(featureSectionsProvider).expand((s) => s.items).map((i) => i.id).toSet();
      expect(minimalIds, isNot(contains('forum')));
    });
  });
}
