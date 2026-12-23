import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';

/// 4 LoRa signal bars that glide between levels, never jump (UI_GUIDELINES.md §1).
class SignalBars extends StatelessWidget {
  const SignalBars({super.key, required this.level});

  /// 0..4
  final int level;

  static Color colorFor(double level) {
    if (level >= 2.5) return AppColors.signalStrong;
    if (level >= 1.5) return AppColors.signalMedium;
    if (level >= 0.5) return AppColors.signalWeak;
    return AppColors.signalNone;
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'LoRa signal $level of 4',
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: level.toDouble()),
        duration: AppMotion.reduced(context) ? AppMotion.fast : AppMotion.slow,
        curve: AppMotion.standard,
        builder: (context, value, _) => CustomPaint(
          size: const Size(
            AppSizes.signalBarWidth * 4 + 3 * 3,
            AppSizes.signalBarMaxHeight,
          ),
          painter: _BarsPainter(value),
        ),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.level);
  final double level;

  @override
  void paint(Canvas canvas, Size size) {
    const gap = 3.0;
    final on = SignalBars.colorFor(level);
    for (var i = 0; i < 4; i++) {
      final fill = (level - i).clamp(0.0, 1.0);
      final h = size.height * (0.35 + 0.65 * (i / 3));
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          i * (AppSizes.signalBarWidth + gap),
          size.height - h,
          AppSizes.signalBarWidth,
          h,
        ),
        const Radius.circular(1.5),
      );
      canvas.drawRRect(
        rect,
        Paint()..color = Color.lerp(AppColors.signalNone, on, fill)!,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.level != level;
}
