import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_motion.dart';
import 'empty_state.dart';
import 'mascot_view.dart';

/// "You're on the air": shown once, the first time a message succeeds (onboarding).
class CelebrationOverlay extends StatelessWidget {
  const CelebrationOverlay({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.reduced(context);
    Widget card = Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(28),
      child: const EmptyState(
        illustration: MascotView(pose: MascotPose.celebrating),
        title: "You're on the air",
      ),
    );
    card = reduced
        ? card.animate().fadeIn(duration: AppMotion.fast)
        : card
              .animate()
              .fadeIn(duration: AppMotion.normal)
              .scale(
                begin: const Offset(0.8, 0.8),
                curve: AppMotion.emphasized,
                duration: AppMotion.slow,
              );

    return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onDone,
          child: Container(
            color: AppColors.scrim,
            alignment: Alignment.center,
            child: card,
          ),
        )
        .animate(onComplete: (_) => onDone())
        .fadeIn(duration: AppMotion.fast)
        .then(delay: AppMotion.celebration)
        .fadeOut(duration: AppMotion.normal);
  }
}
