import 'package:flutter_map/flutter_map.dart';

import '../geo/geo.dart';
import 'tile_store.dart';

TileStore createTileStore() => _WebTileStore();

/// Web preview: no files, tiles load live (the browser caches them).
class _WebTileStore implements TileStore {
  late final TileProvider _provider = NetworkTileProvider();
  @override
  bool get canDownload => false;
  @override
  Future<void> init() async {}
  @override
  TileProvider get provider => _provider;
  @override
  int get savedTiles => 0;
  @override
  int get savedBytes => 0;
  @override
  bool hasArea(GeoPoint p) => false;
  @override
  int nativeZoomAt(GeoPoint p) => 19;
  @override
  Stream<TileProgress> download(GeoPoint center) => const Stream.empty();
  @override
  Future<void> clear() async {}
}
