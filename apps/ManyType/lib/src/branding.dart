import 'package:flutter/widgets.dart';
import 'package:manyui/manyui.dart';

/// The ManyType mark: the brand's T on a rounded square, drawn from
/// `brand/marks/manytype.svg` in the theme's primary colours.
class ManyTypeMark extends StatelessWidget {
  const ManyTypeMark({this.size = 32, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = MTheme.of(context).colors;
    return Semantics(
      image: true,
      label: 'ManyType',
      child: CustomPaint(
        size: Size.square(size),
        painter: _MarkPainter(
          background: colors.primary,
          foreground: colors.primaryForeground,
        ),
      ),
    );
  }
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter({required this.background, required this.foreground});

  final Color background;
  final Color foreground;

  // The T from the SVG, in its glyph units (y up).
  static final Path _glyph = Path()
    ..moveTo(757, 434)
    ..lineTo(736, 675)
    ..lineTo(63, 675)
    ..lineTo(42, 434)
    ..lineTo(89, 434)
    ..cubicTo(98, 547, 108, 628, 252, 628)
    ..lineTo(329, 628)
    ..lineTo(329, 47)
    ..lineTo(176, 47)
    ..lineTo(176, 0)
    ..cubicTo(230, 3, 341, 3, 400, 3)
    ..cubicTo(459, 3, 570, 3, 624, 0)
    ..lineTo(624, 47)
    ..lineTo(471, 47)
    ..lineTo(471, 628)
    ..lineTo(547, 628)
    ..cubicTo(690, 628, 700, 548, 710, 434)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    // The SVG's 64 x 64 view box.
    canvas.scale(size.width / 64, size.height / 64);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 64, 64),
        const Radius.circular(14),
      ),
      Paint()..color = background,
    );
    canvas.translate(15.238, 46.161);
    canvas.scale(0.04196, -0.04196);
    canvas.drawPath(_glyph, Paint()..color = foreground);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.background != background || old.foreground != foreground;
}
