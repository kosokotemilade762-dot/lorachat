import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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
  late final _SavedOnlyProvider _provider = _SavedOnlyProvider(this);

  @override
  bool get canDownload => true;

  @override
  Future<void> init() => _init ??= _load();

  /// Shared, so two callers don't count every file twice.
  Future<void>? _init;

  /// Goes up with every [clear]: a download from before it must not write.
  int _era = 0;

  static const _partial = '.part';

  Future<void> _load() async {
    _saved.clear();
    _bytes = 0;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory(p.join(base.path, 'tiles'));
      await dir.create(recursive: true);
      _dir = dir;
      await for (final e in dir.list(recursive: true)) {
        if (e is File && e.path.endsWith(_partial)) {
          await e.delete(); // cut off while it was being written
        } else if (e is File && e.path.endsWith('.png')) {
          _saved.add(p.relative(e.path, from: dir.path).replaceAll(r'\', '/'));
          _bytes += await e.length();
        }
      }
    } catch (_) {
      // No storage (e.g. widget tests): behave like a network-only map.
      _init = null;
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
  bool hasArea(GeoPoint at) {
    // Far north an area fits in few tiles and big areas lose the detailed
    // levels, so look for the most detailed level a download would keep.
    final plan = TilePlan.plan(at);
    final top = plan.isEmpty ? TilePlan.minZoom : plan.last.z;
    return _saved.contains(TilePlan.tileAt(at, top).path) ||
        _saved.contains(TilePlan.tileAt(at, 16).path) ||
        _saved.contains(TilePlan.tileAt(at, 15).path);
  }

  @override
  int nativeZoomAt(GeoPoint p) {
    for (var z = TilePlan.maxZoom; z >= TilePlan.minZoom; z--) {
      if (_saved.contains(TilePlan.tileAt(p, z).path)) return z;
    }
    return TilePlan.maxZoom;
  }

  @override
  Stream<TileProgress> download(GeoPoint center) async* {
    await init();
    final tiles = TilePlan.plan(center);
    final client = http.Client();
    var done = 0, failed = 0;
    final era = _era;
    try {
      yield TileProgress(0, tiles.length);
      for (final t in tiles) {
        if (era != _era) return; // the saved map was deleted meanwhile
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
    final era = _era;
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
      if (era != _era) return false;
      // Written next to it and renamed, so a half-written tile never counts.
      await f.parent.create(recursive: true);
      final part = File('${f.path}$_partial');
      await part.writeAsBytes(r.bodyBytes, flush: true);
      if (era != _era) {
        await part.delete();
        return false;
      }
      await part.rename(f.path);
      _saved.add(t.path);
      _bytes += r.bodyBytes.length;
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> clear() async {
    _era++;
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

/// Saved tiles only; anything else is blank (fix 9, DECISIONS #81). Looking
/// at the map never touches the network: the one network use in the app is
/// the explicit "Save this area" download above.
class _SavedOnlyProvider extends TileProvider {
  _SavedOnlyProvider(this.store);
  final _FileTileStore store;

  /// A 1×1 transparent PNG for tiles that aren't saved.
  static final _blank = MemoryImage(
    Uint8List.fromList(const [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0B, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x60, 0x00, 0x02, 0x00,
      0x00, 0x05, 0x00, 0x01, 0x7A, 0x5E, 0xAB, 0x3F, 0x00, 0x00, 0x00, 0x00,
      0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]),
  );

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final key = TileKey(coordinates.z, coordinates.x, coordinates.y).path;
    final f = store._saved.contains(key) ? store._file(key) : null;
    return f != null ? FileImage(f) : _blank;
  }
}
