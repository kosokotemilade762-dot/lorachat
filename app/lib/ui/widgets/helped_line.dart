import 'package:flutter/material.dart';

import '../../link/helped.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import 'clock_tick.dart';

/// "You helped pass on 12 messages today". Nothing until there is one.
class HelpedLine extends StatelessWidget {
  const HelpedLine({super.key, required this.helped});
  final Helped? helped;

  @override
  Widget build(BuildContext context) {
    final helped = this.helped;
    if (helped == null) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    // The tick is for midnight.
    return ClockTick(
      builder: (_) => ListenableBuilder(
        listenable: helped,
        builder: (context, _) {
          final n = helped.today;
          if (n == 0) return const SizedBox.shrink();
          return ListTile(
            leading: Icon(AppIcons.users, size: AppSizes.icon),
            title: Text(
              'You helped pass on $n ${n == 1 ? 'message' : 'messages'} today',
              style: text.bodyLarge,
            ),
            subtitle: Text(
              'Counted by your phone, without names. What your board relays by '
              "itself isn't included.",
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
          );
        },
      ),
    );
  }
}
