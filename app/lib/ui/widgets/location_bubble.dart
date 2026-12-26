import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import 'bubble_style.dart';
import 'clock_tick.dart';
import '../screens/find_screen.dart';
import '../screens/person_location_sheet.dart';

/// What a location / live share / SOS message shows inside its bubble:
/// an icon, one line about it, where it is relative to you, and Find.
class LocationBubbleContent extends StatelessWidget {
  const LocationBubbleContent({super.key, required this.message});
  final ChatMessage message;

  @override
  Widget build(BuildContext context) => ClockTick(builder: _content);

  Widget _content(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final m = message;
    final l = m.location!;
    final loc = context.watch<LocationService?>();
    final now = context.read<NodeLink?>()?.now() ?? DateTime.now();
    final sos = l.kind == LocationKind.sos;
    final active = l.isActive(now);

    final icon = switch (l.kind) {
      LocationKind.pin => AppIcons.location,
      LocationKind.live => AppIcons.liveLocation,
      LocationKind.sos => AppIcons.sosType(l.sosType),
    };
    final iconColor = sos && active
        ? AppColors.sos
        : (active ? BubbleStyle.of(context).accent : BubbleStyle.of(context).text);
    final String title;
    if (m.outgoing) {
      title = switch (l.kind) {
        LocationKind.pin => 'You shared your location',
        LocationKind.live =>
          active
              ? (l.untilStopped
                    ? 'Sharing live · until you stop'
                    : 'Sharing live · ${formatTimeLeft(l.liveUntil!.difference(now))}')
              : 'Live location ended',
        LocationKind.sos =>
          '${l.sosId == null ? 'Your SOS' : 'Your private SOS'}'
              '${active ? '' : ' (cancelled)'}',
      };
    } else {
      title = sos
          ? (active ? '${m.senderName} needs help' : 'SOS cancelled: safe now')
          : locationKindLine(l, now);
    }
    final String where;
    if (l.removed) {
      where = 'Position deleted from this phone';
    } else if (m.outgoing) {
      where = l.point == null
          ? 'Position unknown'
          : [
              if (l.approximate) 'Approximate (about 1 km)',
              'Updated ${formatLocationAge(l.updatedAt, now)}',
            ].join(' · ');
    } else {
      where = locationWhereLine(l, loc?.fix?.point, now);
    }
    final canFind = !m.outgoing && l.point != null && loc != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: AppSizes.icon, color: iconColor),
            const SizedBox(width: AppSizes.gap),
            Flexible(
              child: Text(
                title,
                style: text.titleMedium?.copyWith(
                  color: sos && active ? AppColors.sosText : BubbleStyle.of(context).text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (sos && l.note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              l.sosLine,
              style: text.bodyLarge?.copyWith(color: BubbleStyle.of(context).text),
            ),
          ),
        if (sos && !m.outgoing)
          if (l.doubtAbout(m.senderName) case final doubt?)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                doubt,
                style: text.bodyMedium?.copyWith(color: AppColors.warning),
              ),
            ),
        const SizedBox(height: 2),
        Text(
          where,
          style: text.bodyMedium?.copyWith(color: BubbleStyle.of(context).dim),
        ),
        if (canFind) ...[
          const SizedBox(height: AppSizes.gap),
          FilledButton.icon(
            style: sos && active
                ? FilledButton.styleFrom(
                    backgroundColor: AppColors.sosFill,
                    foregroundColor: AppColors.onSos,
                  )
                : null,
            onPressed: () => openFind(context, m.senderUserId),
            icon: Icon(AppIcons.compass, size: AppSizes.iconDense),
            label: const Text('Find'),
          ),
        ],
      ],
    );
  }
}
