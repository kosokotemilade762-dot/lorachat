import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../geo/geo.dart';
import 'tile_math.dart';
import 'tile_store.dart';

TileStore createTileStore() => _FileTileStore();

/// Tiles saved as files under the app's support folder: `tiles/z/x/y.png`.
class _FileTileStore implements TileStore {
  Directory? _dir;
  final Set<String> _saved = {};
  int _bytes = 0;
  late final _OfflineFirstProvider _provider = _OfflineFirstProvider(this);

  @override
  bool get canDownload => true;

  @override
  Future<void> init() async {
    if (_dir != null) return;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory(p.join(base.path, 'tiles'));
      await dir.create(recursive: true);
      _dir = dir;
      await for (final e in dir.list(recursive: true)) {
        if (e is File && e.path.endsWith('.png')) {
          _saved.add(p.relative(e.path, from: dir.path).replaceAll(r'\', '/'));
          _bytes += await e.length();
        }
      }
    } catch (_) {
      // No storage (e.g. widget tests): behave like a network-only map.
    }
  }

  File? _file(String rel) =>
      _dir == null ? null : File(p.join(_dir!.path, rel));

  @override
  TileProvider get provider => _provider;
  @override
  int get savedTiles => _saved.length;
  @override
  int get savedBytes => _bytes;

  @override
  bool hasArea(GeoPoint at) =>
      _saved.contains(TilePlan.tileAt(at, 16).path) ||
      _saved.contains(TilePlan.tileAt(at, 15).path);

  @override
  Stream<TileProgress> download(GeoPoint center) async* {
    await init();
    final tiles = TilePlan.plan(center);
    final client = http.Client();
    var done = 0, failed = 0;
    try {
      yield TileProgress(0, tiles.length);
      for (final t in tiles) {
        if (!_saved.contains(t.path)) {
          final ok = await _fetch(client, t);
          if (!ok) failed++;
        }
        done++;
        yield TileProgress(done, tiles.length, failed: failed);
      }
    } finally {
      client.close();
    }
  }

  Future<bool> _fetch(http.Client client, TileKey t) async {
    final f = _file(t.path);
    if (f == null) return false;
    try {
      final url = TileStore.urlTemplate
          .replaceAll('{z}', '${t.z}')
          .replaceAll('{x}', '${t.x}')
          .replaceAll('{y}', '${t.y}');
      final r = await client
          .get(
            Uri.parse(url),
            headers: {
              'User-Agent': 'flutter_map (${TileStore.userAgentPackage})',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200 || r.bodyBytes.isEmpty) return false;
      await f.parent.create(recursive: true);
      await f.writeAsBytes(r.bodyBytes, flush: true);
      _saved.add(t.path);
      _bytes += r.bodyBytes.length;
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> clear() async {
    final dir = _dir;
    _saved.clear();
    _bytes = 0;
    if (dir == null) return;
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
    } catch (_) {}
  }
}

/// Saved tile if we have it, otherwise the network (flutter_map also keeps
/// tiles you've looked at in its own cache).
class _OfflineFirstProvider extends NetworkTileProvider {
  _OfflineFirstProvider(this.store) : super(silenceExceptions: true);
  final _FileTileStore store;

  @override
  ImageProvider getImageWithCancelLoadingSupport(
    TileCoordinates coordinates,
    TileLayer options,
    Future<void> cancelLoading,
  ) {
    final key = TileKey(coordinates.z, coordinates.x, coordinates.y).path;
    final f = store._saved.contains(key) ? store._file(key) : null;
    if (f != null) return FileImage(f);
    return super.getImageWithCancelLoadingSupport(
      coordinates,
      options,
      cancelLoading,
    );
  }
}
