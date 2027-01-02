import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/clock_tick.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';
import '../widgets/mascot_view.dart';
import '../widgets/person_avatar.dart';
import '../widgets/verified_badge.dart';
import 'contact_screen.dart';
import 'my_code_screen.dart';
import 'scan_screen.dart';

/// Everyone whose ANNOUNCE we've heard (trust on first use, PLAN.md §7.4).
/// Key-change warnings first, then contacts, then everyone else.
class PeopleScreen extends StatelessWidget {
  const PeopleScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    int rank(Peer p) => store.needsKeyCheck(p) && !p.blocked
        ? 0
        : store.isContact(p) && !p.blocked
        ? 1
        : p.blocked
        ? 3
        : 2;
    final people = store.peers
      ..sort((a, b) {
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : a.displayName.compareTo(b.displayName);
      });
    void openMyCode() =>
        Navigator.of(context).push(slideRoute<void>(const MyCodeScreen()));

    return GlassScaffoldBody(
      header: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSizes.pagePadding,
            12,
            AppSizes.gap,
            4,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'People',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              IconButton(
                tooltip: 'Scan a code',
                onPressed: () =>
                    Navigator.of(context)
                        .push(slideRoute<void>(const ScanScreen())),
                constraints: const BoxConstraints.tightFor(
                  width: AppSizes.minTapTarget,
                  height: AppSizes.minTapTarget,
                ),
                icon: Icon(
                  AppIcons.scan,
                  size: AppSizes.icon,
                  color: AppColors.textPrimary,
                ),
              ),
              IconButton(
                tooltip: 'My code',
                onPressed: openMyCode,
                constraints: const BoxConstraints.tightFor(
                  width: AppSizes.minTapTarget,
                  height: AppSizes.minTapTarget,
                ),
                icon: Icon(
                  AppIcons.qrCode,
                  size: AppSizes.icon,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      builder: (context, padding) => people.isEmpty
              ? Center(
                  child: EmptyState(
                    illustration: const MascotView(pose: MascotPose.waiting),
                    title: 'Nobody has announced themselves yet',
                    actionLabel: 'Show my code',
                    onAction: openMyCode,
                  ),
                )
              : ListView.separated(
                  padding:
                      padding +
                      const EdgeInsets.symmetric(horizontal: AppSizes.gap),
                  itemCount: people.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, i) => ClockTick(
                    builder: (_) => _PersonTile(peer: people[i]),
                  ),
                ),
    );
  }
}

class _PersonTile extends StatelessWidget {
  const _PersonTile({required this.peer});
  final Peer peer;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final now = context.watch<NodeLink>().now();
    final reduced = AppMotion.reduced(context);
    final warn = context.watch<ChatStore>().needsKeyCheck(peer);
    final heard = 'heard ${formatAgo(now.difference(peer.lastSeen))} ago';
    final subtitle = peer.blocked
        ? 'Blocked'
        : warn
        ? 'New key · verify before trusting'
        : peer.verified
        ? 'Verified · $heard'
        : '${boardLabel(peer.nodeId)} · $heard';

    return OpenContainer(
      transitionType: reduced
          ? ContainerTransitionType.fade
          : ContainerTransitionType.fadeThrough,
      transitionDuration: reduced ? AppMotion.fast : AppMotion.slow,
      closedElevation: 0,
      openElevation: 0,
      closedColor: AppColors.background,
      openColor: AppColors.background,
      middleColor: AppColors.background,
      closedShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSizes.radius),
      ),
      openBuilder: (context, _) => ContactScreen(userId: peer.userId),
      closedBuilder: (context, open) => Material(
        type: MaterialType.transparency,
        child: ListTile(
          onTap: open,
          minTileHeight: 72,
          contentPadding: const EdgeInsets.symmetric(horizontal: AppSizes.gap),
          leading: warn
              ? CircleAvatar(
                  radius: AppSizes.avatar / 2,
                  backgroundColor: AppColors.warningSurface,
                  child: Icon(
                    AppIcons.keyChanged,
                    size: AppSizes.icon,
                    color: AppColors.warning,
                  ),
                )
              : PersonAvatar(userId: peer.userId),
          title: PersonName(
            name: peer.displayName,
            verified: peer.verified,
            style: text.titleMedium,
          ),
          subtitle: Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodyMedium?.copyWith(
              color: warn ? AppColors.warning : AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
