import 'package:flutter/material.dart';

import '../../chat/chat_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';

/// "You may have missed messages · Get the last 5" under a group's header
/// (docs/design/missed-messages.md part D).
class CatchUpBar extends StatelessWidget {
  const CatchUpBar({super.key, required this.service, required this.room});
  final ChatService service;
  final String room;

  Future<void> _ask(BuildContext context) async {
    AppHaptics.selection();
    final messenger = ScaffoldMessenger.of(context);
    final error = await service.getLastMissed(room);
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<Map<String, CatchUp>>(
        valueListenable: service.catchUp,
        builder: (context, all, _) {
          final state = all[room];
          if (state == null) return const SizedBox.shrink();
          final text = Theme.of(context).textTheme;
          return Semantics(
            container: true,
            liveRegion: true,
            child: Row(
              children: [
                const SizedBox(width: AppSizes.pagePadding),
                Icon(
                  AppIcons.download,
                  size: AppSizes.iconDense,
                  color: AppColors.accent,
                ),
                const SizedBox(width: AppSizes.gap),
                Expanded(
                  child: Text(
                    switch (state) {
                      CatchUp.mayMiss => 'You may have missed messages',
                      CatchUp.asking => 'Asking…',
                      CatchUp.nothing => 'Nobody in range had more',
                    },
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                if (state == CatchUp.mayMiss)
                  TextButton(
                    onPressed: () => _ask(context),
                    child: const Text('Get the last 5'),
                  ),
                if (state == CatchUp.asking)
                  const SizedBox(height: AppSizes.minTapTarget)
                else
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => service.closeCatchUp(room),
                    constraints: const BoxConstraints.tightFor(
                      width: AppSizes.minTapTarget,
                      height: AppSizes.minTapTarget,
                    ),
                    icon: Icon(
                      AppIcons.close,
                      size: AppSizes.iconDense,
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          );
        },
      );
}
