import 'dart:math';

import 'package:flutter/material.dart';

import '../../mood/mood.dart';

/// Our own symbol for a mood, drawn in code. Decoration only: the words are
/// always somewhere near.
class MoodSymbol extends StatelessWidget {
  const MoodSymbol({
    super.key,
    required this.kind,
    required this.size,
    required this.color,
  });
  final MoodKind kind;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _SymbolPainter(kind, color),
  );
}

class _SymbolPainter extends CustomPainter {
  const _SymbolPainter(this.kind, this.color);
  final MoodKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) =>
      paintMoodSymbol(canvas, Offset.zero & size, kind, color);

  @override
  bool shouldRepaint(_SymbolPainter old) =>
      old.kind != kind || old.color != color;
}

/// Draws [kind] inside [box]. Every symbol is made on a 24 × 24 board with
/// thick lines, because in a chat list it is only about 10 px wide.
void paintMoodSymbol(Canvas canvas, Rect box, MoodKind kind, Color color) {
  final line = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.6
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final fill = Paint()..color = color;
  void stroke(List<(double, double)> points) => canvas.drawPath(
    Path()..addPolygon([for (final (x, y) in points) Offset(x, y)], false),
    line,
  );
  void dot(double x, double y, double r) =>
      canvas.drawCircle(Offset(x, y), r, fill);
  void arc(double x, double y, double r, double from, double sweep) =>
      canvas.drawArc(
        Rect.fromCircle(center: Offset(x, y), radius: r),
        from,
        sweep,
        false,
        line,
      );

  canvas
    ..save()
    ..translate(box.left, box.top)
    ..scale(box.width / 24, box.height / 24);
  switch (kind) {
    case MoodKind.hyped: // three chevrons shooting up
      stroke([(5, 21), (12, 15), (19, 21)]);
      stroke([(5, 15), (12, 9), (19, 15)]);
      stroke([(5, 9), (12, 3), (19, 9)]);
    case MoodKind.chill: // two lazy waves
      for (final y in const [9.0, 16.0]) {
        canvas.drawPath(
          Path()
            ..moveTo(3, y)
            ..cubicTo(7, y - 6, 9, y - 6, 12, y)
            ..cubicTo(15, y + 6, 17, y + 6, 21, y),
          line,
        );
      }
    case MoodKind.happy: // closed eyes and a big smile
      arc(7, 9, 2.6, pi, pi);
      arc(17, 9, 2.6, pi, pi);
      arc(12, 11.5, 7.5, pi * 0.12, pi * 0.76);
    case MoodKind.tired: // heavy eyelids
      arc(6.5, 9, 3.4, 0, pi);
      arc(17.5, 9, 3.4, 0, pi);
      stroke([(9, 19), (15, 19)]);
    case MoodKind.overwhelmed: // a tangle
      canvas.drawPath(
        Path()
          ..moveTo(12, 12)
          ..cubicTo(15, 9, 17, 14, 12.5, 16)
          ..cubicTo(7, 18, 4.5, 10, 10, 6.5)
          ..cubicTo(16, 3, 22.5, 9, 20.5, 15)
          ..cubicTo(19, 19.5, 15, 21.5, 11, 21),
        line,
      );
    case MoodKind.inThePit: // a crowd with one on top
      dot(5, 18, 3);
      dot(12, 18, 3);
      dot(19, 18, 3);
      dot(12, 6, 3);
      stroke([(5, 11), (19, 11)]);
    case MoodKind.gettingFood: // a bowl with steam
      canvas.drawPath(
        Path()
          ..moveTo(3, 12)
          ..lineTo(21, 12)
          ..arcToPoint(
            const Offset(3, 12),
            radius: const Radius.circular(9),
          )
          ..close(),
        fill,
      );
      stroke([(9, 3), (9, 8)]);
      stroke([(15, 3), (15, 8)]);
    case MoodKind.atTheBar: // a cup with a straw
      stroke([(5, 8), (7, 21), (17, 21), (19, 8), (5, 8)]);
      stroke([(12, 15), (14, 3), (18, 3)]);
    case MoodKind.bathroom: // a roll of paper
      canvas.drawOval(const Rect.fromLTWH(3, 3, 11, 14), line);
      dot(8.5, 10, 2);
      stroke([(9, 3), (19, 3), (19, 21), (12, 21), (12, 16)]);
    case MoodKind.headingOut: // an arrow leaving a gate
      stroke([(10, 3), (4, 3), (4, 21), (10, 21)]);
      stroke([(10, 12), (21, 12)]);
      stroke([(16.5, 7), (21.5, 12), (16.5, 17)]);
    case MoodKind.comeFindMe: // somebody waving
      dot(10, 6, 3.2);
      stroke([(10, 21), (10, 13), (20, 4)]);
      stroke([(10, 13), (4, 17)]);
    case MoodKind.needABreak: // a pause sign
      stroke([(8, 5), (8, 19)]);
      stroke([(16, 5), (16, 19)]);
    case MoodKind.dontDisturb: // a closed door hanger
      canvas.drawCircle(const Offset(12, 12), 9, line);
      stroke([(7.5, 12), (16.5, 12)]);
    case MoodKind.lowBattery: // one bar left
      canvas.drawRRect(
        RRect.fromLTRBR(2.5, 7, 19, 17, const Radius.circular(2.5)),
        line,
      );
      stroke([(6.8, 11), (6.8, 13)]);
      stroke([(22.3, 11), (22.3, 13)]);
  }
  canvas.restore();
}
