import 'dart:math' as math;

import '../geo/geo.dart';

/// One slippy-map tile (OpenStreetMap numbering).
class TileKey {
  const TileKey(this.z, this.x, this.y);
  final int z;
  final int x;
  final int y;

  static const extension = '.pbf';
  String get path => '$z/$x/$y$extension';

  @override
  bool operator ==(Object other) =>
      other is TileKey && other.z == z && other.x == x && other.y == y;
  @override
  int get hashCode => Object.hash(z, x, y);
  @override
  String toString() => path;
}

/// Which tiles to save for an area. Vector tiles stop at zoom 14 and are
/// drawn larger beyond it, so a big area needs few of them; OpenFreeMap allows
/// up to 3,000 per download (DECISIONS #96).
abstract final class TilePlan {
  static const minZoom = 6;
  static const maxZoom = 14;
  static const maxTiles = 250;

  /// Default download radius: a festival site and the way there.
  static const defaultRadiusM = 5000.0;

  static int tileX(double lon, int z) =>
      (((lon + 180) % 360) / 360 * (1 << z)).floor().clamp(0, (1 << z) - 1);

  static int tileY(double lat, int z) {
    final r = lat.clamp(-85.0511, 85.0511) * math.pi / 180;
    final y = (1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2;
    return (y * (1 << z)).floor().clamp(0, (1 << z) - 1);
  }

  /// Tiles covering [radiusM] around [center], lowest zoom first. Stops
  /// before the zoom level that would go over [maxTiles], so the most
  /// detailed levels are the ones dropped.
  static List<TileKey> plan(
    GeoPoint center, {
    double radiusM = defaultRadiusM,
    int fromZoom = minZoom,
    int toZoom = maxZoom,
    int cap = maxTiles,
  }) {
    final nw = Geo.offset(center, northM: radiusM, eastM: -radiusM);
    final se = Geo.offset(center, northM: -radiusM, eastM: radiusM);
    final out = <TileKey>[];
    for (var z = fromZoom; z <= toZoom; z++) {
      final x0 = tileX(nw.lon, z), x1 = tileX(se.lon, z);
      final y0 = tileY(nw.lat, z), y1 = tileY(se.lat, z);
      final level = <TileKey>[
        // x0 > x1: the area crosses the date line.
        for (var x = x0; x <= (x0 > x1 ? x1 + (1 << z) : x1); x++)
          for (var y = y0; y <= y1; y++) TileKey(z, x % (1 << z), y),
      ];
      if (out.length + level.length > cap) break;
      out.addAll(level);
    }
    return out;
  }

  /// The tile that holds [p] at zoom [z] (to check whether an area is saved).
  static TileKey tileAt(GeoPoint p, int z) =>
      TileKey(z, tileX(p.lon, z), tileY(p.lat, z));
}
