import 'dart:math';

import 'package:flutter/material.dart';

import '../../profile/avatar_code.dart';
import '../../theme/app_colors.dart';

/// Draws an [AvatarCode]: our own little characters, no image files
/// (DECISIONS #93). [round] puts it on a colored disc.
class AvatarArt extends StatelessWidget {
  const AvatarArt({
    super.key,
    required this.avatar,
    required this.size,
    this.round = true,
  });
  final AvatarCode avatar;
  final double size;
  final bool round;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: AvatarPainter(avatar, round: round),
  );
}

class AvatarPainter extends CustomPainter {
  const AvatarPainter(this.a, {this.round = true});
  final AvatarCode a;
  final bool round;

  @override
  bool shouldRepaint(AvatarPainter old) => old.a != a || old.round != round;

  /// Everything is drawn on a 100 × 100 board.
  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 100, size.height / 100);
    final body = AppColors.avatars[a.color % AppColors.avatars.length];
    if (round) {
      final disc = Path()..addOval(const Rect.fromLTWH(0, 0, 100, 100));
      canvas
        ..clipPath(disc)
        ..drawPath(
          disc,
          Paint()..color = Color.lerp(body, AppColors.avatarLight, 0.68)!,
        );
    }
    drawCharacter(canvas, a);
    canvas.restore();
  }

  static Paint _fill(Color c) => Paint()..color = c;
  static Paint _line(double w) => Paint()
    ..color = AppColors.avatarInk
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  /// The character itself, on the 100 × 100 board (the hangout uses it too).
  static void drawCharacter(Canvas c, AvatarCode a) {
    final color = AppColors.avatars[a.color % AppColors.avatars.length];
    final dark = Color.lerp(color, AppColors.avatarInk, 0.28)!;
    final fill = _fill(color);
    final shade = _fill(dark);

    // Behind the head.
    switch (a.character) {
      case 1: // Sprout: a stem with two leaves
        c.drawLine(const Offset(50, 32), const Offset(50, 14), _line(3));
        c.drawPath(
          Path()
            ..moveTo(50, 18)
            ..quadraticBezierTo(34, 16, 32, 4)
            ..quadraticBezierTo(48, 2, 50, 18)
            ..quadraticBezierTo(52, 4, 68, 6)
            ..quadraticBezierTo(66, 18, 50, 18),
          shade,
        );
      case 2: // Horns
        for (final s in [-1.0, 1.0]) {
          c.drawPath(
            Path()
              ..moveTo(50 + s * 12, 34)
              ..quadraticBezierTo(50 + s * 34, 30, 50 + s * 30, 10)
              ..quadraticBezierTo(50 + s * 22, 22, 50 + s * 6, 28)
              ..close(),
            shade,
          );
        }
      case 3: // Long ears
        for (final s in [-1.0, 1.0]) {
          c
            ..save()
            ..translate(50 + s * 14, 26)
            ..rotate(s * 0.18)
            ..drawOval(const Rect.fromLTRB(-8, -26, 8, 16), fill)
            ..drawOval(const Rect.fromLTRB(-4, -18, 4, 8), shade)
            ..restore();
        }
      case 4: // Round ears
        for (final s in [-1.0, 1.0]) {
          c
            ..drawCircle(Offset(50 + s * 23, 31), 12, fill)
            ..drawCircle(Offset(50 + s * 23, 31), 6, shade);
        }
      case 5: // Pointy ears
        for (final s in [-1.0, 1.0]) {
          c
            ..drawPath(
              Path()
                ..moveTo(50 + s * 30, 46)
                ..lineTo(50 + s * 29, 14)
                ..lineTo(50 + s * 6, 30)
                ..close(),
              fill,
            )
            ..drawPath(
              Path()
                ..moveTo(50 + s * 25, 38)
                ..lineTo(50 + s * 25, 22)
                ..lineTo(50 + s * 13, 31)
                ..close(),
              shade,
            );
        }
      case 6: // Antenna
        c
          ..drawLine(const Offset(50, 30), const Offset(50, 14), _line(3))
          ..drawCircle(const Offset(50, 11), 5, shade);
    }

    // Head (and shoulders, so it stands on something).
    final head = switch (a.character) {
      6 => Path()
        ..addRRect(
          RRect.fromLTRBR(22, 28, 78, 76, const Radius.circular(12)),
        ),
      7 =>
        Path()
          ..moveTo(22, 88)
          ..lineTo(22, 52)
          ..quadraticBezierTo(22, 24, 50, 24)
          ..quadraticBezierTo(78, 24, 78, 52)
          ..lineTo(78, 88)
          ..quadraticBezierTo(71, 78, 64, 88)
          ..quadraticBezierTo(57, 97, 50, 88)
          ..quadraticBezierTo(43, 78, 36, 88)
          ..quadraticBezierTo(29, 97, 22, 88),
      _ => Path()..addOval(const Rect.fromLTRB(20, 24, 80, 80)),
    };
    if (a.character != 7) {
      c.drawPath(
        Path()
          ..moveTo(18, 104)
          ..quadraticBezierTo(20, 74, 50, 74)
          ..quadraticBezierTo(80, 74, 82, 104)
          ..close(),
        shade,
      );
    }
    c.drawPath(head, fill);

    _face(c, a.face);
    _accessory(c, a.accessory, color);
  }

  static void _face(Canvas c, int face) {
    final ink = _fill(AppColors.avatarInk);
    final line = _line(3);
    void eye(double x, [double r = 4]) {
      c
        ..drawCircle(Offset(x, 50), r, ink)
        ..drawCircle(
          Offset(x + r * 0.35, 50 - r * 0.35),
          r * 0.32,
          _fill(AppColors.avatarLight),
        );
    }

    void arc(double x, double y, double w, double h, {bool up = false}) =>
        c.drawArc(
          Rect.fromCenter(center: Offset(x, y), width: w, height: h),
          up ? pi : 0,
          pi,
          false,
          line,
        );

    switch (face) {
      case 1: // Grin
        eye(39);
        eye(61);
        c
          ..drawPath(
            Path()
              ..moveTo(38, 59)
              ..lineTo(62, 59)
              ..quadraticBezierTo(60, 72, 50, 72)
              ..quadraticBezierTo(40, 72, 38, 59),
            ink,
          )
          ..drawRect(
            const Rect.fromLTRB(41, 59, 59, 62),
            _fill(AppColors.avatarLight),
          );
      case 2: // Wink
        eye(39);
        arc(61, 51, 10, 6, up: true);
        arc(50, 60, 16, 10);
      case 3: // Sleepy
        arc(39, 49, 10, 6);
        arc(61, 49, 10, 6);
        c.drawOval(
          Rect.fromCenter(center: const Offset(50, 64), width: 7, height: 5),
          ink,
        );
      case 4: // Wow
        eye(39, 5.5);
        eye(61, 5.5);
        c.drawOval(
          Rect.fromCenter(center: const Offset(50, 66), width: 10, height: 12),
          ink,
        );
      case 5: // Cool
        c
          ..drawLine(const Offset(33, 45), const Offset(44, 47), line)
          ..drawLine(const Offset(56, 47), const Offset(67, 45), line);
        eye(39, 3.4);
        eye(61, 3.4);
        c.drawLine(const Offset(43, 64), const Offset(59, 61), line);
      case 6: // Tongue out
        eye(39);
        eye(61);
        c
          ..drawPath(
            Path()
              ..moveTo(46, 62)
              ..lineTo(56, 62)
              ..lineTo(56, 68)
              ..quadraticBezierTo(51, 76, 46, 68)
              ..close(),
            _fill(AppColors.avatarBlush),
          )
          ..drawLine(const Offset(41, 62), const Offset(60, 62), line);
      case 7: // Shy
        eye(39, 3.4);
        eye(61, 3.4);
        c
          ..drawCircle(const Offset(31, 58), 5, _fill(AppColors.avatarBlush))
          ..drawCircle(const Offset(69, 58), 5, _fill(AppColors.avatarBlush));
        arc(50, 60, 9, 6);
      default: // Smile
        eye(39);
        eye(61);
        arc(50, 59, 20, 14);
    }
  }

  static void _accessory(Canvas c, int accessory, Color body) {
    final party = AppColors.party;
    // Colors that stand out from the body.
    Color pick(int i) => party[i] == body ? party[(i + 2) % party.length] : party[i];
    switch (accessory) {
      case 1: // Headphones
        c.drawArc(
          const Rect.fromLTRB(17, 18, 83, 86),
          pi,
          pi,
          false,
          _line(5),
        );
        for (final x in [18.0, 82.0]) {
          c.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: Offset(x, 53), width: 12, height: 20),
              const Radius.circular(5),
            ),
            _fill(pick(1)),
          );
        }
      case 2: // Sunglasses
        for (final x in [38.0, 62.0]) {
          c.drawRRect(
            RRect.fromRectAndCorners(
              Rect.fromCenter(center: Offset(x, 50), width: 20, height: 14),
              topLeft: const Radius.circular(3),
              topRight: const Radius.circular(3),
              bottomLeft: const Radius.circular(8),
              bottomRight: const Radius.circular(8),
            ),
            _fill(AppColors.avatarInk),
          );
        }
        c
          ..drawLine(const Offset(24, 45), const Offset(76, 45), _line(3))
          ..drawLine(
            const Offset(33, 53),
            const Offset(38, 47),
            Paint()
              ..color = AppColors.avatarLight
              ..strokeWidth = 2
              ..strokeCap = StrokeCap.round,
          );
      case 3: // Party hat
        c
          ..drawPath(
            Path()
              ..moveTo(34, 31)
              ..lineTo(53, 0)
              ..lineTo(67, 31)
              ..quadraticBezierTo(50, 24, 34, 31),
            _fill(pick(1)),
          )
          ..drawCircle(const Offset(53, 3), 4, _fill(pick(2)))
          ..drawCircle(const Offset(47, 20), 2.6, _fill(pick(2)))
          ..drawCircle(const Offset(57, 24), 2.6, _fill(pick(3)));
      case 4: // Beanie
        c
          ..drawPath(
            Path()
              ..moveTo(22, 40)
              ..quadraticBezierTo(24, 12, 50, 12)
              ..quadraticBezierTo(76, 12, 78, 40)
              ..close(),
            _fill(pick(3)),
          )
          ..drawRRect(
            RRect.fromLTRBR(19, 32, 81, 42, const Radius.circular(5)),
            _fill(Color.lerp(pick(3), AppColors.avatarInk, 0.3)!),
          )
          ..drawCircle(
            const Offset(50, 11),
            5.5,
            _fill(AppColors.avatarLight),
          );
      case 5: // Bandana
        c
          ..drawPath(
            Path()
              ..moveTo(22, 41)
              ..quadraticBezierTo(50, 28, 78, 41)
              ..lineTo(77, 33)
              ..quadraticBezierTo(50, 14, 23, 33)
              ..close(),
            _fill(pick(5)),
          )
          ..drawPath(
            Path()
              ..moveTo(76, 36)
              ..lineTo(93, 30)
              ..lineTo(87, 38)
              ..lineTo(92, 47)
              ..close(),
            _fill(pick(5)),
          );
      case 6: // Glow necklace
        for (final (w, alpha) in [(9.0, 0.35), (4.0, 1.0)]) {
          c.drawArc(
            const Rect.fromLTRB(27, 60, 73, 90),
            0.15,
            pi - 0.3,
            false,
            Paint()
              ..color = pick(0).withValues(alpha: alpha)
              ..style = PaintingStyle.stroke
              ..strokeWidth = w
              ..strokeCap = StrokeCap.round,
          );
        }
      case 7: // Star face paint
        final star = Path();
        for (var i = 0; i < 10; i++) {
          final r = i.isEven ? 7.5 : 3.2;
          final t = -pi / 2 + i * pi / 5;
          final p = Offset(69 + cos(t) * r, 61 + sin(t) * r);
          i == 0 ? star.moveTo(p.dx, p.dy) : star.lineTo(p.dx, p.dy);
        }
        c.drawPath(star..close(), _fill(pick(2)));
    }
  }
}

/// Two avatars at a show together: shown on a profile until you've shared
/// photos.
class HangoutArt extends StatelessWidget {
  const HangoutArt({super.key, required this.left, required this.right});
  final AvatarCode left;
  final AvatarCode right;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 16 / 10,
    child: CustomPaint(painter: _HangoutPainter(left, right)),
  );
}

class _HangoutPainter extends CustomPainter {
  const _HangoutPainter(this.left, this.right);
  final AvatarCode left;
  final AvatarCode right;

  @override
  bool shouldRepaint(_HangoutPainter old) =>
      old.left != left || old.right != right;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..scale(size.width / 160, size.height / 100);
    const board = Rect.fromLTWH(0, 0, 160, 100);
    canvas.drawRect(
      board,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.showSkyTop, AppColors.showSkyBottom],
        ).createShader(board),
    );
    // Stage lights.
    final lights = [
      (20.0, 70.0, 0),
      (60.0, 30.0, 1),
      (100.0, 130.0, 3),
      (140.0, 90.0, 4),
    ];
    for (final (from, to, i) in lights) {
      canvas.drawPath(
        Path()
          ..moveTo(from - 1.5, 0)
          ..lineTo(from + 1.5, 0)
          ..lineTo(to + 16, 100)
          ..lineTo(to - 16, 100)
          ..close(),
        Paint()..color = AppColors.party[i].withValues(alpha: 0.2),
      );
    }
    // Stars and confetti, always in the same places.
    final r = Random(7);
    for (var i = 0; i < 26; i++) {
      canvas.drawCircle(
        Offset(r.nextDouble() * 160, r.nextDouble() * 58),
        0.6 + r.nextDouble() * 1.1,
        Paint()
          ..color = AppColors.party[i % AppColors.party.length].withValues(
            alpha: 0.85,
          ),
      );
    }
    // The crowd in front of the stage.
    final crowd = Paint()..color = AppColors.showCrowd;
    for (var i = 0; i < 13; i++) {
      final x = i * 13.5;
      final h = 74 + (i * 37 % 7);
      canvas
        ..drawCircle(Offset(x, h.toDouble()), 5.5, crowd)
        ..drawRect(Rect.fromLTRB(x - 8, h + 4, x + 8, 100), crowd);
    }
    // The two of you, leaning towards each other.
    for (final (who, x, tilt) in [(left, 26.0, 0.09), (right, 72.0, -0.09)]) {
      canvas
        ..save()
        ..translate(x, 34)
        ..scale(0.64)
        ..translate(50, 100)
        ..rotate(tilt)
        ..translate(-50, -100);
      AvatarPainter.drawCharacter(canvas, who);
      canvas.restore();
    }
    // Two music notes between you.
    final note = Paint()
      ..color = AppColors.avatarLight
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (final (x, y) in [(78.0, 26.0), (88.0, 17.0)]) {
      canvas
        ..drawOval(Rect.fromCenter(center: Offset(x, y), width: 5, height: 4), note)
        ..drawLine(Offset(x + 2.2, y), Offset(x + 2.2, y - 10), note)
        ..drawLine(Offset(x + 2.2, y - 10), Offset(x + 6, y - 8), note);
    }
    canvas.restore();
  }
}
