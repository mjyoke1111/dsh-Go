// Runtime feature flags for DSH Feather's clean minimal mobile UI.
//
// Enabled at app startup in `main.dart` so headless unit tests, companion
// replay fixtures, and upstream golden PNG suites retain upstream defaults
// unless they explicitly opt in.

/// Runtime switches controlling DSH Feather's DSH-Desktop-inspired mobile UI
/// and stripped shell surface.
abstract final class FeatherUiFlags {
  /// When `true`, hides super-app bloat surfaces (companion drawer row,
  /// tavern/companion mode switcher, pet settings tile, tavern/forum hosts,
  /// and the 4.3s whale leap splash delay) in favor of a calm, minimal
  /// DSH-Desktop-inspired mobile shell.
  static bool minimalShell = false;
}
