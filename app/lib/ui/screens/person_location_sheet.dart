import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../geo/geo.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/clock_tick.dart';
import '../widgets/glass.dart';
import '../format.dart';
import '../widgets/location_marks.dart';
import '../routes.dart';
import 'find_screen.dart';
import 'thread_screen.dart';

/// Tapping someone on the map: who, how far, and the Find button.
Future<void> showPersonLocationSheet(BuildContext context, PersonLocation p) {
  AppHaptics.selection();
  return showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _PersonSheet(p),
  );
}

/// "Sharing live · 43 min left", "Pinned a location", "Needs help".
String locationKindLine(SharedLocation l, DateTime now) => switch (l.kind) {
  LocationKind.pin => 'Pinned a location',
  LocationKind.live =>
    l.isActive(now)
        ? (l.untilStopped
              ? 'Sharing live · until they stop'
              : 'Sharing live · ${formatTimeLeft(l.liveUntil!.difference(now))}')
        : 'Live location ended',
  LocationKind.sos => l.ended ? 'SOS cancelled: safe now' : 'SOS: needs help',
};

/// "240 m NE · updated 2 min ago" (distance only when we know where you are).
String locationWhereLine(SharedLocation l, GeoPoint? me, DateTime now) {
  if (l.removed) return 'Position deleted from this phone';
  final parts = <String>[];
  if (me != null && l.point != null) {
    parts.add(
      '${Geo.formatDistance(Geo.distanceM(me, l.point!))} '
      '${Geo.compassPoint(Geo.bearingDeg(me, l.point!))}',
    );
  }
  if (l.point == null) parts.add('position unknown');
  parts.add('updated ${formatLocationAge(l.updatedAt, now)}');
  if (l.via != null) parts.add('via ${l.via}');
  return parts.join(' · ');
}

class _PersonSheet extends StatelessWidget {
  const _PersonSheet(this.tapped);
  final PersonLocation tapped;

  @override
  Widget build(BuildContext context) => ClockTick(builder: _content);

  Widget _content(BuildContext context) {
    // Their newest position, also when it arrives while this is open.
    final p =
        context.watch<ChatStore>().locationOf(tapped.userId) ?? tapped;
    final text = Theme.of(context).textTheme;
    final now = context.read<NodeLink>().now();
    final me = context.watch<LocationService>().fix?.point;
    final l = p.location;
    final sos = l.kind == LocationKind.sos && !l.ended;
    final nav = Navigator.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.name, style: text.headlineSmall),
            const SizedBox(height: 4),
            Text(
              locationKindLine(l, now),
              style: text.titleMedium?.copyWith(
                color: sos ? AppColors.sosText : AppColors.accent,
              ),
            ),
            if (sos && l.note.isNotEmpty)
              Text(l.sosLine, style: text.bodyLarge),
            const SizedBox(height: 4),
            Text(
              locationWhereLine(l, me, now),
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            if (l.rssi != null) ...[
              const SizedBox(height: AppSizes.gap),
              LocationSignal(rssi: l.rssi!, now: now),
            ],
            const SizedBox(height: AppSizes.gapLarge),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: sos
                        ? FilledButton.styleFrom(
                            backgroundColor: AppColors.sosFill,
                            foregroundColor: AppColors.onSos,
                          )
                        : null,
                    onPressed: l.point == null
                        ? null
                        : () {
                            nav.pop();
                            openFind(context, p.userId);
                          },
                    icon: Icon(AppIcons.compass, size: AppSizes.icon),
                    label: const Text('Find'),
                  ),
                ),
                const SizedBox(width: AppSizes.gap),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      nav.pop();
                      nav.push(
                        slideRoute<void>(
                          ThreadScreen(conversationId: p.conversationId),
                        ),
                      );
                    },
                    icon: Icon(AppIcons.chats(), size: AppSizes.icon),
                    label: const Text('Message'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
