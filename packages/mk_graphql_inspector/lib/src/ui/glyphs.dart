import 'package:flutter/widgets.dart';

/// The few line icons the inspector draws itself.
///
/// The inspector does not use the MaterialIcons font: hosts built on
/// `material_ui` or without `uses-material-design: true` do not bundle it,
/// and every icon would render as a missing-glyph box there.
enum GlyphKind {
  /// Magnifier.
  search,

  /// Trash can.
  trash,

  /// Cross.
  close,

  /// Chevron pointing right.
  chevronRight,

  /// Chevron pointing left (back).
  chevronLeft,

  /// Chevron pointing down (opens a menu).
  chevronDown,

  /// Check mark.
  check,
}

/// A line icon drawn on a 24-unit grid with a 1.5 stroke, like lucide.
class Glyph extends StatelessWidget {
  /// Creates a glyph.
  const Glyph(this.kind, {super.key, this.size = 18, required this.color});

  /// Which glyph.
  final GlyphKind kind;

  /// Width and height.
  final double size;

  /// Stroke colour.
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _GlyphPainter(kind, color)),
  );
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.kind, this.color);

  final GlyphKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    canvas.scale(s);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      // 1.5 logical pixels whatever the size.
      ..strokeWidth = 1.5 / s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    switch (kind) {
      case GlyphKind.search:
        canvas.drawCircle(const Offset(11, 11), 7, paint);
        path
          ..moveTo(20, 20)
          ..lineTo(16, 16);
      case GlyphKind.trash:
        path
          ..moveTo(3, 6)
          ..lineTo(21, 6)
          ..moveTo(8, 6)
          ..lineTo(8, 4)
          ..lineTo(16, 4)
          ..lineTo(16, 6)
          ..moveTo(5, 6)
          ..lineTo(6, 20)
          ..lineTo(18, 20)
          ..lineTo(19, 6)
          ..moveTo(10, 11)
          ..lineTo(10, 16)
          ..moveTo(14, 11)
          ..lineTo(14, 16);
      case GlyphKind.close:
        path
          ..moveTo(6, 6)
          ..lineTo(18, 18)
          ..moveTo(18, 6)
          ..lineTo(6, 18);
      case GlyphKind.chevronRight:
        path
          ..moveTo(9, 6)
          ..lineTo(15, 12)
          ..lineTo(9, 18);
      case GlyphKind.chevronLeft:
        path
          ..moveTo(15, 6)
          ..lineTo(9, 12)
          ..lineTo(15, 18);
      case GlyphKind.chevronDown:
        path
          ..moveTo(6, 9)
          ..lineTo(12, 15)
          ..lineTo(18, 9);
      case GlyphKind.check:
        path
          ..moveTo(5, 12)
          ..lineTo(10, 17)
          ..lineTo(19, 7);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.kind != kind || old.color != color;
}
