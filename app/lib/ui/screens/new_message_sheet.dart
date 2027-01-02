import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/person_avatar.dart';
import '../widgets/verified_badge.dart';
import 'join_room_sheet.dart';
import 'scan_screen.dart';
import 'thread_screen.dart';

/// Make or join a group, or pick a nearby person and open the thread.
Future<void> showNewMessageSheet(BuildContext context) =>
    showGlassSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _NewMessageSheet(),
    );

class _NewMessageSheet extends StatelessWidget {
  const _NewMessageSheet();

  void _open(BuildContext context, String conversationId) {
    AppHaptics.selection();
    final nav = Navigator.of(context);
    nav.pop();
    nav.push(
      slideRoute<void>(ThreadScreen(conversationId: conversationId)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final service = context.read<ChatService>();
    final link = context.watch<NodeLink>();
    final text = Theme.of(context).textTheme;
    final now = link.now();
    final peers = store.peers.where((p) => !p.blocked).toList();

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: AppSizes.gapLarge),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pagePadding,
                0,
                AppSizes.pagePadding,
                8,
              ),
              child: Text('New message', style: text.titleLarge),
            ),
            ListTile(
              minTileHeight: 64,
              leading: Icon(
                AppIcons.lock,
                size: AppSizes.icon,
                color: AppColors.accent,
              ),
              title: Text('Join or create a room', style: text.titleMedium),
              subtitle: Text(
                'Private rooms need a password',
                style: text.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              onTap: () {
                Navigator.of(context).pop();
                showJoinRoomSheet(context);
              },
            ),
            ListTile(
              minTileHeight: 64,
              leading: Icon(
                AppIcons.scan,
                size: AppSizes.icon,
                color: AppColors.accent,
              ),
              title: Text('Scan an invite', style: text.titleMedium),
              subtitle: Text(
                "The QR code on a friend's phone",
                style: text.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              onTap: () {
                final nav = Navigator.of(context);
                nav.pop();
                nav.push(slideRoute<void>(const ScanScreen()));
              },
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pagePadding,
                12,
                AppSizes.pagePadding,
                4,
              ),
              child: Text(
                'People nearby',
                style: text.labelLarge?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            if (peers.isEmpty)
              const EmptyState(
                compact: true,
                illustration: MascotView(pose: MascotPose.waiting, size: 72),
                title: 'Nobody has announced themselves yet',
              )
            else
              for (final p in peers)
                ListTile(
                  minTileHeight: 64,
                  leading: PersonAvatar(userId: p.userId, size: 40),
                  title: PersonName(
                    name: p.displayName,
                    verified: p.verified,
                    style: text.titleMedium,
                  ),
                  subtitle: Text(
                    '${boardLabel(p.nodeId)} · heard ${formatAgo(now.difference(p.lastSeen))} ago'
                    '${p.rssi == null ? '' : ' · ${p.rssi} dBm'}',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  onTap: () => _open(context, service.openDirect(p)),
                ),
          ],
        ),
      ),
    );
  }
}
