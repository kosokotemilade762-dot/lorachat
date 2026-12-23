import 'dart:math' as math;

import '../protocol/payloads.dart';

/// A position on Earth in degrees (WGS84, what GPS reports).
class GeoPoint {
  const GeoPoint(this.lat, this.lon);

  /// From the wire format (1e-7 degrees, PROTOCOL.md §3.6.2).
  GeoPoint.fromE7(int latE7, int lonE7) : lat = latE7 / 1e7, lon = lonE7 / 1e7;

  final double lat;
  final double lon;

  int get latE7 => (lat * 1e7).round().clamp(-maxLatE7, maxLatE7);
  int get lonE7 => (lon * 1e7).round().clamp(-maxLonE7, maxLonE7);

  @override
  bool operator ==(Object other) =>
      other is GeoPoint && other.lat == lat && other.lon == lon;
  @override
  int get hashCode => Object.hash(lat, lon);
  @override
  String toString() => '${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}';
}

/// A GPS reading: where, how sure (metres), and when.
class GeoFix {
  const GeoFix(this.point, {required this.accuracyM, required this.at});
  final GeoPoint point;
  final double accuracyM;
  final DateTime at;

  /// Accuracy as the 1-byte wire value (0 unknown, 255 = 255 m or worse).
  int get accuracyByte => accuracyM <= 0 ? 0 : accuracyM.round().clamp(1, 255);

  /// Grid step of [approximate], in degrees of latitude (about 1.1 km).
  static const approxStepDeg = 0.01;

  /// This fix snapped to a grid of about 1.1 km, for "approximate" shares
  /// (DECISIONS #66). The same place always gives the same grid point, so
  /// repeated updates don't average out to the real position. Accuracy
  /// becomes "255 m or worse" on the wire.
  GeoFix approximate() {
    double snap(double v, double step) => (v / step).roundToDouble() * step;
    final lat = snap(point.lat, approxStepDeg).clamp(-90.0, 90.0);
    // Keep the east-west step about as wide as the north-south one.
    final cosLat = math.cos(lat * math.pi / 180).abs();
    final lonStep = approxStepDeg / math.max(cosLat, 0.05);
    var lon = snap(point.lon, lonStep);
    if (lon > 180) lon -= 360;
    if (lon < -180) lon += 360;
    return GeoFix(
      // Exactly what goes on the wire (1e-7 degrees).
      GeoPoint.fromE7((lat * 1e7).round(), (lon * 1e7).round()),
      accuracyM: 1000,
      at: at,
    );
  }
}

/// Spherical-earth helpers. Good to well under 1% at walking distances,
/// which is far better than phone GPS.
abstract final class Geo {
  static const earthRadiusM = 6371008.8;

  static double _rad(double d) => d * math.pi / 180;
  static double _deg(double r) => r * 180 / math.pi;

  /// Great-circle distance in metres (haversine).
  static double distanceM(GeoPoint a, GeoPoint b) {
    final dLat = _rad(b.lat - a.lat);
    final dLon = _rad(b.lon - a.lon);
    final h =
        math.pow(math.sin(dLat / 2), 2) +
        math.cos(_rad(a.lat)) *
            math.cos(_rad(b.lat)) *
            math.pow(math.sin(dLon / 2), 2);
    return 2 * earthRadiusM * math.asin(math.min(1, math.sqrt(h)));
  }

  /// Initial bearing from [a] to [b], degrees clockwise from true north, 0–360.
  static double bearingDeg(GeoPoint a, GeoPoint b) {
    final p1 = _rad(a.lat);
    final p2 = _rad(b.lat);
    final dLon = _rad(b.lon - a.lon);
    final y = math.sin(dLon) * math.cos(p2);
    final x =
        math.cos(p1) * math.sin(p2) -
        math.sin(p1) * math.cos(p2) * math.cos(dLon);
    return (_deg(math.atan2(y, x)) + 360) % 360;
  }

  /// The point [northM] metres north and [eastM] metres east of [p]
  /// (flat-earth approximation; fine for a few km).
  static GeoPoint offset(GeoPoint p, {double northM = 0, double eastM = 0}) {
    final dLat = _deg(northM / earthRadiusM);
    final dLon = _deg(eastM / (earthRadiusM * math.cos(_rad(p.lat))));
    return GeoPoint(p.lat + dLat, p.lon + dLon);
  }

  /// Angle to turn from [headingDeg] to face [bearingDeg], -180..180
  /// (negative = turn left).
  static double turnDeg(double bearingDeg, double headingDeg) =>
      ((bearingDeg - headingDeg + 540) % 360) - 180;

  /// "8 m", "240 m", "1.2 km", "12 km".
  static String formatDistance(double m) {
    if (m < 10) return '${m.round()} m';
    if (m < 1000) return '${(m / 5).round() * 5} m';
    if (m < 10000) return '${(m / 1000).toStringAsFixed(1)} km';
    return '${(m / 1000).round()} km';
  }

  static const _points = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];

  /// "N", "NE", ... for a bearing.
  static String compassPoint(double bearingDeg) =>
      _points[((bearingDeg % 360) / 45).round() % 8];
}
