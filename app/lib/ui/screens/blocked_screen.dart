import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/screen_header.dart';

/// Settings → Blocked people (DECISIONS #89).
class BlockedScreen extends StatelessWidget {
  const BlockedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final text = Theme.of(context).textTheme;
    final people = store.blockedPeers;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'Blocked people'),
            Expanded(
              child: people.isEmpty
                  ? const Center(
                      child: EmptyState(
                        illustration: MascotView(pose: MascotPose.waiting),
                        title: "You haven't blocked anyone",
                      ),
                    )
                  : ListView(
                      children: [
                        for (final p in people)
                          ListTile(
                            minTileHeight: 60,
                            leading: Icon(
                              AppIcons.block,
                              size: AppSizes.icon,
                              color: AppColors.textSecondary,
                            ),
                            title: Text(p.displayName, style: text.bodyLarge),
                            trailing: TextButton(
                              onPressed: () {
                                AppHaptics.selection();
                                store.setBlocked(p.userId, false);
                              },
                              child: const Text('Unblock'),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.all(AppSizes.pagePadding),
                          child: Text(
                            'Someone who resets their identity counts as a new '
                            'person, so you have to block them again.',
                            style: text.bodyMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
