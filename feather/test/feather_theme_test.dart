import 'package:dsh_feather/theme/feather_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrastRatio(Color foreground, Color background) {
  final l1 = foreground.computeLuminance();
  final l2 = background.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

void _expectWcagAa(Color foreground, Color background, String label) {
  final ratio = _contrastRatio(foreground, background);
  expect(
    ratio,
    greaterThanOrEqualTo(4.5),
    reason: '$label contrast ratio ${ratio.toStringAsFixed(2)}:1 is below WCAG AA (4.5:1)',
  );
}

void _expectColorsEqual(FeatherColors actual, FeatherColors expected) {
  expect(actual.bg, expected.bg);
  expect(actual.surface, expected.surface);
  expect(actual.surfaceRaised, expected.surfaceRaised);
  expect(actual.userBubble, expected.userBubble);
  expect(actual.border, expected.border);
  expect(actual.ink, expected.ink);
  expect(actual.inkSecondary, expected.inkSecondary);
  expect(actual.inkMuted, expected.inkMuted);
  expect(actual.accent, expected.accent);
  expect(actual.accentSoft, expected.accentSoft);
  expect(actual.success, expected.success);
  expect(actual.warning, expected.warning);
  expect(actual.danger, expected.danger);
  expect(actual.codeBg, expected.codeBg);
  expect(actual.codeHeader, expected.codeHeader);
}

void main() {
  group('FeatherTheme WCAG AA contrast', () {
    test('Light theme meets >= 4.5:1 contrast across surfaces and primary controls', () {
      final theme = FeatherTheme.light();
      final colors = theme.extension<FeatherColors>()!;

      expect(theme.brightness, Brightness.light);
      _expectColorsEqual(colors, FeatherColors.light);
      expect(colors.inkMuted, const Color(0xFF526074));

      final surfaces = <(String, Color)>[
        ('bg', colors.bg),
        ('surface', colors.surface),
        ('surfaceRaised', colors.surfaceRaised),
        ('codeBg', colors.codeBg),
      ];
      for (final (surfaceName, bg) in surfaces) {
        _expectWcagAa(colors.ink, bg, 'light ink on $surfaceName');
        _expectWcagAa(colors.inkSecondary, bg, 'light inkSecondary on $surfaceName');
        _expectWcagAa(colors.inkMuted, bg, 'light inkMuted on $surfaceName');
      }
      _expectWcagAa(colors.ink, colors.userBubble, 'light ink on userBubble');
      _expectWcagAa(colors.accent, colors.bg, 'light accent on bg');

      expect(theme.colorScheme.primary, colors.accent);
      expect(theme.colorScheme.onPrimary, const Color(0xFFFFFFFF));
      _expectWcagAa(Colors.white, colors.accent, 'light white on accent');
      _expectWcagAa(theme.colorScheme.onPrimary, colors.accent, 'light onPrimary on accent');

      expect(theme.colorScheme.error, colors.danger);
      expect(theme.colorScheme.onError, const Color(0xFFFFFFFF));
      _expectWcagAa(theme.colorScheme.onError, theme.colorScheme.error, 'light onError on error');

      final buttonStyle = theme.filledButtonTheme.style!;
      final buttonFg = buttonStyle.foregroundColor!.resolve(const <WidgetState>{})!;
      final buttonBg = buttonStyle.backgroundColor!.resolve(const <WidgetState>{})!;
      expect(buttonFg, theme.colorScheme.onPrimary);
      expect(buttonBg, colors.accent);
      _expectWcagAa(buttonFg, buttonBg, 'light FilledButton foreground on background');
    });

    test('Dark theme meets >= 4.5:1 contrast across surfaces and primary controls', () {
      final theme = FeatherTheme.dark();
      final colors = theme.extension<FeatherColors>()!;

      expect(theme.brightness, Brightness.dark);
      _expectColorsEqual(colors, FeatherColors.dark);
      expect(colors.inkMuted, const Color(0xFF8B9BB2));

      final surfaces = <(String, Color)>[
        ('bg', colors.bg),
        ('surface', colors.surface),
        ('surfaceRaised', colors.surfaceRaised),
        ('codeBg', colors.codeBg),
      ];
      for (final (surfaceName, bg) in surfaces) {
        _expectWcagAa(colors.ink, bg, 'dark ink on $surfaceName');
        _expectWcagAa(colors.inkSecondary, bg, 'dark inkSecondary on $surfaceName');
        _expectWcagAa(colors.inkMuted, bg, 'dark inkMuted on $surfaceName');
      }
      _expectWcagAa(colors.ink, colors.userBubble, 'dark ink on userBubble');
      _expectWcagAa(colors.accent, colors.bg, 'dark accent on bg');

      expect(theme.colorScheme.primary, colors.accent);
      expect(theme.colorScheme.onPrimary, const Color(0xFF0B1020));
      _expectWcagAa(theme.colorScheme.onPrimary, colors.accent, 'dark onPrimary on accent');

      expect(theme.colorScheme.error, colors.danger);
      expect(theme.colorScheme.onError, const Color(0xFF1F0909));
      _expectWcagAa(theme.colorScheme.onError, theme.colorScheme.error, 'dark onError on error');

      final buttonStyle = theme.filledButtonTheme.style!;
      final buttonFg = buttonStyle.foregroundColor!.resolve(const <WidgetState>{})!;
      final buttonBg = buttonStyle.backgroundColor!.resolve(const <WidgetState>{})!;
      expect(buttonFg, theme.colorScheme.onPrimary);
      expect(buttonBg, colors.accent);
      _expectWcagAa(buttonFg, buttonBg, 'dark FilledButton foreground on background');
    });
  });

  group('FeatherColors ThemeExtension', () {
    test('copyWith preserves unmodified tokens and overrides specified tokens', () {
      final unchanged = FeatherColors.light.copyWith();
      _expectColorsEqual(unchanged, FeatherColors.light);

      const customBg = Color(0xFFFAFAFA);
      const customAccent = Color(0xFF1D4ED8);
      const customCodeBg = Color(0xFFEEEEEE);

      final partial = FeatherColors.light.copyWith(
        bg: customBg,
        accent: customAccent,
        codeBg: customCodeBg,
      );

      expect(partial.bg, customBg);
      expect(partial.accent, customAccent);
      expect(partial.codeBg, customCodeBg);
      expect(partial.surface, FeatherColors.light.surface);
      expect(partial.surfaceRaised, FeatherColors.light.surfaceRaised);
      expect(partial.userBubble, FeatherColors.light.userBubble);
      expect(partial.border, FeatherColors.light.border);
      expect(partial.ink, FeatherColors.light.ink);
      expect(partial.inkSecondary, FeatherColors.light.inkSecondary);
      expect(partial.inkMuted, FeatherColors.light.inkMuted);
      expect(partial.accentSoft, FeatherColors.light.accentSoft);
      expect(partial.success, FeatherColors.light.success);
      expect(partial.warning, FeatherColors.light.warning);
      expect(partial.danger, FeatherColors.light.danger);
      expect(partial.codeHeader, FeatherColors.light.codeHeader);

      final replacedAll = FeatherColors.light.copyWith(
        bg: FeatherColors.dark.bg,
        surface: FeatherColors.dark.surface,
        surfaceRaised: FeatherColors.dark.surfaceRaised,
        userBubble: FeatherColors.dark.userBubble,
        border: FeatherColors.dark.border,
        ink: FeatherColors.dark.ink,
        inkSecondary: FeatherColors.dark.inkSecondary,
        inkMuted: FeatherColors.dark.inkMuted,
        accent: FeatherColors.dark.accent,
        accentSoft: FeatherColors.dark.accentSoft,
        success: FeatherColors.dark.success,
        warning: FeatherColors.dark.warning,
        danger: FeatherColors.dark.danger,
        codeBg: FeatherColors.dark.codeBg,
        codeHeader: FeatherColors.dark.codeHeader,
      );
      _expectColorsEqual(replacedAll, FeatherColors.dark);
    });

    test('lerp handles null and interpolates between light and dark palettes', () {
      expect(identical(FeatherColors.light.lerp(null, 0.5), FeatherColors.light), isTrue);

      final atZero = FeatherColors.light.lerp(FeatherColors.dark, 0.0);
      _expectColorsEqual(atZero, FeatherColors.light);

      final atOne = FeatherColors.light.lerp(FeatherColors.dark, 1.0);
      _expectColorsEqual(atOne, FeatherColors.dark);

      final atMid = FeatherColors.light.lerp(FeatherColors.dark, 0.5);
      final expectedMid = FeatherColors(
        bg: Color.lerp(FeatherColors.light.bg, FeatherColors.dark.bg, 0.5)!,
        surface: Color.lerp(FeatherColors.light.surface, FeatherColors.dark.surface, 0.5)!,
        surfaceRaised: Color.lerp(FeatherColors.light.surfaceRaised, FeatherColors.dark.surfaceRaised, 0.5)!,
        userBubble: Color.lerp(FeatherColors.light.userBubble, FeatherColors.dark.userBubble, 0.5)!,
        border: Color.lerp(FeatherColors.light.border, FeatherColors.dark.border, 0.5)!,
        ink: Color.lerp(FeatherColors.light.ink, FeatherColors.dark.ink, 0.5)!,
        inkSecondary: Color.lerp(FeatherColors.light.inkSecondary, FeatherColors.dark.inkSecondary, 0.5)!,
        inkMuted: Color.lerp(FeatherColors.light.inkMuted, FeatherColors.dark.inkMuted, 0.5)!,
        accent: Color.lerp(FeatherColors.light.accent, FeatherColors.dark.accent, 0.5)!,
        accentSoft: Color.lerp(FeatherColors.light.accentSoft, FeatherColors.dark.accentSoft, 0.5)!,
        success: Color.lerp(FeatherColors.light.success, FeatherColors.dark.success, 0.5)!,
        warning: Color.lerp(FeatherColors.light.warning, FeatherColors.dark.warning, 0.5)!,
        danger: Color.lerp(FeatherColors.light.danger, FeatherColors.dark.danger, 0.5)!,
        codeBg: Color.lerp(FeatherColors.light.codeBg, FeatherColors.dark.codeBg, 0.5)!,
        codeHeader: Color.lerp(FeatherColors.light.codeHeader, FeatherColors.dark.codeHeader, 0.5)!,
      );
      _expectColorsEqual(atMid, expectedMid);
    });
  });
}
