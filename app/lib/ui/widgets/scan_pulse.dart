import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_motion.dart';

/// Concentric radio-wave rings pulsing outward from [child] while [active]
/// (UI_GUIDELINES.md §1 Pairing). Reduced motion: two static faint rings.
class ScanPulse extends StatefulWidget {
  const ScanPulse({
    super.key,
    required this.child,
    this.active = true,
    this.extent = 260,
  });
  final Widget child;
  final bool active;
  final double extent;

  @override
  State<ScanPulse> createState() => _ScanPulseState();
}

class _ScanPulseState extends State<ScanPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: AppMotion.scanPulse,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(ScanPulse old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final run = widget.active && !AppMotion.reduced(context);
    if (run && !_c.isAnimating) _c.repeat();
    if (!run && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.reduced(context);
    return SizedBox.square(
      dimension: widget.extent,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) => CustomPaint(
          painter: _RingsPainter(
            _c.value,
            active: widget.active,
            reduced: reduced,
          ),
          child: child,
        ),
        child: Center(child: widget.child),
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  _RingsPainter(this.t, {required this.active, required this.reduced});
  final double t;
  final bool active;
  final bool reduced;

  static const rings = 3;

  @override
  void paint(Canvas canvas, Size size) {
    if (!active) return;
    final c = size.center(Offset.zero);
    final maxR = size.shortestSide / 2;
    final minR = maxR * 0.45;
    for (var i = 0; i < rings; i++) {
      final phase = reduced ? (i + 1) / (rings + 1) : (t + i / rings) % 1.0;
      final r = minR + (maxR - minR) * phase;
      final alpha = reduced ? 0.18 : 0.55 * (1 - phase);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = AppColors.scanRing.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) =>
      old.t != t || old.active != active || old.reduced != reduced;
}
