import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/geo/geo.dart';

void main() {
  const london = GeoPoint(51.5007, -0.1246); // Big Ben
  const paris = GeoPoint(48.8584, 2.2945); // Eiffel Tower

  test('distance London-Paris is about 341 km', () {
    expect(Geo.distanceM(london, paris), closeTo(340800, 1500));
    expect(Geo.distanceM(london, london), 0);
  });

  test('bearing London-Paris is about 149 degrees', () {
    expect(Geo.bearingDeg(london, paris), closeTo(148.9, 1));
  });

  test('bearings to the four sides', () {
    for (final (n, e, want) in [
      (100.0, 0.0, 0.0),
      (0.0, 100.0, 90.0),
      (-100.0, 0.0, 180.0),
      (0.0, -100.0, 270.0),
    ]) {
      final p = Geo.offset(london, northM: n, eastM: e);
      expect(Geo.distanceM(london, p), closeTo(100, 0.5));
      final b = Geo.bearingDeg(london, p);
      expect((b - want + 540) % 360 - 180, closeTo(0, 0.5));
    }
  });

  test('turn angle wraps around north', () {
    expect(Geo.turnDeg(10, 350), closeTo(20, 1e-9));
    expect(Geo.turnDeg(350, 10), closeTo(-20, 1e-9));
    expect(Geo.turnDeg(180, 0).abs(), closeTo(180, 1e-9));
  });

  test('distance labels', () {
    expect(Geo.formatDistance(3.4), '3 m');
    expect(Geo.formatDistance(238), '240 m');
    expect(Geo.formatDistance(1234), '1.2 km');
    expect(Geo.formatDistance(23456), '23 km');
  });

  test('compass points', () {
    expect(Geo.compassPoint(0), 'N');
    expect(Geo.compassPoint(359), 'N');
    expect(Geo.compassPoint(135), 'SE');
    expect(Geo.compassPoint(290), 'W');
  });

  test('wire round trip keeps ~1 cm', () {
    const p = GeoPoint(-33.8567844, 151.2152967);
    final back = GeoPoint.fromE7(p.latE7, p.lonE7);
    expect(Geo.distanceM(p, back), lessThan(0.02));
  });

  test('accuracy byte', () {
    final at = DateTime(2026);
    expect(GeoFix(london, accuracyM: 0, at: at).accuracyByte, 0);
    expect(GeoFix(london, accuracyM: 0.3, at: at).accuracyByte, 1);
    expect(GeoFix(london, accuracyM: 12.4, at: at).accuracyByte, 12);
    expect(GeoFix(london, accuracyM: 900, at: at).accuracyByte, 255);
  });

  test('approximate: ~1 km grid, stable, never more than ~800 m off', () {
    final at = DateTime(2026);
    const a = GeoPoint(51.5007292, -0.1246254);
    final fa = GeoFix(a, accuracyM: 5, at: at).approximate();
    expect(fa.accuracyByte, 255);
    expect(fa.point.lat, closeTo(51.50, 1e-7));
    expect(Geo.distanceM(fa.point, a), lessThan(800));
    // A few metres away: the same grid point (no averaging out).
    final b = Geo.offset(a, northM: 20, eastM: 15);
    expect(GeoFix(b, accuracyM: 5, at: at).approximate().point, fa.point);
    // East-west cells stay about 1 km wide away from the equator.
    const north = GeoPoint(69.65, 18.95);
    final fn = GeoFix(north, accuracyM: 5, at: at).approximate();
    expect(Geo.distanceM(fn.point, north), lessThan(800));
  });
}
