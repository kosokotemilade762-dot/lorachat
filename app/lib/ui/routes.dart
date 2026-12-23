import 'package:animations/animations.dart';
import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_motion.dart';

/// Horizontal shared-axis slide for drill-down screens (UI_GUIDELINES.md §1).
/// With reduce-motion on it becomes a short fade.
Route<T> slideRoute<T>(Widget screen) => PageRouteBuilder<T>(
  transitionDuration: AppMotion.slow,
  reverseTransitionDuration: AppMotion.slow,
  pageBuilder: (_, _, _) => screen,
  transitionsBuilder: (context, primary, secondary, child) {
    if (AppMotion.reduced(context)) {
      return FadeTransition(opacity: primary, child: child);
    }
    return SharedAxisTransition(
      animation: primary,
      secondaryAnimation: secondary,
      transitionType: SharedAxisTransitionType.horizontal,
      fillColor: AppColors.background,
      child: child,
    );
  },
);
