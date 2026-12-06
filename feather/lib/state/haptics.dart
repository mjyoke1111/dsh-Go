import 'dart:async';

import 'package:flutter/services.dart';

/// Lightweight haptic feedback helper gated by the user's `hapticsEnabled` setting.
class FeatherHaptics {
  const FeatherHaptics._();

  static void light(bool enabled) {
    if (!enabled) return;
    unawaited(HapticFeedback.lightImpact().catchError((Object _) {}));
  }

  static void selection(bool enabled) {
    if (!enabled) return;
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
  }

  static void medium(bool enabled) {
    if (!enabled) return;
    unawaited(HapticFeedback.mediumImpact().catchError((Object _) {}));
  }
}
