import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';

/// Warning card for PLAN.md §7.4: a known nickname or board now uses a
/// different key. Shown on the contact screen and in the DM thread.
class KeyChangeBanner extends StatelessWidget {
  const KeyChangeBanner({
    super.key,
    required this.title,
    required this.body,
    required this.actions,
  });
  final String title;
  final String body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.symmetric(
          horizontal: AppSizes.pagePadding,
          vertical: AppSizes.gap,
        ),
        padding: const EdgeInsets.fromLTRB(
          AppSizes.gapLarge,
          AppSizes.gapLarge,
          AppSizes.gap,
          AppSizes.gap,
        ),
        decoration: BoxDecoration(
          color: AppColors.warningSurface,
          borderRadius: BorderRadius.circular(AppSizes.radius),
          border: Border.all(color: AppColors.warning),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  AppIcons.keyChanged,
                  size: AppSizes.icon,
                  color: AppColors.warning,
                ),
                const SizedBox(width: AppSizes.gap + 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: text.titleMedium?.copyWith(
                          color: AppColors.warning,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        body,
                        style: text.bodyMedium?.copyWith(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(spacing: AppSizes.gap, children: actions),
            ),
          ],
        ),
      ),
    );
  }
}
