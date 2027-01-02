import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';

/// Press and hold for [AppMotion.sosHold] to send an SOS. A ring fills while
/// you hold, with a haptic tick each second; letting go early cancels.
class SosButton extends StatefulWidget {
  const SosButton({super.key, required this.onTriggered});
  final VoidCallback onTriggered;

  @override
  State<SosButton> createState() => _SosButtonState();
}

class _SosButtonState extends State<SosButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: AppMotion.sosHold,
    // "Remove animations" shortens animations 20x: without this, a tap
    // would be enough to send an SOS.
    animationBehavior: AnimationBehavior.preserve,
  )..addListener(_onTick);
  int _ticks = 0;

  void _onTick() {
    final secs = AppMotion.sosHold.inSeconds;
    final t = (_hold.value * secs).floor();
    if (_hold.status == AnimationStatus.forward && t > _ticks && t < secs) {
      _ticks = t;
      AppHaptics.sosTick();
    }
    if (_hold.isCompleted) {
      _hold.reset();
      _ticks = 0;
      AppHaptics.sosSent();
      widget.onTriggered();
    }
  }

  void _down() {
    _ticks = 0;
    AppHaptics.sosTick();
    _hold.forward(from: 0);
  }

  void _up() {
    if (_hold.isAnimating) _hold.animateBack(0, duration: AppMotion.fast);
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      label:
          'SOS. Press and hold for 3 seconds to ask for help',
      onLongPress: widget.onTriggered,
      child: GestureDetector(
        onTapDown: (_) => _down(),
        onTapUp: (_) => _up(),
        onTapCancel: _up,
        child: AnimatedBuilder(
          animation: _hold,
          builder: (context, _) => SizedBox.square(
            dimension: AppSizes.sosButton,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: CircularProgressIndicator(
                    value: _hold.value,
                    strokeWidth: 6,
                    color: AppColors.onSos,
                    backgroundColor: AppColors.sosSurface,
                  ),
                ),
                Container(
                  width: AppSizes.sosButton - 14,
                  height: AppSizes.sosButton - 14,
                  decoration: const BoxDecoration(
                    color: AppColors.sos,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        AppIcons.sos,
                        size: AppSizes.icon,
                        color: AppColors.onSos,
                      ),
                      Text(
                        _hold.value > 0
                            ? '${(AppMotion.sosHold.inSeconds * (1 - _hold.value)).ceil()}'
                            : 'SOS',
                        style: text.titleMedium?.copyWith(
                          color: AppColors.onSos,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
