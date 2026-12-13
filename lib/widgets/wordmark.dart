import 'dart:math' as math;
import 'package:flutter/material.dart';

class AnigenLogo extends StatelessWidget {
  final double size;
  final bool shadow;
  final double shine;

  const AnigenLogo({
    super.key,
    this.size = 28,
    this.shadow = false,
    this.shine = 0,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: 'Anigen',
    child: CustomPaint(
      size: Size(size * 37 / 40.5, size),
      painter: _MarkPainter(
        Theme.of(context).colorScheme.primary,
        shadow,
        shine,
      ),
    ),
  );
}

class _MarkPainter extends CustomPainter {
  final Color color;
  final bool shadow;
  final double shine;

  const _MarkPainter(this.color, this.shadow, this.shine);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.height / 40.5);
    final arch = Path()
      ..moveTo(4.5, 40.5)
      ..lineTo(4.5, 18.5)
      ..arcTo(const Rect.fromLTWH(4.5, 4.5, 28, 28), math.pi, math.pi, false)
      ..lineTo(32.5, 40.5)
      ..moveTo(4.5, 27.5)
      ..lineTo(32.5, 27.5);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9;
    if (shadow) {
      canvas.drawPath(
        arch,
        paint
          ..color = Colors.black87
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }
    paint
      ..color = color
      ..maskFilter = null;
    if (shine > 0 && shine < 1) {
      paint.shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [color, Color.lerp(color, Colors.white, 0.7)!, color],
      ).createShader(Rect.fromLTWH(shine * 130 - 58, 8, 24, 24));
    }
    canvas.drawPath(arch, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.shadow != shadow ||
      oldDelegate.shine != shine;
}
