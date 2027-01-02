import 'dart:math';

import 'package:flutter/material.dart';

import '../../mood/mood.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_motion.dart';
import 'mood_symbol.dart';

/// When a ring moves. Chat lists only use [onChange] (DECISIONS #140).
enum RingMotion {
  /// Still; one turn when the mood changes. Chat lists.
  onChange,

  /// One turn when it appears and when the mood changes. Chat header.
  once,

  /// Keeps swirling. Only for one big picture, like the picker or a profile.
  always,
}

/// A liquid glow with a small symbol, around the picture of somebody who has a
/// [mood]. Takes up exactly the room of [child]: the ring is painted around it,
/// so a list doesn't move when a mood comes or goes.
class MoodRing extends StatefulWidget {
  const MoodRing({
    super.key,
    required this.mood,
    required this.size,
    required this.child,
    this.motion = RingMotion.onChange,
    this.strength = 1,
  });
  final Mood? mood;

  /// Of the round picture in [child].
  final double size;
  final Widget child;
  final RingMotion motion;

  /// 1 is fresh; lower is dimmer. The symbol stays readable.
  final double strength;

  @override
  State<MoodRing> createState() => _MoodRingState();
}

class _MoodRingState extends State<MoodRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(play: !_started && widget.motion == RingMotion.once);
    _started = true;
  }

  @override
  void didUpdateWidget(MoodRing old) {
    super.didUpdateWidget(old);
    final changed = old.mood != widget.mood;
    if (changed || old.motion != widget.motion) {
      _sync(play: changed, restart: true);
    }
  }

  void _sync({required bool play, bool restart = false}) {
    final mood = widget.mood;
    if (mood == null || AppMotion.reduced(context)) {
      _c
        ..stop()
        ..value = 0;
      return;
    }
    final turn = AppMotion.ring(mood.symbol).turn;
    if (widget.motion == RingMotion.always) {
      if (restart || !_c.isAnimating) _c.repeat(period: turn);
    } else if (play) {
      _c
        ..duration = AppMotion.ringOnce
        ..forward(from: 0);
    } else if (restart) {
      _c
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mood = widget.mood;
    return Semantics(
      label: mood == null ? null : 'Mood: ${mood.label}',
      child: RepaintBoundary(
        child: CustomPaint(
          painter: mood == null
              ? null
              : _RingPainter(_c, mood, widget.strength, AppColors.palette),
          foregroundPainter: mood == null
              ? null
              : _BadgePainter(mood, AppColors.palette),
          child: SizedBox.square(dimension: widget.size, child: widget.child),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.turn, this.mood, this.strength, this.palette)
    : super(repaint: turn);
  final Animation<double> turn;
  final Mood mood;
  final double strength;

  /// Kept to repaint when dark and light mode change.
  final AppPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final style = AppMotion.ring(mood.symbol);
    final color = palette.moods[mood.color.index];
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final t = turn.value * 2 * pi * (style.backwards ? -1 : 1);
    final swell = 0.5 + 0.5 * sin(turn.value * 2 * pi * style.swells);
    final wave = radius * 0.05 * style.height;
    final alpha = 0.3 + 0.7 * strength.clamp(0.0, 1.0);

    // Two layers of waves that run against each other look like liquid. Whole
    // numbers of waves and turns, so the end of a turn meets its start.
    Path blob(double base, double phase) {
      final path = Path();
      const steps = 180;
      for (var i = 0; i < steps; i++) {
        final a = i / steps * 2 * pi;
        final r =
            base +
            wave * sin(a * style.waves + t + phase) +
            wave * 0.6 * sin(a * (style.waves + 1) - t + phase);
        final p = center + Offset(cos(a), sin(a)) * r;
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      return path..close();
    }

    final bounds = Rect.fromCircle(center: center, radius: radius * 1.25);
    final sweep = SweepGradient(
      transform: GradientRotation(t),
      colors: [
        color.withValues(alpha: alpha),
        color.withValues(alpha: alpha * 0.55),
        color.withValues(alpha: alpha),
        color.withValues(alpha: alpha * 0.55),
        color.withValues(alpha: alpha),
      ],
    ).createShader(bounds);
    final width = max(2.0, radius * 0.07);
    canvas
      ..drawPath(
        blob(radius * 1.08, pi / 2),
        Paint()
          ..color = color.withValues(alpha: alpha * (0.3 + 0.15 * swell))
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * 2
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.08),
      )
      ..drawPath(
        blob(radius * 1.07, 0),
        Paint()
          ..shader = sweep
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = width,
      );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.mood != mood || old.strength != strength || old.palette != palette;
}

class _BadgePainter extends CustomPainter {
  const _BadgePainter(this.mood, this.palette);
  final Mood mood;
  final AppPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final color = palette.moods[mood.color.index];
    final r = max(8.0, size.shortestSide * 0.15);
    // On the edge of the picture, at the lower right.
    final center =
        size.center(Offset.zero) +
        Offset(cos(pi / 4), sin(pi / 4)) * (size.shortestSide / 2);
    canvas
      ..drawCircle(center, r + 1.5, Paint()..color = palette.background)
      ..drawCircle(center, r, Paint()..color = color);
    paintMoodSymbol(
      canvas,
      Rect.fromCircle(center: center, radius: r * 0.7),
      mood.symbol,
      AppColors.textOn(color),
    );
  }

  @override
  bool shouldRepaint(_BadgePainter old) =>
      old.mood != mood || old.palette != palette;
}
