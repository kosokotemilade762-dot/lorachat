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

  test('a festival-sized area stays well within the 3,000-tile limit', () {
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

  test('an area across the date line is covered on both sides', () {
    final tiles = TilePlan.plan(const GeoPoint(-17.8, 179.9999));
    for (final z in tiles.map((t) => t.z).toSet()) {
      final xs = tiles.where((t) => t.z == z).map((t) => t.x).toSet();
      expect(xs, containsAll([0, (1 << z) - 1]));
      expect(xs.every((x) => x >= 0 && x < 1 << z), isTrue);
    }
    expect(tiles, isNotEmpty);
  });

  test('a big radius drops the most detailed zoom levels', () {
    final tiles = TilePlan.plan(const GeoPoint(51.5, 0), radiusM: 30000);
    expect(tiles.length, lessThanOrEqualTo(TilePlan.maxTiles));
    expect(
      tiles.map((t) => t.z).reduce((a, b) => a > b ? a : b),
      lessThan(TilePlan.maxZoom),
    );
  });
}
