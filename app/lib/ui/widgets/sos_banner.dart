import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../geo/geo.dart';
import '../../location/location_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../routes.dart';
import '../screens/find_screen.dart';
import '../screens/sos_screen.dart';

/// Red bar under the status bar on every tab: your own SOS while it's on,
/// or someone nearby who needs help (tap to Find them).
class SosBanner extends StatelessWidget {
  const SosBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final loc = context.watch<LocationService>();
    final text = Theme.of(context).textTheme;
    final others = store.activeSos;
    final mine = [?loc.sos, ?loc.groupSos];

    Widget? bar;
    if (mine.isNotEmpty) {
      bar = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in mine)
            _bar(
              context,
              title: s.groupId == null
                  ? 'Your SOS is on'
                  : 'Your SOS to '
                        '${store.conversation(s.groupId!)?.title ?? 'a group'} '
                        'is on',
              subtitle: s.lastError ?? 'Tap to add a note or cancel',
              onTap: () => Navigator.of(
                context,
              ).push(slideRoute<void>(SosScreen(groupId: s.groupId))),
            ),
        ],
      );
    } else if (others.isNotEmpty) {
      final p = others.first;
      final me = loc.fix?.point;
      final there = p.location.point;
      final where = me == null || there == null
          ? (there == null ? 'position unknown' : 'tap to find them')
          : '${Geo.formatDistance(Geo.distanceM(me, there))} '
                '${Geo.compassPoint(Geo.bearingDeg(me, there))}';
      final more = others.length > 1 ? ' · +${others.length - 1} more' : '';
      bar = _bar(
        context,
        title: '${p.name} needs help',
        subtitle: p.location.doubtAbout(p.name) == null
            ? '$where$more'
            : 'Not confirmed · $where$more',
        onTap: () => openFind(context, p.userId),
        onClose: () => store.dismissSos(p.message.msgId),
      );
    }

    return AnimatedSize(
      duration: AppMotion.adaptive(context),
      curve: AppMotion.standard,
      alignment: Alignment.topCenter,
      child: bar == null
          ? const SizedBox(width: double.infinity)
          : DefaultTextStyle.merge(style: text.bodyMedium, child: bar),
    );
  }

  Widget _bar(
    BuildContext context, {
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    VoidCallback? onClose,
  }) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      button: true,
      label: '$title. $subtitle',
      child: Material(
        color: AppColors.sosFill,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: AppSizes.minTapTarget + 8,
            ),
            child: Padding(
              padding: const EdgeInsets.only(left: AppSizes.pagePadding),
              child: Row(
                children: [
                  Icon(
                    AppIcons.sos,
                    size: AppSizes.icon,
                    color: AppColors.onSos,
                  ),
                  const SizedBox(width: AppSizes.gap + 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: text.titleMedium?.copyWith(
                            color: AppColors.onSos,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyMedium?.copyWith(
                            color: AppColors.onSos,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onClose != null)
                    IconButton(
                      tooltip: 'Hide',
                      onPressed: onClose,
                      icon: Icon(
                        AppIcons.close,
                        size: AppSizes.iconDense,
                        color: AppColors.onSos,
                      ),
                    )
                  else
                    const SizedBox(width: AppSizes.pagePadding),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
