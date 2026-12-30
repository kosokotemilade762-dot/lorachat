import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../geo/geo.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';
import 'location_marks.dart';

/// Map without map tiles: you in the middle, people and places by distance and
/// direction (north up). Works anywhere, no downloads (DECISIONS #56).
class RadarView extends StatelessWidget {
  const RadarView({
    super.key,
    required this.me,
    required this.people,
    required this.now,
    required this.onTapPerson,
    this.places = const [],
    this.onTapPlace,
  });

  final GeoPoint me;
  final List<PersonLocation> people;
  final DateTime now;
  final void Function(PersonLocation p) onTapPerson;
  final List<GroupPlace> places;
  final void Function(GroupPlace p)? onTapPlace;

  /// Farther places (the car park) don't change the scale: they go to the
  /// edge, with their distance.
  static const _placesNear = 1000.0;

  static const _steps = <double>[
    50,
    100,
    200,
    500,
    1000,
    2000,
    5000,
    10000,
    20000,
  ];

  /// Outer ring distance: the smallest step that fits everyone.
  static double rangeFor(double farthest) =>
      _steps.firstWhere((s) => s >= farthest * 1.1, orElse: () => _steps.last);

  @override
  Widget build(BuildContext context) {
    (Widget, double, double) at(GeoPoint point, Widget marker) =>
        (marker, Geo.distanceM(me, point), Geo.bearingDeg(me, point));
    final placedPeople = [
      for (final p in people)
        if (p.location.point case final point?)
          at(
            point,
            PersonMarker(
              name: p.name,
              location: p.location,
              now: now,
              onTap: () => onTapPerson(p),
            ),
          ),
    ];
    final placedPlaces = [
      for (final p in places.reversed)
        at(
          p.place.point,
          PlaceMarker(place: p.place, onTap: () => onTapPlace?.call(p)),
        ),
    ];
    final placed = [...placedPlaces, ...placedPeople]; // people on top
    final farthest = [
      0.0,
      ...placedPeople.map((e) => e.$2),
      ...placedPlaces.map((e) => e.$2).where((d) => d <= _placesNear),
    ].reduce(math.max);
    final range = rangeFor(farthest);
    final label = Theme.of(context).textTheme.labelMedium
        ?.copyWith(color: AppColors.textSecondary);

    return ColoredBox(
      color: AppColors.radarBackground,
      child: LayoutBuilder(
        builder: (context, box) {
          final c = Offset(box.maxWidth / 2, box.maxHeight / 2);
          final r =
              math.min(box.maxWidth, box.maxHeight) / 2 - AppSizes.mapMarker;
          return Stack(
            children: [
              Positioned.fill(child: CustomPaint(painter: _RingsPainter(r))),
              Positioned(
                left: c.dx - 12,
                top: c.dy - r - 28,
                child: Text('N', style: label),
              ),
              // Ring labels sit just below the east axis, out of the way of
              // the N label and (usually) of people.
              for (var i = 2; i <= 4; i += 2)
                Positioned(
                  left: c.dx + r * i / 4 - 56,
                  top: c.dy + 4,
                  width: 52,
                  child: Text(
                    Geo.formatDistance(range * i / 4),
                    style: label,
                    textAlign: TextAlign.right,
                  ),
                ),
              Positioned(
                left: c.dx - AppSizes.meDot,
                top: c.dy - AppSizes.meDot,
                child: const MeDot(),
              ),
              // Too far for the biggest scale: on the edge, with the distance.
              for (final (_, d, b) in placed)
                if (d > range)
                  Positioned(
                    left: c.dx + math.sin(b * math.pi / 180) * r - 40,
                    top:
                        c.dy -
                        math.cos(b * math.pi / 180) * r +
                        AppSizes.minTapTarget / 2,
                    width: 80,
                    child: Text(
                      Geo.formatDistance(d),
                      style: label,
                      textAlign: TextAlign.center,
                    ),
                  ),
              for (final (marker, d, b) in placed)
                Positioned(
                  left:
                      c.dx +
                      math.sin(b * math.pi / 180) * r * math.min(1, d / range) -
                      AppSizes.minTapTarget / 2,
                  top:
                      c.dy -
                      math.cos(b * math.pi / 180) * r * math.min(1, d / range) -
                      AppSizes.minTapTarget / 2,
                  child: marker,
                ),
            ],
          );
        },
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  _RingsPainter(this.r);
  final double r;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = AppColors.radarRing;
    for (var i = 1; i <= 4; i++) {
      canvas.drawCircle(c, r * i / 4, ring);
    }
    canvas
      ..drawLine(c.translate(0, -r), c.translate(0, r), ring)
      ..drawLine(c.translate(-r, 0), c.translate(r, 0), ring);
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.r != r;
}
