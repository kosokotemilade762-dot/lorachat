import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'bubble_style.dart';

/// The small status glyph at the corner of an outgoing bubble:
/// queued = small faded arrow, handed to board = small arrow, on air = arrow, delivered = arrow rotates into a
/// check over a spring-expanding circle, failed = retry arrow in error color.
class DeliveryStatusIndicator extends StatefulWidget {
  const DeliveryStatusIndicator({super.key, required this.status});
  final DeliveryStatus status;

  static const size = 26.0;

  @override
  State<DeliveryStatusIndicator> createState() =>
      _DeliveryStatusIndicatorState();
}

class _DeliveryStatusIndicatorState extends State<DeliveryStatusIndicator>
    with SingleTickerProviderStateMixin {
  // Scale of the success circle behind the check (0 = hidden).
  late final AnimationController _bg = AnimationController.unbounded(
    vsync: this,
    value: widget.status == DeliveryStatus.delivered ? 1 : 0,
  );

  @override
  void didUpdateWidget(DeliveryStatusIndicator old) {
    super.didUpdateWidget(old);
    if (old.status == widget.status) return;
    final delivered = widget.status == DeliveryStatus.delivered;
    if (AppMotion.reduced(context)) {
      _bg.value = delivered ? 1 : 0;
    } else if (delivered) {
      _bg.animateWith(
        SpringSimulation(AppMotion.springBouncy, _bg.value, 1, 0),
      );
    } else {
      _bg.value = 0;
    }
  }

  @override
  void dispose() {
    _bg.dispose();
    super.dispose();
  }

  static String label(DeliveryStatus s) => switch (s) {
    DeliveryStatus.queued => 'Waiting for the board',
    DeliveryStatus.handed => 'With the board',
    DeliveryStatus.transmitted => 'On air',
    DeliveryStatus.delivered => 'Delivered',
    DeliveryStatus.failed => 'Not delivered',
  };

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.reduced(context);
    final s = widget.status;
    final (icon, color, key) = switch (s) {
      DeliveryStatus.queued ||
      DeliveryStatus.handed ||
      DeliveryStatus.transmitted => (
        AppIcons.send,
        BubbleStyle.of(context).text,
        'send',
      ),
      DeliveryStatus.delivered => (
        AppIcons.check,
        AppColors.textOnAccent,
        'check',
      ),
      DeliveryStatus.failed => (AppIcons.retry, AppColors.error, 'retry'),
    };

    return Semantics(
      label: label(s),
      child: SizedBox.square(
        dimension: DeliveryStatusIndicator.size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: _bg,
              builder: (context, _) => Transform.scale(
                scale: _bg.value.clamp(0.0, 2.0),
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.success,
                  ),
                ),
              ),
            ),
            AnimatedScale(
              scale: switch (s) {
                DeliveryStatus.queued => 0.7,
                DeliveryStatus.handed => 0.85,
                _ => 1.0,
              },
              duration: AppMotion.adaptive(context),
              curve: AppMotion.standard,
              child: AnimatedSwitcher(
                duration: AppMotion.adaptive(context),
                switchInCurve: AppMotion.emphasized,
                switchOutCurve: AppMotion.exit,
                transitionBuilder: (child, anim) => reduced
                    ? FadeTransition(opacity: anim, child: child)
                    : RotationTransition(
                        turns: Tween(begin: -0.25, end: 0.0).animate(anim),
                        child: ScaleTransition(scale: anim, child: child),
                      ),
                child: Icon(
                  icon,
                  key: ValueKey(key),
                  size: AppSizes.iconDense - 2,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
