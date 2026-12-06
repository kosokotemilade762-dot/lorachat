import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/map/tile_math.dart';

void main() {
  test('known tile numbers (OSM wiki example)', () {
    // Berlin TV tower area, zoom 13.
    expect(TilePlan.tileX(13.4111, 13), 4401);
    expect(TilePlan.tileY(52.5206, 13), 2686);
    expect(TilePlan.tileAt(const GeoPoint(0, 0), 1), const TileKey(1, 1, 1));
  });

  test('a festival-sized area stays within the 250-tile policy', () {
    for (final c in const [
      GeoPoint(51.5079, -0.1657),
      GeoPoint(-33.86, 151.21),
      GeoPoint(64.14, -21.94), // far north: tiles are smaller in metres
    ]) {
      final tiles = TilePlan.plan(c);
      expect(tiles.length, lessThanOrEqualTo(TilePlan.maxTiles));
      expect(tiles.first.z, TilePlan.minZoom);
      expect(tiles.toSet(), hasLength(tiles.length));
      // The center is covered at every saved zoom.
      for (final z in tiles.map((t) => t.z).toSet()) {
        expect(tiles, contains(TilePlan.tileAt(c, z)));
      }
    }
  });

  test('a big radius drops the most detailed zoom levels', () {
    final tiles = TilePlan.plan(const GeoPoint(51.5, 0), radiusM: 5000);
    expect(tiles.length, lessThanOrEqualTo(TilePlan.maxTiles));
    expect(
      tiles.map((t) => t.z).reduce((a, b) => a > b ? a : b),
      lessThan(TilePlan.maxZoom),
    );
  });
}
