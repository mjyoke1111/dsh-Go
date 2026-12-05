import 'package:dsh_app/feel/feel.dart';
import 'package:dsh_app/performance/performance_state.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

void main() {
  group('DSH Feather performance defaults', () {
    late bool previousFeather;

    setUp(() {
      previousFeather = PerformanceDefaults.featherDefaults;
      PerformanceDefaults.featherDefaults = true;
    });

    tearDown(() {
      PerformanceDefaults.featherDefaults = previousFeather;
    });

    for (final tier in DeviceTier.values) {
      test('${tier.name} defaults to zero-blur, no fluid motion, and pets off', () {
        final policy = PerformanceDefaults.resolve(snapshot(tier), const PerformancePrefs());
        expect(policy.blur, isFalse);
        expect(policy.fluidMotion, isFalse);
        expect(policy.petEnabled, isFalse);
        expect(policy.autoStartLocal, tier != DeviceTier.low);
        expect(policy.lightweight, tier == DeviceTier.low);
        expect(policy.reduceMotion, tier == DeviceTier.low);
        expect(policy.recommendRemote, tier == DeviceTier.low);
      });
    }

    test('explicit blur preference overrides the zero-blur feather default', () {
      for (final tier in DeviceTier.values) {
        final policy = PerformanceDefaults.resolve(snapshot(tier), const PerformancePrefs(blur: true));
        expect(policy.blur, isTrue, reason: tier.name);
        expect(policy.fluidMotion, isFalse, reason: tier.name);
        expect(policy.petEnabled, isFalse, reason: tier.name);
      }
    });

    test('explicit full mode re-enables blur, fluid motion, and pets', () {
      for (final tier in DeviceTier.values) {
        final policy = PerformanceDefaults.resolve(
          snapshot(tier),
          const PerformancePrefs(mode: PerformanceMode.full),
        );
        expect(policy.lightweight, isFalse, reason: tier.name);
        expect(policy.blur, isTrue, reason: tier.name);
        expect(policy.reduceMotion, isFalse, reason: tier.name);
        expect(policy.fluidMotion, isTrue, reason: tier.name);
        expect(policy.petEnabled, isTrue, reason: tier.name);
        expect(policy.autoStartLocal, isTrue, reason: tier.name);
      }
    });

    test('thermal throttling forces lightweight and disables autoStartLocal while respecting explicit blur', () {
      final autoPolicy = PerformanceDefaults.resolve(
        snapshot(DeviceTier.high, hot: true),
        const PerformancePrefs(blur: true),
      );
      expect(autoPolicy.lightweight, isTrue);
      expect(autoPolicy.autoStartLocal, isFalse);
      expect(autoPolicy.blur, isTrue);
      expect(autoPolicy.petEnabled, isFalse);

      final fullPolicy = PerformanceDefaults.resolve(
        snapshot(DeviceTier.high, hot: true),
        const PerformancePrefs(mode: PerformanceMode.full, blur: true),
      );
      expect(fullPolicy.lightweight, isTrue);
      expect(fullPolicy.autoStartLocal, isFalse);
      expect(fullPolicy.blur, isTrue);
    });
  });

  group('GlassSurface feather flat surfaces', () {
    late bool previousFeather;

    setUp(() {
      previousFeather = PerformanceDefaults.featherDefaults;
    });

    tearDown(() {
      PerformanceDefaults.featherDefaults = previousFeather;
    });

    testWidgets('skips shadow painter on non-blurring flat surfaces under feather defaults', (tester) async {
      PerformanceDefaults.featherDefaults = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(glassBlur: false),
          home: const Scaffold(
            body: GlassSurface(tier: GlassTier.chrome, child: SizedBox(width: 40, height: 40)),
          ),
        ),
      );
      final paints = tester
          .widgetList<CustomPaint>(find.descendant(of: find.byType(GlassSurface), matching: find.byType(CustomPaint)))
          .toList();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(paints, hasLength(1));
      expect(paints.single.painter, isNull);
      expect(paints.single.foregroundPainter, isNotNull);
    });

    testWidgets('keeps shadow painter when feather defaults are disabled', (tester) async {
      PerformanceDefaults.featherDefaults = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(glassBlur: false),
          home: const Scaffold(
            body: GlassSurface(tier: GlassTier.chrome, child: SizedBox(width: 40, height: 40)),
          ),
        ),
      );
      final paints = tester
          .widgetList<CustomPaint>(find.descendant(of: find.byType(GlassSurface), matching: find.byType(CustomPaint)))
          .toList();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(paints, hasLength(2));
      expect(paints.any((p) => p.painter != null), isTrue);
      expect(paints.any((p) => p.foregroundPainter != null), isTrue);
    });
  });

  group('Feel lazy load', () {
    const channel = MethodChannel('dsh/feel');
    late bool previousLazy;
    late List<String> native;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      previousLazy = Feel.lazyLoad;
      native = [];
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        native.add(call.method);
        return call.method == 'probe' ? {'haptics': true, 'sounds': false} : null;
      });
      Feel.debugReset();
      Feel.lazyLoad = true;
    });

    tearDown(() {
      Feel.lazyLoad = previousLazy;
      Feel.debugReset();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    test('first haptic triggers lazy load when Feel.load was not called at startup', () async {
      expect(native, isEmpty);
      Feel.tick();
      await pumpEventQueue();
      expect(native, ['probe', 'patterns']);
      Feel.tap();
      await pumpEventQueue();
      expect(native, ['probe', 'patterns', 'haptic']);
    });

    test('reading Feel.prefs triggers lazy load and hydrates stored preferences', () async {
      SharedPreferences.setMockInitialValues({'feel.haptics': false, 'feel.sounds': false});
      expect(Feel.prefs.value.haptics, isTrue);
      await pumpEventQueue();
      expect(Feel.prefs.value.haptics, isFalse);
      expect(Feel.prefs.value.sounds, isFalse);
      expect(native, ['probe', 'patterns']);
    });
  });
}
