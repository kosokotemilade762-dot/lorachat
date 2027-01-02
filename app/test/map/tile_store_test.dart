import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/map/map_style.dart';
import 'package:lorachat/map/tile_math.dart';
import 'package:lorachat/map/tile_store.dart';

const anaheim = GeoPoint(33.8, -117.88);

/// The start of a real vector tile (a layer), good enough to be stored.
final tile = Uint8List.fromList([0x1A, 0x02, 0x78, 0x02]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('lorachat_map');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => home.path,
        );
  });
  tearDown(() => home.delete(recursive: true));

  Future<TileProgress> save(
    TileStore s,
    Future<http.Response> Function(http.Request) answer,
  ) => s.download(anaheim, client: MockClient(answer)).last;

  Future<vt.TileResponse> read(TileStore s, TileKey k) =>
      s.sources[MapStyle.source]!.load(vt.TileKey(k.z, k.x, k.y));

  test('saves an area, politely, and reads it back offline', () async {
    final old = Directory('${home.path}/tiles/13');
    await old.create(recursive: true);
    final s = TileStore();
    await s.init();
    expect(await old.exists(), isFalse, reason: 'old picture tiles are gone');
    expect([s.hasTiles, s.hasArea(anaheim)], [false, false]);
    final before = s.version;

    final asked = <http.Request>[];
    var open = 0;
    final p = await save(s, (r) async {
      expect(++open, 1, reason: 'one request at a time');
      asked.add(r);
      await Future<void>.delayed(Duration.zero);
      open--;
      return http.Response.bytes(tile, 200);
    });
    expect([p.finished, p.failed], [true, 0]);
    expect(asked.length, lessThan(100));
    expect(asked.first.url.host, 'tiles.openfreemap.org');
    expect(asked.first.headers['User-Agent'], contains('LoRaChat'));
    expect([s.hasTiles, s.hasArea(anaheim)], [true, true]);
    expect(s.version, isNot(before));

    // A restart: same tiles, nothing downloaded twice.
    final again = TileStore();
    await again.init();
    expect(again.savedTiles, asked.length);
    await save(again, (_) => fail('already saved'));
    final here = await read(again, TilePlan.tileAt(anaheim, 14));
    expect((here as vt.TileResponseData).bytes, tile);
    expect(
      await read(again, TilePlan.tileAt(const GeoPoint(0, 0), 14)),
      isA<vt.TileResponseNotFound>(),
    );

    await again.clear();
    expect([again.hasTiles, again.savedBytes], [false, 0]);
  });

  test('a Wi-Fi login page is not a map', () async {
    final s = TileStore();
    final p = await save(
      s,
      (_) async => http.Response('<html>Accept the terms</html>', 200),
    );
    expect(p.failed, p.total);
    expect(s.hasTiles, isFalse);
  });

  test('empty places count as saved, server errors do not', () async {
    final s = TileStore();
    final center = TilePlan.tileAt(anaheim, 14);
    final p = await save(
      s,
      (r) async => r.url.path.endsWith('/latest/${center.path}')
          ? http.Response('', 204)
          : http.Response('busy', 503),
    );
    expect(p.failed, p.total - 1);
    expect(s.hasArea(anaheim), isTrue);
    expect(await read(s, center), isA<vt.TileResponseNotFound>());
  });

  test('stops at the size limit of one download', () async {
    final big = Uint8List(1000 * 1000)..[0] = 0x1A;
    final s = TileStore();
    final p = await save(s, (_) async => http.Response.bytes(big, 200));
    expect(p.failed, greaterThan(0));
    expect(s.savedBytes, TileStore.maxDownloadBytes);
  });

  test('one answer can not fill the phone, packed or not', () async {
    final huge = Uint8List(TileStore.maxTileBytes + 1)..[0] = 0x1A;
    final packed = Uint8List.fromList(gzip.encode(huge));
    expect(packed.length, lessThan(100 * 1000));
    for (final body in [huge, packed]) {
      final s = TileStore();
      final p = await save(s, (_) async => http.Response.bytes(body, 200));
      expect(p.failed, p.total);
      expect(s.savedBytes, 0);
    }
    // An ordinary packed tile still works.
    final s = TileStore();
    final small = Uint8List.fromList(gzip.encode(tile));
    final p = await save(s, (_) async => http.Response.bytes(small, 200));
    expect(p.failed, 0);
  });

  test('both map styles compile without a skipped layer', () {
    for (final json in [MapStyle.darkJson, MapStyle.lightJson]) {
      final warnings = <String>[];
      final theme = vt.ThemeReader(
        logger: vt.Logger.custom(onWarn: warnings.add),
      ).read(json);
      expect(warnings, isEmpty);
      expect(theme.layers, hasLength((json['layers']! as List).length));
      // No addresses inside: the style can't make the app go online.
      expect(jsonEncode(json), isNot(contains('http')));
    }
  });
}
