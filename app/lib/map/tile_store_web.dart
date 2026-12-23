import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:http/http.dart' as http;

import '../geo/geo.dart';
import 'map_style.dart';
import 'tile_math.dart';
import 'tile_store.dart';

TileStore createTileStore() => _WebTileStore();

/// Web preview: no files, tiles load live (the browser caches them).
class _WebTileStore implements TileStore {
  @override
  late final vt.TileProviders sources = vt.TileProviders({
    MapStyle.source: vt.NetworkVectorTileProvider(
      urlTemplate: TileStore.urlTemplate,
      maximumZoom: TilePlan.maxZoom,
    ),
  });
  @override
  int get version => 0;
  @override
  bool get hasTiles => true;
  @override
  bool get canDownload => false;
  @override
  Future<void> init() async {}
  @override
  int get savedTiles => 0;
  @override
  int get savedBytes => 0;
  @override
  bool hasArea(GeoPoint p) => false;
  @override
  Stream<TileProgress> download(GeoPoint center, {http.Client? client}) =>
      const Stream.empty();
  @override
  Future<void> clear() async {}
}
