import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../geo/geo.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../location/position_source.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/empty_state.dart';
import '../widgets/location_marks.dart';
import '../widgets/mascot_view.dart';
import '../widgets/screen_header.dart';
import 'places_sheet.dart';
import 'thread_screen.dart';

/// Opens the compass that leads you to [userId]'s last shared position.
Future<void> openFind(BuildContext context, int userId) =>
    Navigator.of(context).push(slideRoute<void>(FindScreen(userId: userId)));

/// The same for a place on the map.
Future<void> openFindPlace(BuildContext context, GroupPlace p) =>
    Navigator.of(context).push(slideRoute<void>(FindScreen.place(p)));

/// A big arrow that points at the person or place, plus distance and direction.
/// Uses the phone's compass; without one, the arrow is drawn relative to
/// north and the dial says so.
class FindScreen extends StatefulWidget {
  const FindScreen({super.key, required int this.userId}) : place = null;
  const FindScreen.place(GroupPlace this.place, {super.key}) : userId = null;

  /// Who to find, or null for a [place].
  final int? userId;
  final GroupPlace? place;

  @override
  State<FindScreen> createState() => _FindScreenState();
}

class _FindScreenState extends State<FindScreen> {
  StreamSubscription<double>? _headingSub;
  double? _heading;
  bool _noCompass = false;
  Timer? _tick;

  /// Arrow angle in turns, unwrapped so it never spins the long way round.
  double _turns = 0;
  bool _wasOnTarget = false;
  bool _wasArrived = false;

  @override
  void initState() {
    super.initState();
    final loc = context.read<LocationService>();
    loc.start().then((_) {
      if (!mounted) return;
      final s = loc.headingStream();
      if (s == null) {
        setState(() => _noCompass = true);
        return;
      }
      _headingSub = s.listen(
        (h) => setState(() => _heading = h),
        onError: (Object _) => setState(() => _noCompass = true),
      );
    });
    // Keeps "updated 2 min ago" fresh.
    _tick = Timer.periodic(AppMotion.locationTick, (_) {
      if (!mounted) return;
      _askThem(loc);
      setState(() {});
    });
    _askThem(loc);
  }

  /// Asks a person for newer positions. A place doesn't move.
  void _askThem(LocationService loc) {
    final id = widget.userId;
    if (id != null) loc.find(id);
  }

  @override
  void dispose() {
    _headingSub?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  double _unwrapped(double degrees) {
    final target = degrees / 360;
    final diff = ((target - _turns) % 1 + 1.5) % 1 - 0.5;
    return _turns + diff;
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final loc = context.watch<LocationService>();
    final now = context.read<NodeLink>().now();
    final String name;
    final String? chat;
    final SharedLocation? target;
    String? about;
    final tapped = widget.place;
    if (tapped != null && store.conversation(tapped.conversationId) == null) {
      // You left the group meanwhile.
      (name, chat, target) = (tapped.place.label, null, null);
    } else if (tapped != null) {
      final p =
          store.place(tapped.conversationId, tapped.place.id) ?? tapped;
      name = p.place.label;
      chat = p.conversationId;
      target = SharedLocation(
        kind: LocationKind.pin,
        updatedAt: now,
        point: p.place.point,
      );
      about = p.place.here
          ? placeLine(p, null, now)
          : placeByLine(store, p.place, now);
    } else {
      final person = store.locationOf(widget.userId!);
      name =
          person?.name ?? store.peer(widget.userId!)?.displayName ?? 'Someone';
      chat = person?.conversationId;
      target = person?.location;
    }

    Widget body;
    if (target == null) {
      body = EmptyState(
        illustration: const MascotView(pose: MascotPose.waiting),
        title: widget.place == null
            ? "They haven't shared a location"
            : 'You left the group this place belongs to',
      );
    } else if (loc.fix == null) {
      final denied = loc.access != null && loc.access != LocationAccess.granted;
      body = EmptyState(
        illustration: const MascotView(pose: MascotPose.searching),
        title: denied
            ? 'Allow location to find your way'
            : 'Finding your position…',
        actionLabel: denied ? 'Open settings' : null,
        onAction: denied ? loc.openSettings : null,
      );
    } else {
      body = _compass(
        context,
        loc.fix!,
        target,
        now,
        loc.usingDemoPosition,
        about,
      );
    }

    final sos = target?.kind == LocationKind.sos && !target!.ended;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            ScreenHeader(
              title: 'Find $name',
              subtitle: sos ? 'Needs help' : null,
              actions: [
                if (chat != null)
                  IconButton(
                    tooltip: 'Message',
                    onPressed: () => Navigator.of(context).push(
                      slideRoute<void>(
                        ThreadScreen(conversationId: chat!),
                      ),
                    ),
                    icon: Icon(
                      AppIcons.chats(),
                      size: AppSizes.icon,
                      color: AppColors.textPrimary,
                    ),
                  ),
              ],
            ),
            Expanded(
              child: Center(child: SingleChildScrollView(child: body)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _compass(
    BuildContext context,
    GeoFix me,
    SharedLocation l,
    DateTime now,
    bool demoPosition,
    String? about,
  ) {
    final text = Theme.of(context).textTheme;
    final there = l.point!;
    final distance = Geo.distanceM(me.point, there);
    final bearing = Geo.bearingDeg(me.point, there);
    final heading = _noCompass ? null : _heading;
    final turn = heading == null ? null : Geo.turnDeg(bearing, heading);

    final arrived = distance <= math.max(AppMotion.arrivedMeters, me.accuracyM);
    final onTarget =
        turn != null && turn.abs() <= AppMotion.onTargetDegrees && !arrived;
    if (onTarget && !_wasOnTarget) AppHaptics.onTarget();
    if (arrived && !_wasArrived) AppHaptics.arrived();
    _wasOnTarget = onTarget;
    _wasArrived = arrived;

    _turns = _unwrapped(turn ?? bearing);
    final dialTurns = heading == null ? 0.0 : -heading / 360;
    final reduced = AppMotion.reduced(context);
    final turnTime = reduced ? Duration.zero : AppMotion.compassTurn;
    final arrowColor = arrived || onTarget
        ? AppColors.success
        : (l.kind == LocationKind.sos && !l.ended
              ? AppColors.sos
              : AppColors.compassArrow);

    final String instruction;
    if (arrived) {
      instruction = "You're about there";
    } else if (turn == null) {
      instruction = 'Head ${Geo.compassPoint(bearing)}';
    } else if (turn.abs() <= AppMotion.onTargetDegrees) {
      instruction = 'Straight ahead';
    } else {
      instruction =
          'Turn ${turn < 0 ? 'left' : 'right'} ${turn.abs().round()}°';
    }

    final age = now.difference(l.updatedAt);
    // Accuracy plus how far they may have walked since (DECISIONS #66).
    final within = l.likelyWithinM(now);
    final details = [
      'Updated ${formatLocationAge(l.updatedAt, now)}',
      if (within >= l.accuracyM + 10)
        'within ~${Geo.formatDistance(within)}'
      else if (l.accuracyM > 0)
        '±${l.accuracyM} m',
      if (l.kind == LocationKind.live && l.isActive(now)) 'live',
      if (l.via != null) 'via ${l.via}',
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.all(AppSizes.pagePadding),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            label: '${Geo.formatDistance(distance)} away, $instruction',
            liveRegion: true,
            child: SizedBox.square(
              dimension: AppSizes.compass,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  AnimatedRotation(
                    turns: dialTurns,
                    duration: turnTime,
                    child: CustomPaint(
                      size: const Size.square(AppSizes.compass),
                      painter: _DialPainter(
                        Theme.of(context).textTheme.labelLarge!,
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: _turns,
                    duration: turnTime,
                    curve: AppMotion.standard,
                    child: CustomPaint(
                      size: const Size.square(AppSizes.compass * 0.62),
                      painter: _ArrowPainter(arrowColor),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSizes.gapLarge),
          Text(
            Geo.formatDistance(distance),
            style: text.displayMedium?.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            instruction,
            style: text.titleLarge?.copyWith(color: arrowColor),
          ),
          const SizedBox(height: AppSizes.gap),
          Text(
            about ?? details,
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          if (l.rssi != null) ...[
            const SizedBox(height: AppSizes.gap),
            LocationSignal(rssi: l.rssi!, now: now),
          ],
          if (heading != null && !arrived)
            Text(
              'Hold your phone flat, top pointing ahead',
              style: text.labelMedium?.copyWith(color: AppColors.textSecondary),
            ),
          if (l.kind == LocationKind.sos && l.note.isNotEmpty) ...[
            const SizedBox(height: AppSizes.gap),
            Text(
              l.sosLine,
              textAlign: TextAlign.center,
              style: text.bodyLarge?.copyWith(color: AppColors.sosText),
            ),
          ],
          if (age > AppMotion.locationStaleAfter)
            _note(
              context,
              AppIcons.timer,
              'This position is ${formatLocationAge(l.updatedAt, now)}. '
              'They may have moved.',
            ),
          if (now.difference(me.at) > AppMotion.locationStaleAfter)
            _note(
              context,
              AppIcons.gps,
              'Your own position is from ${formatLocationAge(me.at, now)}. If '
              'you moved since, the arrow is off until GPS catches up.',
            ),
          if (_noCompass)
            _note(
              context,
              AppIcons.compass,
              'No compass on this phone: the arrow points relative to north '
              '(top of the screen = north).',
            ),
          if (demoPosition)
            _note(
              context,
              AppIcons.gps,
              'Demo position: no GPS here, so you are standing in the demo venue.',
            ),
        ],
      ),
    );
  }

  Widget _note(BuildContext context, IconData icon, String msg) => Padding(
    padding: const EdgeInsets.only(top: AppSizes.gapLarge),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: AppSizes.iconDense, color: AppColors.warning),
        const SizedBox(width: AppSizes.gap),
        Flexible(
          child: Text(
            msg,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: AppColors.warning),
          ),
        ),
      ],
    ),
  );
}

/// Compass dial with a north mark (rotated so N points to real north when
/// the phone has a compass).
class _DialPainter extends CustomPainter {
  _DialPainter(this.labelStyle);
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 6;
    canvas.drawCircle(c, r, Paint()..color = AppColors.compassDial);
    final tick = Paint()
      ..color = AppColors.radarRing
      ..strokeWidth = 2;
    for (var i = 0; i < 36; i++) {
      final a = i * math.pi / 18;
      final inner = i % 9 == 0 ? r - 16 : r - 8;
      canvas.drawLine(
        c + Offset(math.sin(a) * inner, -math.cos(a) * inner),
        c + Offset(math.sin(a) * r, -math.cos(a) * r),
        tick,
      );
    }
    final tp = TextPainter(
      text: TextSpan(
        text: 'N',
        style: labelStyle.copyWith(
          color: AppColors.sos,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, c + Offset(-tp.width / 2, -r + 20));
  }

  @override
  bool shouldRepaint(_DialPainter old) => false;
}

/// A bold arrow pointing up (rotated by the widget).
class _ArrowPainter extends CustomPainter {
  _ArrowPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final path = Path()
      ..moveTo(w / 2, 0)
      ..lineTo(w * 0.85, h * 0.62)
      ..lineTo(w * 0.6, h * 0.55)
      ..lineTo(w * 0.6, h)
      ..lineTo(w * 0.4, h)
      ..lineTo(w * 0.4, h * 0.55)
      ..lineTo(w * 0.15, h * 0.62)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ArrowPainter old) => old.color != color;
}
