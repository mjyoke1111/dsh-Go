// GENERATED original AGPL DSH Feather glyph geometry (assets/brand/dsh_feather.svg).
//
// The DSH Feather mark in the launcher's 108 grid: the same placement as the
// themed launcher layer (android/app/src/main/res/drawable/ic_launcher_monochrome.xml).

// dart format off
import 'dart:ui' as ui;
import 'dart:ui' show Color, Offset, Path, Rect, Shader;

/// Paths, gradients and measurements of the DSH Feather brand glyph (see `brand_mark.dart`).
abstract final class BrandGlyph {
  /// The glyph's ink box (feather plume and spark accent).
  static const box = Rect.fromLTRB(26.042, 24.955, 81.600, 80.406);

  /// Width / height of [box].
  static const aspect = 1.001924;

  /// Visual centre: the area centroid of the ink, in the grid.
  static const centroid = Offset(54.3494, 54.8215);

  /// The tile: the 72-unit visible square of the launcher icon.
  static const tileBox = Rect.fromLTWH(18, 18, 72, 72);

  /// The feather silhouette (quill stem, upper vane and sweeping lower plume).
  static final Path body = Path()
    ..moveTo(76.4, 25)
    ..cubicTo(79.8, 31.4, 79.4, 40.4, 76.2, 48)
    ..cubicTo(72.6, 48.8, 67.2, 50.8, 64.4, 53)
    ..cubicTo(68.6, 53, 73, 53.9, 75, 55.2)
    ..cubicTo(73, 67.2, 64.8, 77.8, 52.4, 79.6)
    ..cubicTo(43.4, 80.9, 34.4, 79.6, 27.6, 80.4)
    ..cubicTo(26.2, 80.5, 25.6, 79.4, 26.4, 78.1)
    ..cubicTo(28, 75.6, 29, 73.2, 28.8, 70.6)
    ..cubicTo(27.4, 62.4, 29.8, 52.8, 36.4, 44.8)
    ..cubicTo(40.2, 44.6, 45.4, 43.8, 48.4, 43)
    ..cubicTo(44.6, 41.2, 41.4, 39.8, 40.2, 38.8)
    ..cubicTo(48.8, 29.8, 62.2, 24.4, 76.4, 25)
    ..close();

  /// Upper vane highlight facet (drawn over [body] in the colour glyph).
  static final Path fin = Path()
    ..moveTo(74.8, 26.8)
    ..cubicTo(77.2, 32.2, 77, 39.2, 74.6, 46.2)
    ..cubicTo(67, 48.6, 57.6, 52.6, 47.8, 58.6)
    ..cubicTo(40, 63.4, 34.4, 68.4, 30.8, 72.4)
    ..cubicTo(29.8, 64.4, 31.8, 55, 37.8, 46.8)
    ..cubicTo(41.8, 46.4, 47, 45.2, 51.2, 43.4)
    ..cubicTo(47.2, 41, 44, 39.6, 42.8, 38.8)
    ..cubicTo(50.6, 31.4, 62.6, 26.4, 74.8, 26.8)
    ..close();

  /// Lower plume curvature facet (drawn over [body] in the colour glyph).
  static final Path belly = Path()
    ..moveTo(72.8, 56.6)
    ..cubicTo(70.8, 66.2, 63.4, 75.8, 52.2, 77.7)
    ..cubicTo(44.6, 78.9, 37.6, 78, 32.6, 76.6)
    ..cubicTo(37.4, 71, 44.4, 65, 53.2, 60)
    ..cubicTo(60.4, 55.8, 67.4, 54.8, 72.8, 56.6)
    ..close();

  /// The spark / ink-drop accent beside the lower plume.
  static final Path bubble = Path()
    ..moveTo(77.2, 67.6)
    ..cubicTo(79.63, 67.6, 81.6, 69.57, 81.6, 72)
    ..cubicTo(81.6, 74.43, 79.63, 76.4, 77.2, 76.4)
    ..cubicTo(74.77, 76.4, 72.8, 74.43, 72.8, 72)
    ..cubicTo(72.8, 69.57, 74.77, 67.6, 77.2, 67.6)
    ..close();

  /// The tile's rounded square (the app icon's outline).
  static final Path tile = Path()
    ..moveTo(34.5, 18)
    ..cubicTo(34.5, 18, 73.5, 18, 73.5, 18)
    ..cubicTo(82.613, 18, 90, 25.387, 90, 34.5)
    ..cubicTo(90, 34.5, 90, 73.5, 90, 73.5)
    ..cubicTo(90, 82.613, 82.613, 90, 73.5, 90)
    ..cubicTo(73.5, 90, 34.5, 90, 34.5, 90)
    ..cubicTo(25.387, 90, 18, 82.613, 18, 73.5)
    ..cubicTo(18, 73.5, 18, 34.5, 18, 34.5)
    ..cubicTo(18, 25.387, 25.387, 18, 34.5, 18)
    ..close();

  static final Shader tileFill = ui.Gradient.linear(Offset(7.57, -5.87), Offset(100.43, 113.87), const [Color(0xFF4D6BFE), Color(0xFF2B46D9)], const [0, 1]);

  /// Gradients of the colour glyph: for light backgrounds, then for dark ones.
  static final Shader tailLight = ui.Gradient.linear(Offset(28, 78), Offset(76, 26), const [Color(0xFF1E293B), Color(0xFF3B5BDB)], const [0, 1]);
  static final Shader finLight = ui.Gradient.linear(Offset(32, 68), Offset(74, 28), const [Color(0xFF334155), Color(0xFF4D6BFE)], const [0, 1]);
  static final Shader bellyLight = ui.Gradient.linear(Offset(34, 76), Offset(72, 56), const [Color(0xFF1E293B), Color(0xFF3B55C9)], const [0, 1]);
  static final Shader bubbleLight = ui.Gradient.radial(Offset(76, 70.5), 6, const [Color(0xFF4D6BFE), Color(0xFF2B46D9)], const [0, 1]);
  static final Shader tailDark = ui.Gradient.linear(Offset(28, 78), Offset(76, 26), const [Color(0xFFD8E5FF), Color(0xFFFFFFFF)], const [0, 1]);
  static final Shader finDark = ui.Gradient.linear(Offset(32, 68), Offset(74, 28), const [Color(0xFFEEF4FF), Color(0xFFFFFFFF)], const [0, 1]);
  static final Shader bellyDark = ui.Gradient.linear(Offset(34, 76), Offset(72, 56), const [Color(0xFFC3D6FF), Color(0xFFEAF1FF)], const [0, 1]);
  static final Shader bubbleDark = ui.Gradient.radial(Offset(76, 70.5), 6, const [Color(0xFFFFFFFF), Color(0xFFCFE0FF)], const [0, 1]);
}
