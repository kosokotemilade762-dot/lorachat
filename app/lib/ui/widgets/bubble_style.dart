import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';

/// The colors inside one message bubble. Everything drawn in a bubble reads
/// them from here, so a custom bubble color stays readable (DECISIONS #90).
class BubbleStyle extends InheritedWidget {
  const BubbleStyle({
    super.key,
    required this.fill,
    required this.text,
    required this.dim,
    required this.accent,
    required this.quote,
    required super.child,
  });

  /// The theme's own bubbles.
  BubbleStyle.standard({
    super.key,
    required bool outgoing,
    required super.child,
  }) : fill = outgoing ? AppColors.bubbleOutgoing : AppColors.bubbleIncoming,
       text = AppColors.bubbleText,
       dim = outgoing ? AppColors.bubbleText : AppColors.textSecondary,
       accent = AppColors.accent,
       quote = outgoing ? AppColors.quoteOnOutgoing : AppColors.quoteOnIncoming;

  /// A bubble in a color the user picked.
  factory BubbleStyle.custom(Color fill, {Key? key, required Widget child}) {
    final on = AppColors.textOn(fill);
    return BubbleStyle(
      key: key,
      fill: fill,
      text: on,
      dim: on,
      accent: on,
      // Away from the text color, so quoted text reads even better.
      quote: Color.alphaBlend(
        (on.computeLuminance() > 0.5 ? AppColors.scrim : AppColors.glassEdge)
            .withValues(alpha: 0.22),
        fill,
      ),
      child: child,
    );
  }

  final Color fill;
  final Color text;

  /// Secondary lines (times, "2 min ago").
  final Color dim;

  /// Links, names, small actions.
  final Color accent;

  /// Behind a quoted message.
  final Color quote;

  static BubbleStyle of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BubbleStyle>() ??
      BubbleStyle.standard(outgoing: false, child: const SizedBox());

  @override
  bool updateShouldNotify(BubbleStyle old) =>
      old.fill != fill || old.text != text || old.accent != accent;
}
