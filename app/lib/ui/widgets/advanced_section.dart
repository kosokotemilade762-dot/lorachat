import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';

/// "Advanced" fold-out (fix 1): settings a first-time user never needs (air
/// rate, TX power, radio test, node details) stay out of the way until tapped.
class AdvancedSection extends StatefulWidget {
  const AdvancedSection({super.key, required this.children});
  final List<Widget> children;

  @override
  State<AdvancedSection> createState() => _AdvancedSectionState();
}

class _AdvancedSectionState extends State<AdvancedSection> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final duration = AppMotion.adaptive(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppSizes.radius),
            onTap: () {
              AppHaptics.selection();
              setState(() => _open = !_open);
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: AppSizes.minTapTarget,
              ),
              child: Row(
                children: [
                  Icon(
                    AppIcons.advanced,
                    size: AppSizes.icon,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: AppSizes.gap),
                  Expanded(
                    child: Text(
                      'Advanced',
                      style: text.titleMedium?.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: duration,
                    curve: AppMotion.standard,
                    child: Icon(
                      AppIcons.expand,
                      size: AppSizes.icon,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: duration,
          curve: AppMotion.standard,
          alignment: Alignment.topCenter,
          child: _open
              ? Padding(
                  padding: const EdgeInsets.only(top: AppSizes.gap),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: widget.children,
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}
