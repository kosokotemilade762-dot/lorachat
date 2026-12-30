import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../geo/geo.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../location/position_source.dart';
import '../../map/map_style.dart';
import '../../map/tile_math.dart';
import '../../map/tile_store.dart';
import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/empty_state.dart';
import '../widgets/location_marks.dart';
import '../widgets/mascot_view.dart';
import '../widgets/radar_view.dart';
import '../widgets/sos_button.dart';
import 'add_place_sheet.dart';
import 'person_location_sheet.dart';
import 'places_sheet.dart';
import 'sos_screen.dart';

LatLng _ll(GeoPoint p) => LatLng(p.lat, p.lon);

/// The Map tab: you and everyone who shared a location, on a street map
/// (saved for offline use) or a radar. Tap someone to Find them. The SOS
/// button lives here (DECISIONS #55–#57).
class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _map = MapController();
  bool _mapReady = false;
  bool _centeredOnMe = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Opening the map is the moment to ask for location (clear context).
    context.read<LocationService>().start();
    context.read<ChatService>().catchUpOnPlaces();
    _tick = Timer.periodic(AppMotion.locationTick, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _map.dispose();
    super.dispose();
  }

  void _recenter(GeoPoint? me) {
    if (me == null || !_mapReady) return;
    AppHaptics.selection();
    _map.move(_ll(me), AppSizes.mapZoom);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final loc = context.watch<LocationService>();
    final settings = context.watch<AppSettings>();
    final tiles = context.read<TileStore>();
    final now = context.read<NodeLink>().now();
    final me = loc.fix?.point;
    final people = store.peopleLocations;
    final places = store.places;
    final radar = settings.mapRadar;
    // Behind the floating tab bar.
    final under = MediaQuery.paddingOf(context).bottom;

    // Follow the first real fix once.
    if (me != null && !_centeredOnMe && _mapReady && !loc.usingDemoPosition) {
      _centeredOnMe = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _recenter(me));
    }

    final center =
        me ??
        people.firstOrNull?.location.point ??
        places.firstOrNull?.place.point;
    Widget body;
    if (center == null) {
      final denied = loc.access != null && loc.access != LocationAccess.granted;
      body = Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.searching),
          title: denied
              ? 'Allow location to see the map'
              : 'Finding your position…',
          actionLabel: denied ? 'Allow location' : null,
          onAction: denied
              ? () async {
                  final a = await loc.start();
                  if (a != LocationAccess.granted) await loc.openSettings();
                }
              : null,
        ),
      );
    } else if (radar) {
      body = me == null
          ? const Center(
              child: EmptyState(
                illustration: MascotView(pose: MascotPose.searching),
                title: 'Finding your position…',
              ),
            )
          : RadarView(
              me: me,
              people: people,
              now: now,
              onTapPerson: (p) => showPersonLocationSheet(context, p),
              places: places,
              onTapPlace: (p) => showPlaceSheet(context, p),
            );
    } else {
      body = _streetMap(context, tiles, center, me, people, places, now);
    }

    return Column(
      children: [
        _header(context, settings, tiles, radar, center),
        if (loc.live != null) _LiveBar(live: loc.live!, now: now),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                bottom: radar || center == null ? under : 0,
                child: body,
              ),
              if (center != null && people.isEmpty && places.isEmpty)
                Positioned(
                  top: AppSizes.gap,
                  left: AppSizes.pagePadding,
                  right: AppSizes.pagePadding,
                  child: _Hint(
                    icon: AppIcons.location,
                    text:
                        "Nobody's sharing a location yet. Share yours from any "
                        'chat with the pin button, or mark a place for your '
                        'group with the Places button.',
                  ),
                ),
              if (!radar &&
                  center != null &&
                  (people.isNotEmpty || places.isNotEmpty) &&
                  tiles.canDownload &&
                  !tiles.hasArea(center))
                Positioned(
                  top: AppSizes.gap,
                  left: AppSizes.pagePadding,
                  right: AppSizes.pagePadding,
                  child: _Hint(
                    icon: AppIcons.download,
                    text:
                        'No map saved here. Tap the download button while you '
                        'have internet, or switch to Radar.',
                  ),
                ),
              if (center != null)
                Positioned(
                  left: AppSizes.pagePadding,
                  bottom: AppSizes.pagePadding + 24 + under,
                  child: Column(
                    children: [
                      _RoundButton(
                        icon: AppIcons.places,
                        label: 'Places',
                        onTap: () => showPlacesSheet(context),
                      ),
                      if (!radar && me != null) ...[
                        const SizedBox(height: AppSizes.gap),
                        _RoundButton(
                          icon: AppIcons.recenter,
                          label: 'Center on me',
                          onTap: () => _recenter(me),
                        ),
                      ],
                    ],
                  ),
                ),
              Positioned(
                right: AppSizes.pagePadding,
                bottom: AppSizes.pagePadding + 24 + under,
                child: loc.sos != null
                    ? _SosOnPill(
                        onTap: () =>
                            Navigator.of(context)
                                .push(slideRoute<void>(const SosScreen())),
                      )
                    : SosButton(
                        onTriggered: () {
                          loc.startSos();
                          Navigator.of(context)
                              .push(slideRoute<void>(const SosScreen()));
                        },
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _header(
    BuildContext context,
    AppSettings settings,
    TileStore tiles,
    bool radar,
    GeoPoint? center,
  ) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSizes.pagePadding,
        AppSizes.gap,
        AppSizes.gap,
        AppSizes.gap,
      ),
      child: Row(
        children: [
          Expanded(child: Text('Map', style: text.headlineSmall)),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Map')),
              ButtonSegment(value: true, label: Text('Radar')),
            ],
            selected: {radar},
            onSelectionChanged: (s) {
              AppHaptics.selection();
              settings.mapRadar = s.first;
            },
          ),
          if (!radar && tiles.canDownload)
            IconButton(
              tooltip: 'Save this area for offline use',
              onPressed: center == null
                  ? null
                  : () async {
                      await showDownloadAreaSheet(
                        context,
                        _mapReady ? _map.camera.center : _ll(center),
                      );
                      if (mounted) setState(() {});
                    },
              icon: Icon(
                AppIcons.download,
                size: AppSizes.icon,
                color: AppColors.textPrimary,
              ),
            ),
        ],
      ),
    );
  }

  Widget _streetMap(
    BuildContext context,
    TileStore tiles,
    GeoPoint center,
    GeoPoint? me,
    List<PersonLocation> people,
    List<GroupPlace> places,
    DateTime now,
  ) {
    final reduced = AppMotion.reduced(context);
    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: _ll(center),
        initialZoom: AppSizes.mapZoom,
        minZoom: 3,
        maxZoom: 19,
        backgroundColor: AppColors.radarBackground,
        onMapReady: () => setState(() => _mapReady = true),
        onLongPress: (_, p) =>
            showAddPlaceSheet(context, GeoPoint(p.latitude, p.longitude)),
        interactionOptions: const InteractionOptions(
          // North stays up, like the radar and the Find arrow's dial.
          flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
        ),
      ),
      children: [
        if (tiles.hasTiles)
          vt.VectorTileLayer(
            // New key after a download, so blank places are drawn again.
            key: ValueKey('tiles-${tiles.version}'),
            theme: MapStyle.of(isDark: AppColors.palette.isDark),
            tileProviders: tiles.sources,
            // The saved files are the only copy (DECISIONS #81).
            diskCacheMaximumSizeInBytes: 0,
            tileFadeDuration: reduced ? Duration.zero : AppMotion.fast,
            labelFadeDuration: reduced ? Duration.zero : AppMotion.fast,
          ),
        // "Probably within here": accuracy + possible walking since the
        // last update, for running live shares and SOS (DECISIONS #66).
        CircleLayer(
          circles: [
            for (final p in people)
              if (p.location.isActive(now) && p.location.likelyWithinM(now) > 0)
                CircleMarker(
                  point: _ll(p.location.point!),
                  radius: p.location.likelyWithinM(now),
                  useRadiusInMeter: true,
                  color: p.location.kind == LocationKind.sos
                      ? AppColors.sosArea
                      : AppColors.markerArea,
                  borderColor: p.location.kind == LocationKind.sos
                      ? AppColors.sosAreaBorder
                      : AppColors.markerAreaBorder,
                  borderStrokeWidth: 1,
                ),
          ],
        ),
        MarkerLayer(
          markers: [
            // Below you and the others.
            for (final p in places.reversed)
              Marker(
                point: _ll(p.place.point),
                width: AppSizes.minTapTarget,
                height: AppSizes.minTapTarget,
                child: PlaceMarker(
                  place: p.place,
                  onTap: () => showPlaceSheet(context, p),
                ),
              ),
            if (me != null)
              Marker(
                point: _ll(me),
                width: AppSizes.meDot * 2,
                height: AppSizes.meDot * 2,
                child: const MeDot(),
              ),
            for (final p in people)
              Marker(
                point: _ll(p.location.point!),
                width: AppSizes.minTapTarget,
                height: AppSizes.minTapTarget,
                child: PersonMarker(
                  name: p.name,
                  location: p.location,
                  now: now,
                  onTap: () => showPersonLocationSheet(context, p),
                ),
              ),
          ],
        ),
        // Bottom center: the corners hold "center on me" and SOS.
        Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.paddingOf(context).bottom,
          ),
          child: SimpleAttributionLayer(
            alignment: Alignment.bottomCenter,
            backgroundColor: AppColors.surface,
            foregroundColor: AppColors.textSecondary,
            builder: (_) => const Text(TileStore.attribution),
          ),
        ),
      ],
    );
  }
}

class _LiveBar extends StatelessWidget {
  const _LiveBar({required this.live, required this.now});
  final LiveShare live;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final store = context.read<ChatStore>();
    final loc = context.read<LocationService>();
    final where = store.conversation(live.conversationId)?.title ?? 'a chat';
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: AppSizes.pagePadding),
      padding: const EdgeInsets.only(left: AppSizes.gapLarge),
      decoration: BoxDecoration(
        color: AppColors.accentMuted,
        borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
      ),
      child: Row(
        children: [
          Icon(AppIcons.liveLocation, size: AppSizes.iconDense),
          const SizedBox(width: AppSizes.gap),
          Expanded(
            child: Text(
              live.untilStopped
                  ? 'Sharing live in $where · until you stop'
                  : 'Sharing live in $where · '
                        '${formatTimeLeft(live.until.difference(now))}',
              style: text.bodyMedium,
            ),
          ),
          if (!live.untilStopped)
            TextButton(onPressed: loc.extendLive, child: const Text('+1 h')),
          TextButton(onPressed: loc.stopLive, child: const Text('Stop')),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(AppSizes.gap + 4),
    decoration: BoxDecoration(
      color: AppColors.surfaceRaised,
      borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
      border: Border.all(color: AppColors.outline),
    ),
    child: Row(
      children: [
        Icon(icon, size: AppSizes.iconDense, color: AppColors.textSecondary),
        const SizedBox(width: AppSizes.gap),
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ],
    ),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.surfaceRaised,
    shape: const CircleBorder(),
    child: IconButton(
      tooltip: label,
      onPressed: onTap,
      constraints: const BoxConstraints.tightFor(
        width: AppSizes.minTapTarget + 8,
        height: AppSizes.minTapTarget + 8,
      ),
      icon: Icon(icon, size: AppSizes.icon, color: AppColors.textPrimary),
    ),
  );
}

class _SosOnPill extends StatelessWidget {
  const _SosOnPill({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SosPulse(
    child: FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.sosFill,
        foregroundColor: AppColors.onSos,
        minimumSize: const Size(0, AppSizes.minTapTarget + 8),
      ),
      onPressed: onTap,
      icon: Icon(AppIcons.sos, size: AppSizes.icon),
      label: const Text('SOS is on'),
    ),
  );
}

// ------------------------------------------------------------ offline area

/// Saves the map around [center] for offline use (DECISIONS #96).
Future<void> showDownloadAreaSheet(BuildContext context, LatLng center) =>
    showGlassSheet<void>(
      context: context,
      isDismissible: false,
      isScrollControlled: true,
      builder: (_) =>
          _DownloadSheet(GeoPoint(center.latitude, center.longitude)),
    );

class _DownloadSheet extends StatefulWidget {
  const _DownloadSheet(this.center);
  final GeoPoint center;

  @override
  State<_DownloadSheet> createState() => _DownloadSheetState();
}

class _DownloadSheetState extends State<_DownloadSheet> {
  StreamSubscription<TileProgress>? _sub;
  TileProgress? _progress;

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _start() {
    AppHaptics.selection();
    final store = context.read<TileStore>();
    _sub = store
        .download(widget.center)
        .listen(
          (p) => setState(() => _progress = p),
          onDone: () => setState(() {}),
        );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final tiles = TilePlan.plan(widget.center).length;
    final p = _progress;
    final running = _sub != null && !(p?.finished ?? false);
    final done = p?.finished ?? false;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Save this area for offline use', style: text.titleLarge),
            const SizedBox(height: AppSizes.gap),
            Text(
              'About ${Geo.formatDistance(TilePlan.defaultRadiusM)} around '
              'the middle of the map: $tiles map tiles, 50 MB at most. Needs '
              'internet now; works without it later. Free maps from '
              'OpenFreeMap, with data from OpenStreetMap.',
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSizes.gapLarge),
            if (p != null) ...[
              LinearProgressIndicator(
                value: p.total == 0 ? null : p.done / p.total,
                color: AppColors.accent,
                backgroundColor: AppColors.surfaceRaised,
              ),
              const SizedBox(height: AppSizes.gap),
              Text(
                done
                    ? (p.failed == 0
                          ? 'Saved. This area now works offline.'
                          : 'Saved ${p.total - p.failed} of ${p.total} tiles. '
                                'Some failed: are you online? Try again to fill the gaps.')
                    : 'Saving ${p.done} of ${p.total}…',
                style: text.bodyMedium?.copyWith(
                  color: done && p.failed > 0
                      ? AppColors.warning
                      : AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: AppSizes.gapLarge),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(running ? 'Cancel' : 'Close'),
                ),
                if (!running && !(done && p!.failed == 0)) ...[
                  const SizedBox(width: AppSizes.gap),
                  FilledButton.icon(
                    onPressed: () {
                      _sub?.cancel();
                      _start();
                    },
                    icon: Icon(AppIcons.download, size: AppSizes.icon),
                    label: Text(done ? 'Try again' : 'Download'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
