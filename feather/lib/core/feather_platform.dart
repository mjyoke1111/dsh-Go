import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Host operating system classification for DSH Feather runtime and UI adaptation.
enum FeatherHostOs { android, ios, linux, macos, windows, other }

/// Immutable host platform descriptor driving runtime bridge selection,
/// secret storage, keyboard shortcut modifiers, and local host labeling.
class FeatherPlatform {
  const FeatherPlatform({required this.os});

  /// Detects the active host OS via `dart:io` while guarding web builds.
  factory FeatherPlatform.detect() {
    if (kIsWeb) return const FeatherPlatform(os: FeatherHostOs.other);
    if (Platform.isAndroid) return const FeatherPlatform(os: FeatherHostOs.android);
    if (Platform.isIOS) return const FeatherPlatform(os: FeatherHostOs.ios);
    if (Platform.isLinux) return const FeatherPlatform(os: FeatherHostOs.linux);
    if (Platform.isMacOS) return const FeatherPlatform(os: FeatherHostOs.macos);
    if (Platform.isWindows) return const FeatherPlatform(os: FeatherHostOs.windows);
    return const FeatherPlatform(os: FeatherHostOs.other);
  }

  /// Maps a Flutter [TargetPlatform] to its corresponding [FeatherPlatform].
  factory FeatherPlatform.fromTargetPlatform(TargetPlatform target) {
    return switch (target) {
      TargetPlatform.android => const FeatherPlatform(os: FeatherHostOs.android),
      TargetPlatform.iOS => const FeatherPlatform(os: FeatherHostOs.ios),
      TargetPlatform.linux => const FeatherPlatform(os: FeatherHostOs.linux),
      TargetPlatform.macOS => const FeatherPlatform(os: FeatherHostOs.macos),
      TargetPlatform.windows => const FeatherPlatform(os: FeatherHostOs.windows),
      TargetPlatform.fuchsia => const FeatherPlatform(os: FeatherHostOs.other),
    };
  }

  final FeatherHostOs os;

  bool get isAndroid => os == FeatherHostOs.android;
  bool get isIOS => os == FeatherHostOs.ios;
  bool get isDesktop => os == FeatherHostOs.linux || os == FeatherHostOs.macos || os == FeatherHostOs.windows;
  bool get isMobile => os == FeatherHostOs.android || os == FeatherHostOs.ios;

  bool get supportsAndroidLocalRuntime => os == FeatherHostOs.android;
  bool get supportsDesktopLocalEngine => isDesktop;
  bool get supportsLocalRuntime => supportsAndroidLocalRuntime || supportsDesktopLocalEngine;

  bool get usesMetaShortcut => os == FeatherHostOs.macos;

  String get platformName => switch (os) {
    FeatherHostOs.android => 'Android',
    FeatherHostOs.ios => 'iOS',
    FeatherHostOs.linux => 'Linux',
    FeatherHostOs.macos => 'macOS',
    FeatherHostOs.windows => 'Windows',
    FeatherHostOs.other => 'Other',
  };

  String get localHostDisplayName => isDesktop ? 'This Computer' : 'This Phone';
  String get localHostSubtitle => isDesktop ? 'Local dsh web process' : 'On-device runtime';

  @override
  bool operator ==(Object other) => identical(this, other) || (other is FeatherPlatform && other.os == os);

  @override
  int get hashCode => os.hashCode;

  @override
  String toString() => 'FeatherPlatform(os: ${os.name})';
}

/// Active host platform provider.
///
/// Under `flutter test` (`FLUTTER_TEST` set), delegates to Flutter's
/// [defaultTargetPlatform] so existing widget and state tests retain Android
/// defaults unless they override [featherPlatformProvider] or
/// `debugDefaultTargetPlatformOverride`.
final featherPlatformProvider = Provider<FeatherPlatform>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return FeatherPlatform.fromTargetPlatform(defaultTargetPlatform);
  }
  return FeatherPlatform.detect();
});
