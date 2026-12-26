import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:http/http.dart' as http;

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

/// Map tiles saved on the phone for use without internet (DECISIONS #96).
/// They come from OpenFreeMap, whose terms allow this: per download at most
/// 3,000 tiles and 50 MB, at most 4 requests at a time, started by the user,
/// with a User-Agent that names the app (https://openfreemap.org/tos/).
abstract class TileStore {
  static const urlTemplate =
      'https://tiles.openfreemap.org/planet/latest/{z}/{x}/{y}.pbf';

  /// Sent with every tile request, as OpenFreeMap's terms ask.
  static const userAgent =
      'LoRaChat (io.github.kosokotemilade762.lorachat; '
      '+https://github.com/kosokotemilade762-dot/lorachat)';

  /// Most data one download may fetch (the terms' limit is 50 MB).
  static const maxDownloadBytes = 48 * 1000 * 1000;

  /// And one tile, unpacked: real ones are well under 1 MB.
  static const maxTileBytes = 4 * 1000 * 1000;

  /// OpenMapTiles and OpenStreetMap must be credited wherever the map shows.
  static const attribution = 'OpenFreeMap © OpenMapTiles © OpenStreetMap';

  /// The phone's store (files), or a network-only one in the web preview.
  factory TileStore() => createTileStore();

  /// False in the web preview: tiles load live only.
  bool get canDownload;

  Future<void> init();

  /// What the map draws from: saved tiles only on the phone (fix 9); live
  /// tiles in the web preview, which is a design tool, not the product.
  vt.TileProviders get sources;

  /// Changes when the saved tiles changed, so the map draws them again.
  int get version;

  /// False when there's nothing to draw a street map from.
  bool get hasTiles;

  int get savedTiles;
  int get savedBytes;

  /// True when the area around [p] has been downloaded.
  bool hasArea(GeoPoint p);

  /// Saves the tiles around [center] (TilePlan.plan). Already saved tiles
  /// are skipped. One request at a time.
  Stream<TileProgress> download(GeoPoint center, {http.Client? client});

  Future<void> clear();
}
