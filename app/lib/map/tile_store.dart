import 'package:flutter_map/flutter_map.dart';

import '../geo/geo.dart';
import 'tile_store_web.dart' if (dart.library.io) 'tile_store_io.dart';

/// Download progress: [done] of [total] tiles, [failed] of those.
class TileProgress {
  const TileProgress(this.done, this.total, {this.failed = 0});
  final int done;
  final int total;
  final int failed;
  bool get finished => done >= total;
}

/// Map tiles saved on the phone for use without internet (DECISIONS #56).
/// Tiles come from OpenStreetMap; downloads follow its tile policy.
abstract class TileStore {
  static const urlTemplate = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

  /// Sent with every tile request, as the OSM tile policy asks.
  static const userAgentPackage = 'io.github.kosokotemilade762.lorachat';
  static const attribution = '© OpenStreetMap contributors';

  /// The phone's store (files), or a network-only one in the web preview.
  factory TileStore() => createTileStore();

  /// False in the web preview: tiles load live only.
  bool get canDownload;

  Future<void> init();

  /// Tile provider for the map: saved tiles only on the phone (fix 9); live
  /// tiles in the web preview, which is a design tool, not the product.
  TileProvider get provider;

  int get savedTiles;
  int get savedBytes;

  /// True when the area around [p] has been downloaded.
  bool hasArea(GeoPoint p);

  /// The most detailed zoom saved at [p]. The map enlarges those tiles when
  /// you zoom in further, instead of going blank.
  int nativeZoomAt(GeoPoint p);

  /// Saves the tiles around [center] (TilePlan.plan). Already saved tiles
  /// are skipped. One request at a time, as the tile policy asks.
  Stream<TileProgress> download(GeoPoint center);

  Future<void> clear();
}
