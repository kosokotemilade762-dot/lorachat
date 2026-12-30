import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../geo/geo.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../widgets/clock_tick.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';
import '../widgets/mascot_view.dart';
import 'add_place_sheet.dart';
import 'find_screen.dart';

/// Tapping a place on the map: what it is, who marked it, Find and Remove.
Future<void> showPlaceSheet(BuildContext context, GroupPlace p) {
  AppHaptics.selection();
  return showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _PlaceSheet(p),
  );
}

/// Every place, the way to mark where you are, and what was removed lately.
Future<void> showPlacesSheet(BuildContext context) {
  AppHaptics.selection();
  return showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _PlacesSheet(context),
  );
}

/// "21:30 · Meet-up · #crew · 240 m NE" (what it is only if it has its own
/// name).
String placeLine(GroupPlace p, GeoPoint? me, DateTime now) => [
  ?p.place.meetText(now),
  if (p.place.name.isNotEmpty) p.place.kind.label,
  p.groupName,
  if (me != null)
    '${Geo.formatDistance(Geo.distanceM(me, p.place.point))} '
        '${Geo.compassPoint(Geo.bearingDeg(me, p.place.point))}',
].join(' · ');

/// "Marked by Sam 2 h ago", "Removed by you just now".
String placeByLine(ChatStore store, Place p, DateTime now) {
  final who = p.by == store.me.userId
      ? 'you'
      : store.peer(p.by)?.displayName ?? 'someone';
  return '${p.here ? 'Marked' : 'Removed'} by $who '
      '${formatLocationAge(p.changedAt, now)}';
}

/// Removes a place, or puts it back, and says how it went. [onRefused] closes
/// what would cover that.
Future<void> _setHere(
  ChatService service,
  ScaffoldMessengerState messenger,
  GroupPlace p, {
  required bool here,
  VoidCallback? onRefused,
}) async {
  AppHaptics.send();
  final id = p.place.id;
  final r = here
      ? await service.restorePlace(p.conversationId, id)
      : await service.removePlace(p.conversationId, id);
  messenger.hideCurrentSnackBar();
  final String text;
  if (r.error != null) {
    onRefused?.call();
    text = r.error!;
  } else if (!here) {
    text = r.sent
        ? 'Removed ${p.place.label} for everyone'
        : 'Removed ${p.place.label} on your phone. The others get it when '
              "you're connected.";
  } else {
    text = r.sent ? '${p.place.label} is back on the map' : placeWaits;
  }
  messenger.showSnackBar(
    SnackBar(
      content: Text(text),
      action: r.error != null || here
          ? null
          : SnackBarAction(
              label: 'Undo',
              onPressed: () => _setHere(service, messenger, p, here: true),
            ),
    ),
  );
}

class _PlaceSheet extends StatelessWidget {
  const _PlaceSheet(this.tapped);
  final GroupPlace tapped;

  @override
  Widget build(BuildContext context) => ClockTick(builder: _content);

  Widget _content(BuildContext context) {
    final store = context.watch<ChatStore>();
    // Somebody may remove it while this is open.
    final p =
        store.place(tapped.conversationId, tapped.place.id) ?? tapped;
    final here = p.place.here;
    final text = Theme.of(context).textTheme;
    final me = context.watch<LocationService>().fix?.point;
    final now = context.read<NodeLink>().now();
    final service = context.read<ChatService>();
    final messenger = ScaffoldMessenger.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(p.place.label, style: text.headlineSmall),
            const SizedBox(height: 4),
            Text(
              placeLine(p, me, now),
              style: text.titleMedium?.copyWith(color: AppColors.accent),
            ),
            const SizedBox(height: 4),
            Text(
              placeByLine(store, p.place, now),
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSizes.gapLarge),
            if (here) ...[
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  openFindPlace(context, p);
                },
                icon: Icon(AppIcons.compass, size: AppSizes.icon),
                label: const Text('Find'),
              ),
              const SizedBox(height: AppSizes.gap),
            ],
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                _setHere(service, messenger, p, here: !here);
              },
              icon: Icon(
                here ? AppIcons.delete : AppIcons.retry,
                size: AppSizes.icon,
              ),
              label: Text(here ? 'Remove for everyone' : 'Put back'),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlacesSheet extends StatelessWidget {
  const _PlacesSheet(this.map);

  /// The map's own context: it stays when this sheet closes.
  final BuildContext map;

  @override
  Widget build(BuildContext context) => ClockTick(builder: _content);

  Widget _content(BuildContext context) {
    final store = context.watch<ChatStore>();
    final text = Theme.of(context).textTheme;
    final me = context.watch<LocationService>().fix?.point;
    final now = context.read<NodeLink>().now();
    final service = context.read<ChatService>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final places = store.places;
    final removed = store.removedPlaces;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: AppSizes.gapLarge),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pagePadding,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Places', style: text.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    'Hold any spot on the street map to mark it for a group.',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  FilledButton.icon(
                    onPressed: me == null
                        ? null
                        : () {
                            nav.pop();
                            if (map.mounted) showAddPlaceSheet(map, me);
                          },
                    icon: Icon(AppIcons.addPlace, size: AppSizes.icon),
                    label: const Text('Mark where I am'),
                  ),
                ],
              ),
            ),
            if (places.isEmpty)
              const EmptyState(
                illustration: MascotView(pose: MascotPose.searching),
                title: 'No places yet. Found the bathrooms? Mark them.',
                compact: true,
              ),
            for (final p in places)
              ListTile(
                leading: Icon(
                  AppIcons.place(p.place.kind),
                  size: AppSizes.icon,
                  color: AppColors.accent,
                ),
                title: Text(p.place.label),
                subtitle: Text(placeLine(p, me, now)),
                onTap: () {
                  nav.pop();
                  if (map.mounted) showPlaceSheet(map, p);
                },
              ),
            if (removed.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSizes.pagePadding,
                  AppSizes.gapLarge,
                  AppSizes.pagePadding,
                  0,
                ),
                child: Text('Removed lately', style: text.titleMedium),
              ),
              for (final p in removed)
                ListTile(
                  title: Text(p.place.label),
                  subtitle: Text(
                    '${p.groupName} · ${placeByLine(store, p.place, now)}',
                  ),
                  trailing: TextButton(
                    onPressed: () => _setHere(
                      service,
                      messenger,
                      p,
                      here: true,
                      onRefused: () {
                        if (nav.mounted) nav.pop();
                      },
                    ),
                    child: const Text('Put back'),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
