import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';

/// Every empty/error state: illustration + one friendly line + optional action
/// (UI_GUIDELINES.md §2). Never show bare "No data" text.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.illustration,
    required this.title,
    this.actionLabel,
    this.onAction,
    this.compact = false,
  }) : assert((actionLabel == null) == (onAction == null));

  final Widget illustration;
  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Smaller layout for cards (e.g. the low-battery notice).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // Scrolls when there's little room (the keyboard, a card above it).
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSizes.pagePadding),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          illustration,
          SizedBox(
            height: compact ? AppSizes.gap : AppSizes.gapLarge + AppSizes.gap,
          ),
          Text(
            title,
            textAlign: TextAlign.center,
            style: (compact ? text.titleMedium : text.titleLarge)?.copyWith(
              color: AppColors.textPrimary,
            ),
          ),
          if (actionLabel != null) ...[
            const SizedBox(height: AppSizes.gapLarge + AppSizes.gap),
            FilledButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}
