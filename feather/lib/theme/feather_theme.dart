import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Official DeepSeek / DSH Desktop-inspired design tokens for DSH Feather.
///
/// Calm, flat, razor-sharp 1px hairlines with high WCAG AA contrast (>= 4.5:1)
/// across both Matte Pure Paper (light) and DeepSeek Charcoal (dark).
@immutable
class FeatherColors extends ThemeExtension<FeatherColors> {
  const FeatherColors({
    required this.bg,
    required this.surface,
    required this.surfaceRaised,
    required this.userBubble,
    required this.border,
    required this.ink,
    required this.inkSecondary,
    required this.inkMuted,
    required this.accent,
    required this.accentSoft,
    required this.success,
    required this.warning,
    required this.danger,
    required this.codeBg,
    required this.codeHeader,
  });

  final Color bg;
  final Color surface;
  final Color surfaceRaised;
  final Color userBubble;
  final Color border;
  final Color ink;
  final Color inkSecondary;
  final Color inkMuted;
  final Color accent;
  final Color accentSoft;
  final Color success;
  final Color warning;
  final Color danger;
  final Color codeBg;
  final Color codeHeader;

  static const light = FeatherColors(
    bg: Color(0xFFFFFFFF),
    surface: Color(0xFFF7F8FA),
    surfaceRaised: Color(0xFFF2F4F7),
    userBubble: Color(0xFFF2F4F7),
    border: Color(0xFFE5E7EB),
    ink: Color(0xFF0F172A),
    inkSecondary: Color(0xFF475569),
    inkMuted: Color(0xFF526074),
    accent: Color(0xFF415FF2),
    accentSoft: Color(0xFFEEF2FF),
    success: Color(0xFF15803D),
    warning: Color(0xFFB45309),
    danger: Color(0xFFDC2626),
    codeBg: Color(0xFFF7F8FA),
    codeHeader: Color(0xFFEDF0F5),
  );

  static const dark = FeatherColors(
    bg: Color(0xFF13151A),
    surface: Color(0xFF1A1D24),
    surfaceRaised: Color(0xFF222631),
    userBubble: Color(0xFF222631),
    border: Color(0xFF2A2F3D),
    ink: Color(0xFFF1F5F9),
    inkSecondary: Color(0xFF94A3B8),
    inkMuted: Color(0xFF8B9BB2),
    accent: Color(0xFF6B85FF),
    accentSoft: Color(0xFF1D243C),
    success: Color(0xFF4ADE80),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    codeBg: Color(0xFF181B22),
    codeHeader: Color(0xFF1F232D),
  );

  @override
  FeatherColors copyWith({
    Color? bg,
    Color? surface,
    Color? surfaceRaised,
    Color? userBubble,
    Color? border,
    Color? ink,
    Color? inkSecondary,
    Color? inkMuted,
    Color? accent,
    Color? accentSoft,
    Color? success,
    Color? warning,
    Color? danger,
    Color? codeBg,
    Color? codeHeader,
  }) {
    return FeatherColors(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      userBubble: userBubble ?? this.userBubble,
      border: border ?? this.border,
      ink: ink ?? this.ink,
      inkSecondary: inkSecondary ?? this.inkSecondary,
      inkMuted: inkMuted ?? this.inkMuted,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      codeBg: codeBg ?? this.codeBg,
      codeHeader: codeHeader ?? this.codeHeader,
    );
  }

  @override
  FeatherColors lerp(covariant ThemeExtension<FeatherColors>? other, double t) {
    if (other is! FeatherColors) return this;
    return FeatherColors(
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      userBubble: Color.lerp(userBubble, other.userBubble, t)!,
      border: Color.lerp(border, other.border, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkSecondary: Color.lerp(inkSecondary, other.inkSecondary, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      codeBg: Color.lerp(codeBg, other.codeBg, t)!,
      codeHeader: Color.lerp(codeHeader, other.codeHeader, t)!,
    );
  }
}

/// Shared motion and typography constants for DSH Feather.
abstract final class FeatherStyle {
  static const String monoFamily = 'JetBrainsMono';
  static const String monoPackage = 'gpt_markdown';
  static const Duration animFast = Duration(milliseconds: 140);
  static const Duration animMedium = Duration(milliseconds: 180);
  static const Curve animCurve = Curves.easeOutCubic;

  static TextStyle mono({
    double fontSize = 12.5,
    double height = 1.5,
    FontWeight fontWeight = FontWeight.w400,
    Color? color,
    List<FontFeature>? fontFeatures,
  }) => TextStyle(
    fontFamily: monoFamily,
    package: monoPackage,
    fontSize: fontSize,
    height: height,
    fontWeight: fontWeight,
    color: color,
    fontFeatures: fontFeatures,
  );
}

abstract final class FeatherTheme {
  static final ThemeData lightTheme = _build(Brightness.light, FeatherColors.light);

  static final ThemeData darkTheme = _build(Brightness.dark, FeatherColors.dark);

  static ThemeData light() => lightTheme;

  static ThemeData dark() => darkTheme;

  static ThemeData _build(Brightness brightness, FeatherColors c) {
    final isDark = brightness == Brightness.dark;
    final onAccent = isDark ? const Color(0xFF0B1020) : const Color(0xFFFFFFFF);

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: c.accent,
      onPrimary: onAccent,
      primaryContainer: c.accentSoft,
      onPrimaryContainer: c.accent,
      secondary: c.inkSecondary,
      onSecondary: c.bg,
      secondaryContainer: c.surfaceRaised,
      onSecondaryContainer: c.ink,
      tertiary: c.success,
      onTertiary: c.bg,
      error: c.danger,
      onError: isDark ? const Color(0xFF1F0909) : const Color(0xFFFFFFFF),
      surface: c.bg,
      onSurface: c.ink,
      surfaceContainerLowest: c.bg,
      surfaceContainerLow: c.surface,
      surfaceContainer: c.surface,
      surfaceContainerHigh: c.surfaceRaised,
      surfaceContainerHighest: c.surfaceRaised,
      onSurfaceVariant: c.inkSecondary,
      outline: c.border,
      outlineVariant: c.border,
      shadow: Colors.transparent,
      scrim: isDark ? const Color(0x99000000) : const Color(0x520F172A),
      inverseSurface: c.ink,
      onInverseSurface: c.bg,
      inversePrimary: c.accent,
    );

    final textTheme = TextTheme(
      headlineSmall: TextStyle(fontSize: 22, height: 1.3, fontWeight: FontWeight.w600, color: c.ink, letterSpacing: -0.3),
      titleLarge: TextStyle(fontSize: 18, height: 1.35, fontWeight: FontWeight.w600, color: c.ink, letterSpacing: -0.2),
      titleMedium: TextStyle(fontSize: 16, height: 1.4, fontWeight: FontWeight.w600, color: c.ink, letterSpacing: -0.1),
      titleSmall: TextStyle(fontSize: 14, height: 1.4, fontWeight: FontWeight.w600, color: c.ink),
      bodyLarge: TextStyle(fontSize: 15, height: 1.55, fontWeight: FontWeight.w400, color: c.ink),
      bodyMedium: TextStyle(fontSize: 14, height: 1.5, fontWeight: FontWeight.w400, color: c.ink),
      bodySmall: TextStyle(fontSize: 13, height: 1.45, fontWeight: FontWeight.w400, color: c.inkSecondary),
      labelLarge: TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w500, color: c.ink),
      labelMedium: TextStyle(fontSize: 13, height: 1.3, fontWeight: FontWeight.w500, color: c.inkSecondary),
      labelSmall: TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w500, color: c.inkMuted),
    );

    final overlayStyle = isDark
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: Color(0xFF13151A),
            systemNavigationBarIconBrightness: Brightness.light,
          )
        : const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
            systemNavigationBarColor: Color(0xFFFFFFFF),
            systemNavigationBarIconBrightness: Brightness.dark,
          );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: c.bg,
      canvasColor: c.bg,
      dividerColor: c.border,
      shadowColor: Colors.transparent,
      splashFactory: InkRipple.splashFactory,
      textTheme: textTheme,
      extensions: [c],
      appBarTheme: AppBarTheme(
        backgroundColor: c.bg,
        foregroundColor: c.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        centerTitle: false,
        toolbarHeight: 52,
        systemOverlayStyle: overlayStyle,
        titleTextStyle: textTheme.titleMedium,
        iconTheme: IconThemeData(color: c.ink, size: 22),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        width: 300,
        shape: const RoundedRectangleBorder(),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        showDragHandle: false,
        constraints: const BoxConstraints(maxWidth: 600),
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
          side: BorderSide(color: c.border, width: 1),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.border, width: 1),
        ),
      ),
      cardTheme: CardThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.border, width: 1),
        ),
      ),
      dividerTheme: DividerThemeData(color: c.border, thickness: 1, space: 1),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        hintStyle: TextStyle(fontSize: 14, color: c.inkMuted),
        labelStyle: TextStyle(fontSize: 13, color: c.inkSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.accent, width: 1.2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.danger, width: 1),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.accent,
          foregroundColor: onAccent,
          disabledBackgroundColor: c.surfaceRaised,
          disabledForegroundColor: c.inkMuted,
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          minimumSize: const Size(0, 40),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.ink,
          disabledForegroundColor: c.inkMuted,
          elevation: 0,
          shadowColor: Colors.transparent,
          side: BorderSide(color: c.border, width: 1),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          minimumSize: const Size(0, 40),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: c.accent,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          minimumSize: const Size(0, 36),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return onAccent;
          return c.inkSecondary;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return c.accent;
          return c.surfaceRaised;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.transparent;
          return c.border;
        }),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: c.ink,
        contentTextStyle: TextStyle(fontSize: 13.5, color: c.bg),
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

extension FeatherThemeContext on BuildContext {
  FeatherColors get featherColors => Theme.of(this).extension<FeatherColors>() ?? FeatherColors.light;
}
