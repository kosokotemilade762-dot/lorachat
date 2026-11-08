import 'dart:math';

import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';

/// Mascot poses (UI_GUIDELINES.md §2).
enum MascotPose { searching, waiting, lost, sleepy, celebrating }

/// The single swap point for mascot art. Today: a placeholder Phosphor icon in a
/// circle. Later: a Rive state machine whose inputs are driven by [pose], with no
/// changes needed in screens.
class MascotView extends StatefulWidget {
  const MascotView({
    super.key,
    required this.pose,
    this.size = AppSizes.mascot,
    this.wiggle = false,
  });

  final MascotPose pose;
  final double size;

  /// Antenna wiggle (scanning). Ignored under reduced motion.
  final bool wiggle;

  @override
  State<MascotView> createState() => _MascotViewState();
}

class _MascotViewState extends State<MascotView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _wiggle = AnimationController(
    vsync: this,
    duration: AppMotion.wiggle,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWiggle();
  }

  @override
  void didUpdateWidget(MascotView old) {
    super.didUpdateWidget(old);
    _syncWiggle();
  }

  void _syncWiggle() {
    final on = widget.wiggle && !AppMotion.reduced(context);
    if (on && !_wiggle.isAnimating) {
      _wiggle.repeat();
    } else if (!on && _wiggle.isAnimating) {
      _wiggle.stop();
      _wiggle.value = 0;
    }
  }

  @override
  void dispose() {
    _wiggle.dispose();
    super.dispose();
  }

  static (IconData, Color) _art(MascotPose p) => switch (p) {
    MascotPose.searching => (AppIcons.mascotSearching, AppColors.accent),
    MascotPose.waiting => (AppIcons.mascotWaiting, AppColors.textSecondary),
    MascotPose.lost => (AppIcons.mascotLost, AppColors.warning),
    MascotPose.sleepy => (AppIcons.mascotSleepy, AppColors.warning),
    MascotPose.celebrating => (AppIcons.mascotCelebrating, AppColors.success),
  };

  @override
  Widget build(BuildContext context) {
    final (icon, color) = _art(widget.pose);
    return Semantics(
      label: 'Mascot, ${widget.pose.name}',
      child: AnimatedBuilder(
        animation: _wiggle,
        builder: (context, child) => Transform.rotate(
          angle: sin(_wiggle.value * 2 * pi) * 0.14,
          child: child,
        ),
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: AppColors.surfaceRaised,
            border: Border.all(color: color, width: 2),
          ),
          child: Icon(icon, size: widget.size * 0.5, color: color),
        ),
      ),
    );
  }
}
