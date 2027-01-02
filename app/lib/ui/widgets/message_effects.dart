import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../protocol/payloads.dart' show MessageEffect;
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'bubble_style.dart';

// Message effects (DECISIONS #91). Nothing here ever flashes: shapes move and
// fade, so it stays far below 3 flashes per second.

/// Plays a bubble's own effect (slam, loud, gentle) once when [play] is true
/// as it first shows, and again whenever [replay] goes up.
class BubbleEffect extends StatefulWidget {
  const BubbleEffect({
    super.key,
    required this.effect,
    required this.play,
    required this.outgoing,
    required this.child,
    this.replay = 0,
    this.onPlayed,
  });
  final MessageEffect effect;
  final bool play;
  final int replay;
  final bool outgoing;
  final VoidCallback? onPlayed;
  final Widget child;

  @override
  State<BubbleEffect> createState() => _BubbleEffectState();
}

class _BubbleEffectState extends State<BubbleEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.effect == MessageEffect.gentle
        ? AppMotion.effectGentle
        : AppMotion.effectBubble,
    value: 1,
  );

  @override
  void initState() {
    super.initState();
    if (!widget.play || widget.effect == MessageEffect.hidden) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start(onStarted: widget.onPlayed);
    });
  }

  @override
  void didUpdateWidget(BubbleEffect old) {
    super.didUpdateWidget(old);
    if (widget.replay == old.replay) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  /// [onStarted] runs once it really plays: it may have to wait its turn.
  void _start({VoidCallback? onStarted}) {
    if (!widget.effect.fullScreen) {
      _c.forward(from: 0);
    } else if (!showScreenEffect(context, widget.effect)) {
      if (_waiting.length >= _maxWaiting) return; // plays next time instead
      _waiting.add(() {
        if (!mounted) return false;
        _start(onStarted: onStarted);
        return true;
      });
      return;
    }
    AppHaptics.effect(widget.effect);
    onStarted?.call();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.effect == MessageEffect.none) return widget.child;
    final reduced = AppMotion.reduced(context);
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final t = _c.value;
        if (t >= 1) return child!;
        if (reduced) return Opacity(opacity: t, child: child);
        final (scale, opacity, dx) = switch (widget.effect) {
          // Comes down big and lands with a short shake.
          MessageEffect.slam => (
            t < 0.35 ? 2.4 - 1.4 * AppMotion.exit.transform(t / 0.35) : 1.0,
            (t / 0.2).clamp(0.0, 1.0),
            t < 0.35 ? 0.0 : sin(t * pi * 14) * 6 * (1 - t),
          ),
          // Swells and wobbles.
          MessageEffect.loud => (
            1 + 0.35 * sin(t * pi),
            1.0,
            sin(t * pi * 10) * 5 * (1 - t),
          ),
          // Fades in slowly and small.
          MessageEffect.gentle => (
            0.82 + 0.18 * AppMotion.standard.transform(t),
            AppMotion.standard.transform(t),
            0.0,
          ),
          _ => (1.0, 1.0, 0.0),
        };
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(dx, 0),
            child: Transform.scale(
              scale: scale,
              alignment: widget.outgoing
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// Text blurred until it's tapped.
class HiddenText extends StatelessWidget {
  const HiddenText({super.key, required this.child, required this.onReveal});
  final Widget child;
  final VoidCallback? onReveal;

  static const _blur = 9.0;

  @override
  Widget build(BuildContext context) {
    final style = BubbleStyle.of(context);
    return Semantics(
      button: true,
      label: 'Hidden message. Tap to see it',
      excludeSemantics: true,
      onTap: onReveal,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onReveal,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTapTarget),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRect(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: _blur, sigmaY: _blur),
                  child: child,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    AppIcons.hide,
                    size: AppSizes.iconDense,
                    color: style.accent,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Tap to see',
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: style.accent,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

OverlayEntry? _screenEffect;

/// Effects that wait for the running one; each says whether it started.
final List<bool Function()> _waiting = [];
const _maxWaiting = 2;

/// Confetti, fireworks or lasers over the whole screen. Touches go through it.
/// One at a time: returns false when another one is still running. With reduced
/// motion the screen only tints and fades.
bool showScreenEffect(BuildContext context, MessageEffect effect) {
  if (_screenEffect != null) return false;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return true;
  // Read now: the chat may be closed while it still plays.
  final reduced = AppMotion.reduced(context);
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Positioned.fill(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: _ScreenEffect(
            effect: effect,
            reduced: reduced,
            onDone: () {
              if (_screenEffect != entry) return;
              _screenEffect = null;
              entry.remove();
              while (_waiting.isNotEmpty && !_waiting.removeAt(0)()) {}
            },
          ),
        ),
      ),
    ),
  );
  _screenEffect = entry;
  overlay.insert(entry);
  return true;
}

class _ScreenEffect extends StatefulWidget {
  const _ScreenEffect({
    required this.effect,
    required this.reduced,
    required this.onDone,
  });
  final MessageEffect effect;
  final bool reduced;
  final VoidCallback onDone;

  @override
  State<_ScreenEffect> createState() => _ScreenEffectState();
}

class _ScreenEffectState extends State<_ScreenEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(
          vsync: this,
          duration: widget.reduced
              ? AppMotion.effectReduced
              : AppMotion.effectScreen,
        )
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) widget.onDone();
        })
        ..forward();

  @override
  void dispose() {
    _c.dispose();
    if (_screenEffect != null) {
      // The whole app went away while it played.
      WidgetsBinding.instance.addPostFrameCallback((_) => _screenEffect = null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: widget.reduced
        ? _TintPainter(_c)
        : switch (widget.effect) {
            MessageEffect.fireworks => _FireworksPainter(_c),
            MessageEffect.lasers => _LasersPainter(_c),
            _ => _ConfettiPainter(_c),
          },
  );
}

/// Fades the ends so nothing appears or stops suddenly.
double _envelope(double t) =>
    (t / 0.1).clamp(0.0, 1.0) * ((1 - t) / 0.25).clamp(0.0, 1.0);

class _TintPainter extends CustomPainter {
  _TintPainter(this.t) : super(repaint: t);
  final Animation<double> t;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(
    Offset.zero & size,
    Paint()
      ..color = AppColors.accent.withValues(alpha: 0.25 * sin(t.value * pi)),
  );

  @override
  bool shouldRepaint(_TintPainter old) => false;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter(this.t) : super(repaint: t);
  final Animation<double> t;

  static final _pieces = List.generate(110, (i) {
    final r = Random(i);
    return (
      x: r.nextDouble(),
      delay: r.nextDouble() * 0.35,
      sway: (r.nextDouble() - 0.5) * 0.16,
      spin: (r.nextDouble() - 0.5) * 18,
      size: 6 + r.nextDouble() * 7,
      color: i % AppColors.party.length,
    );
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (final p in _pieces) {
      final k = ((t.value - p.delay) / (1 - 0.35)).clamp(0.0, 1.0);
      if (k <= 0 || k >= 1) continue;
      final x = (p.x + p.sway * sin(k * pi * 3)) * size.width;
      final y = -20 + (size.height + 40) * k * (0.6 + 0.4 * k);
      canvas
        ..save()
        ..translate(x, y)
        ..rotate(p.spin * k);
      paint.color = AppColors.party[p.color];
      canvas
        ..drawRect(
          Rect.fromCenter(
            center: Offset.zero,
            width: p.size,
            height: p.size * 0.6 * cos(k * p.spin).abs() + 1,
          ),
          paint,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => false;
}

class _FireworksPainter extends CustomPainter {
  _FireworksPainter(this.t) : super(repaint: t);
  final Animation<double> t;

  static const _bursts = [
    (0.3, 0.3, 0.0),
    (0.7, 0.22, 0.2),
    (0.5, 0.42, 0.4),
    (0.25, 0.2, 0.55),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (var b = 0; b < _bursts.length; b++) {
      final (bx, by, start) = _bursts[b];
      final k = (t.value - start) / 0.45;
      if (k <= 0 || k >= 1) continue;
      final center = Offset(bx * size.width, by * size.height);
      final color = AppColors.party[b % AppColors.party.length];
      // A rocket first, then the burst.
      if (k < 0.25) {
        final up = k / 0.25;
        final y = size.height + (center.dy - size.height) * up;
        paint
          ..strokeWidth = 3
          ..color = color.withValues(alpha: up);
        canvas.drawLine(
          Offset(center.dx, y),
          Offset(center.dx, y + 26),
          paint,
        );
        continue;
      }
      final e = AppMotion.standard.transform((k - 0.25) / 0.75);
      final fade = 1 - (k - 0.25) / 0.75;
      for (var i = 0; i < 26; i++) {
        final a = i / 26 * 2 * pi;
        final reach = size.shortestSide * (i.isEven ? 0.36 : 0.24) * e;
        final p =
            center +
            Offset(cos(a) * reach, sin(a) * reach + 60 * e * e);
        paint.color = (i.isEven ? color : AppColors.party.last).withValues(
          alpha: fade.clamp(0.0, 1.0),
        );
        canvas.drawCircle(p, 3.2 * fade + 0.8, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_FireworksPainter old) => false;
}

class _LasersPainter extends CustomPainter {
  _LasersPainter(this.t) : super(repaint: t);
  final Animation<double> t;

  @override
  void paint(Canvas canvas, Size size) {
    final v = t.value;
    final alpha = _envelope(v);
    final reach = size.longestSide * 1.5;
    for (var i = 0; i < 6; i++) {
      final left = i.isEven;
      final origin = Offset(left ? 0 : size.width, size.height * 1.02);
      // Slow sweeps, never on/off.
      final sweep = sin(v * pi * 2 + i * 1.1) * 0.5;
      final a = -pi / 2 + (left ? 1 : -1) * (0.45 + i * 0.12 + sweep * 0.6);
      final end = origin + Offset(cos(a), sin(a)) * reach;
      final color = AppColors.party[i % AppColors.party.length];
      canvas
        ..drawLine(
          origin,
          end,
          Paint()
            ..strokeWidth = 14
            ..color = color.withValues(alpha: 0.18 * alpha),
        )
        ..drawLine(
          origin,
          end,
          Paint()
            ..strokeWidth = 3
            ..color = color.withValues(alpha: 0.85 * alpha),
        );
    }
  }

  @override
  bool shouldRepaint(_LasersPainter old) => false;
}
