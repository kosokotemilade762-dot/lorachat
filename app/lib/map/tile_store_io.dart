import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../geo/geo.dart';
import 'map_style.dart';
import 'tile_math.dart';
import 'tile_store.dart';

TileStore createTileStore() => _FileTileStore();

/// Tiles saved as files in the app's support folder:
/// `map_tiles/z/x/y.pbf`. An empty file is a tile with nothing on it.
class _FileTileStore implements TileStore {
  Directory? _dir;
  final Set<String> _saved = {};
  int _bytes = 0;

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
      // Picture tiles from before DECISIONS #96; the map can't use them.
      final old = Directory(p.join(base.path, 'tiles'));
      if (await old.exists()) await old.delete(recursive: true);
      final dir = Directory(p.join(base.path, 'map_tiles'));
      await dir.create(recursive: true);
      _dir = dir;
      await for (final e in dir.list(recursive: true)) {
        if (e is File && e.path.endsWith(_partial)) {
          await e.delete(); // cut off while it was being written
        } else if (e is File && e.path.endsWith(TileKey.extension)) {
          _saved.add(p.relative(e.path, from: dir.path).replaceAll(r'\', '/'));
          _bytes += await e.length();
        }
      }
      _version++;
    } catch (_) {
      // No storage (e.g. widget tests): nothing saved, nothing to draw.
      _init = null;
    }
  }

  File? _file(String rel) =>
      _dir == null ? null : File(p.join(_dir!.path, rel));

  int _version = 0;
  int _sourcesVersion = -1;
  vt.TileProviders _sources = const vt.TileProviders({});

  @override
  int get version => _version;

  @override
  vt.TileProviders get sources {
    if (_sourcesVersion != _version) {
      _sourcesVersion = _version;
      _sources = vt.TileProviders({
        MapStyle.source: _SavedOnlyProvider(this, _version),
      });
    }
    return _sources;
  }

  @override
  bool get hasTiles => _saved.isNotEmpty;
  @override
  int get savedTiles => _saved.length;
  @override
  int get savedBytes => _bytes;

  @override
  bool hasArea(GeoPoint at) =>
      _saved.contains(TilePlan.tileAt(at, TilePlan.maxZoom).path);

  @override
  Stream<TileProgress> download(GeoPoint center, {http.Client? client}) async* {
    await init();
    final tiles = TilePlan.plan(center);
    final web = client ?? http.Client();
    final era = _era;
    final bytesBefore = _bytes;
    var done = 0, failed = 0, changed = false;
    try {
      yield TileProgress(0, tiles.length);
      for (final t in tiles) {
        if (era != _era) return; // the saved map was deleted meanwhile
        if (!_saved.contains(t.path)) {
          final ok =
              _bytes - bytesBefore < TileStore.maxDownloadBytes &&
              await _fetch(web, t);
          if (ok) {
            changed = true;
          } else {
            failed++;
          }
        }
        done++;
        yield TileProgress(done, tiles.length, failed: failed);
      }
    } finally {
      web.close();
      // Also after "Cancel": show what was saved until then.
      if (changed && era == _era) _changed();
    }
  }

  void _changed() {
    _version++;
    // The drawing library remembers "nothing here" for blank places.
    vt.VectorTileLayer.clearMemoryCache();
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
      final ask = http.Request('GET', Uri.parse(url))
        ..headers['User-Agent'] = TileStore.userAgent;
      final r = await client.send(ask).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200 && r.statusCode != 204) {
        await r.stream.listen(null).cancel();
        return false;
      }
      final raw = await _readTile(r.stream)
          .timeout(const Duration(seconds: 20));
      final body = raw == null ? null : tileBody(raw);
      if (body == null) return false;
      if (era != _era) return false;
      // Written next to it and renamed, so a half-written tile never counts.
      await f.parent.create(recursive: true);
      final part = File('${f.path}$_partial');
      await part.writeAsBytes(body, flush: true);
      if (era != _era) {
        await part.delete();
        return false;
      }
      await part.rename(f.path);
      _saved.add(t.path);
      _bytes += body.length;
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
    _changed();
    if (dir == null) return;
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
    } catch (_) {}
  }
}

/// What the server sends, or null as soon as it is too much for a tile.
Future<Uint8List?> _readTile(Stream<List<int>> stream) async {
  final out = BytesBuilder(copy: false);
  await for (final part in stream) {
    if (out.length + part.length > TileStore.maxTileBytes) return null;
    out.add(part);
  }
  return out.takeBytes();
}

/// Unpacked bytes, up to the size of a tile: a small file can unpack to
/// gigabytes.
class _UnpackedTile extends ByteConversionSink {
  final _out = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (_out.length + chunk.length > TileStore.maxTileBytes) {
      throw const FormatException('too big for a map tile');
    }
    _out.add(chunk);
  }

  @override
  void close() {}

  Uint8List get bytes => _out.takeBytes();
}

/// The map data in a server's answer, or null when it isn't map data: Wi-Fi
/// login pages answer every address with a web page and "200 OK".
Uint8List? tileBody(Uint8List body) {
  var b = body;
  if (b.length > 2 && b[0] == 0x1F && b[1] == 0x8B) {
    try {
      final out = _UnpackedTile();
      gzip.decoder.startChunkedConversion(out)
        ..add(b)
        ..close();
      b = out.bytes;
    } on FormatException {
      return null;
    }
  }
  // Every vector tile starts with a layer (protobuf field 3).
  return b.isEmpty || b[0] == 0x1A ? b : null;
}

/// Saved tiles only; anything else is blank (fix 9, DECISIONS #81). Looking
/// at the map never touches the network: the one network use in the app is
/// the explicit "Save this area" download above.
class _SavedOnlyProvider extends vt.VectorTileProvider {
  _SavedOnlyProvider(this.store, int version) : cacheKey = 'saved:$version';
  final _FileTileStore store;

  @override
  final String cacheKey;
  @override
  int get minimumZoom => TilePlan.minZoom;
  @override
  int get maximumZoom => TilePlan.maxZoom;

  /// They're files already; don't copy them into the library's own cache.
  @override
  bool get cacheBytesToDisk => false;

  @override
  Future<vt.TileResponse> load(
    vt.TileKey tile, {
    vt.CancellationToken? cancellation,
  }) async {
    final path = TileKey(tile.z, tile.x, tile.y).path;
    final f = store._saved.contains(path) ? store._file(path) : null;
    if (f == null) return const vt.TileResponseNotFound();
    try {
      final bytes = await f.readAsBytes();
      return bytes.isEmpty
          ? const vt.TileResponseNotFound()
          : vt.TileResponseData(bytes);
    } on FileSystemException {
      return const vt.TileResponseNotFound(); // deleted meanwhile
    }
  }
}
