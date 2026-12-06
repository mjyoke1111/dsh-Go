import 'package:flutter/material.dart';

import '../../theme/feather_theme.dart';

/// Original geometric DSH Feather quill/plume mark.
///
/// Renders sharply at 20px–56px either in a crisp DeepSeek Blue gradient badge
/// or as a clean monochrome emblem.
class FeatherMark extends StatelessWidget {
  const FeatherMark({
    super.key,
    this.size = 32,
    this.monochrome = false,
    this.color,
    this.withBadge = true,
  });

  final double size;
  final bool monochrome;
  final Color? color;
  final bool withBadge;

  @override
  Widget build(BuildContext context) {
    final colors = context.featherColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _FeatherMarkPainter(
          monochrome: monochrome,
          inkColor: color ?? (monochrome ? colors.ink : const Color(0xFFFFFFFF)),
          accentStart: isDark ? const Color(0xFF6B85FF) : const Color(0xFF4D6BFE),
          accentEnd: isDark ? const Color(0xFF415FF2) : const Color(0xFF2B46D9),
          withBadge: withBadge && !monochrome,
        ),
      ),
    );
  }
}

class _FeatherMarkPainter extends CustomPainter {
  const _FeatherMarkPainter({
    required this.monochrome,
    required this.inkColor,
    required this.accentStart,
    required this.accentEnd,
    required this.withBadge,
  });

  final bool monochrome;
  final Color inkColor;
  final Color accentStart;
  final Color accentEnd;
  final bool withBadge;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final rect = Offset.zero & Size.square(s);

    if (withBadge) {
      final rrect = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.24));
      final bgPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [accentStart, accentEnd],
        ).createShader(rect);
      canvas.drawRRect(rrect, bgPaint);
    }

    // Normalized coordinate space (0..72) matching the brand plume geometry.
    canvas.save();
    final scale = s / 72.0;
    canvas.scale(scale, scale);

    final plume = Path()
      ..moveTo(58.4, 7.0)
      ..cubicTo(61.8, 13.4, 61.4, 22.4, 58.2, 30.0)
      ..cubicTo(54.6, 30.8, 49.2, 32.8, 46.4, 35.0)
      ..cubicTo(50.6, 35.0, 55.0, 35.9, 57.0, 37.2)
      ..cubicTo(55.0, 49.2, 46.8, 59.8, 34.4, 61.6)
      ..cubicTo(25.4, 62.9, 16.4, 61.6, 9.6, 62.4)
      ..cubicTo(8.2, 62.5, 7.6, 61.4, 8.4, 60.1)
      ..cubicTo(10.0, 57.6, 11.0, 55.2, 10.8, 52.6)
      ..cubicTo(9.4, 44.4, 11.8, 34.8, 18.4, 26.8)
      ..cubicTo(22.2, 26.6, 27.4, 25.8, 30.4, 25.0)
      ..cubicTo(26.6, 23.2, 23.4, 21.8, 22.2, 20.8)
      ..cubicTo(30.8, 11.8, 44.2, 6.4, 58.4, 7.0)
      ..close();

    final plumePaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    if (monochrome || !withBadge) {
      plumePaint.color = monochrome ? inkColor : accentStart;
    } else {
      plumePaint.shader = const LinearGradient(
        begin: Alignment.bottomLeft,
        end: Alignment.topRight,
        colors: [Color(0xFFDCE8FF), Color(0xFFFFFFFF)],
      ).createShader(const Rect.fromLTWH(8, 7, 54, 56));
    }
    canvas.drawPath(plume, plumePaint);

    // Subtle quill spine accent for crisp definition at small and large sizes.
    final spine = Path()
      ..moveTo(56.0, 10.0)
      ..quadraticBezierTo(34.0, 28.0, 13.5, 57.5);
    final spinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true
      ..color = withBadge
          ? accentEnd.withValues(alpha: 0.34)
          : (monochrome ? inkColor.withValues(alpha: 0.25) : const Color(0x55FFFFFF));
    canvas.drawPath(spine, spinePaint);

    // Signature ink droplet dot.
    final dotPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..color = withBadge ? const Color(0xFFE6EEFF) : (monochrome ? inkColor : accentEnd);
    canvas.drawCircle(const Offset(59.2, 54.0), 4.2, dotPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _FeatherMarkPainter old) =>
      old.monochrome != monochrome ||
      old.inkColor != inkColor ||
      old.accentStart != accentStart ||
      old.accentEnd != accentEnd ||
      old.withBadge != withBadge;
}
