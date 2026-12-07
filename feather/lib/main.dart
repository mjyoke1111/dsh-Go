import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/feather_platform.dart';
import 'state/crash_log.dart';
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

/// Installs global Flutter and platform error boundaries, [FeatherFrameMetrics],
/// and a calm Feather-styled [ErrorWidget.builder] with secret redaction.
void installFeatherErrorBoundaries() {
  FeatherFrameMetrics.install();

  final previousFlutterError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    FeatherCrashLog.record(
      details.exception,
      stack: details.stack,
      source: details.library ?? 'flutter',
    );
    if (kDebugMode) {
      if (previousFlutterError != null) {
        previousFlutterError(details);
      } else {
        FlutterError.presentError(details);
      }
    }
  };

  final previousPlatformError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    FeatherCrashLog.record(error, stack: stack, source: 'platform');
    if (previousPlatformError != null) {
      return previousPlatformError(error, stack);
    }
    return !kDebugMode;
  };

  ErrorWidget.builder = (FlutterErrorDetails details) => FeatherErrorCard(details: details);
}

/// Calm, self-contained Feather error fallback card rendered by
/// [ErrorWidget.builder] when a widget subtree throws during build.
class FeatherErrorCard extends StatefulWidget {
  const FeatherErrorCard({super.key, required this.details});

  final FlutterErrorDetails details;

  @override
  State<FeatherErrorCard> createState() => _FeatherErrorCardState();
}

class _FeatherErrorCardState extends State<FeatherErrorCard> {
  bool _copied = false;

  String get _redactedSummary {
    final raw = widget.details.exceptionAsString().trim();
    final redacted = FeatherCrashLog.redact(raw);
    return redacted.isEmpty ? 'Unexpected rendering error.' : redacted;
  }

  String get _redactedDetails {
    final buf = StringBuffer()
      ..writeln('DSH Feather UI Error')
      ..writeln('Library: ${widget.details.library ?? 'flutter'}')
      ..writeln('Error: $_redactedSummary');
    final stack = widget.details.stack;
    if (stack != null) {
      final preview = stack
          .toString()
          .split('\n')
          .map((l) => l.trimRight())
          .where((l) => l.isNotEmpty)
          .take(8)
          .join('\n');
      if (preview.isNotEmpty) {
        buf
          ..writeln('Stack:')
          ..writeln(FeatherCrashLog.redact(preview));
      }
    }
    return FeatherCrashLog.redact(buf.toString().trimRight());
  }

  Future<void> _copyRedactedDetails() async {
    try {
      await Clipboard.setData(ClipboardData(text: _redactedDetails));
      if (!mounted) return;
      setState(() => _copied = true);
    } on Object {
      // Ignore clipboard failures inside an error boundary.
    }
  }

  @override
  Widget build(BuildContext context) {
    final platformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final hasTheme = context.findAncestorWidgetOfExactType<Theme>() != null;
    final brightness = hasTheme ? Theme.of(context).brightness : platformBrightness;
    final colors = brightness == Brightness.dark ? FeatherColors.dark : FeatherColors.light;

    final card = Material(
      type: MaterialType.transparency,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colors.border, width: 1),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.error_outline_rounded, size: 18, color: colors.danger),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Something went wrong',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  _redactedSummary,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: colors.inkSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => unawaited(_copyRedactedDetails()),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.accent,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: Icon(
                      _copied ? Icons.check_rounded : Icons.copy_rounded,
                      size: 15,
                    ),
                    label: Text(
                      _copied ? 'Copied' : 'Copy Redacted Details',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (Directionality.maybeOf(context) != null) {
      return card;
    }
    return Directionality(textDirection: TextDirection.ltr, child: card);
  }
}

bool _licensesRegistered = false;

/// Registers the bundled JetBrains Mono SIL OFL 1.1 license with Flutter's
/// [LicenseRegistry], guarded so headless widget tests without an asset bundle
/// never throw.
void registerFeatherLicenses() {
  if (_licensesRegistered) return;
  _licensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    try {
      final license = await rootBundle.loadString('assets/fonts/OFL.txt');
      if (license.trim().isNotEmpty) {
        yield LicenseEntryWithLineBreaks(const <String>['JetBrains Mono'], license);
      }
    } on Object {
      // Asset bundle may omit font licenses in headless tests.
    }
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFeatherLicenses();
  installFeatherErrorBoundaries();

  // Scale decoded image cache limits for desktop vs mobile RAM budgets.
  final platform = FeatherPlatform.detect();
  PaintingBinding.instance.imageCache.maximumSize = platform.isDesktop ? 100 : 40;
  PaintingBinding.instance.imageCache.maximumSizeBytes = platform.isDesktop ? (64 << 20) : (24 << 20);

  // Render Frame 1 immediately without blocking on a 2s native runtime IPC gate;
  // RuntimeController hydrates runtime status asynchronously after mount.
  final prefs = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: const FeatherApp(),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
    _prewarmMonospaceFont();
  });
}
