// Saves one real area from OpenFreeMap with the app's own code and draws it
// (runs in CI only for a commit message with [map]; DECISIONS #96).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:latlong2/latlong.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/map/map_style.dart';
import 'package:lorachat/map/tile_store.dart';

import 'screenshots_test.dart' show framed, loadFonts;

const place = GeoPoint(33.8003, -117.8827); // Angel Stadium, Anaheim

void main() {
  setUpAll(loadFonts);

  testWidgets('real map', (tester) async {
    if (!const bool.fromEnvironment('LIVE_MAP')) return;
    tester.view.physicalSize = const Size(412, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final home = Directory.systemTemp.createTempSync('lorachat_live');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => home.path,
    );
    final tiles = TileStore();
    await tester.runAsync(() async {
      // Widget tests block the network unless it's asked for like this.
      final client = HttpOverrides.runWithHttpOverrides(
        () => IOClient(HttpClient()),
        _RealNetwork(),
      );
      final p = await tiles.download(place, client: client).last;
      debugPrint(
        'LIVE MAP: ${p.done} tiles, ${p.failed} failed, '
        '${(tiles.savedBytes / 1e6).toStringAsFixed(1)} MB',
      );
      expect(p.failed, 0);
    });
    for (final (dark, zoom) in [(true, 16.0), (false, 16.0), (true, 13.0)]) {
      await tester.pumpWidget(
        framed(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: FlutterMap(
              key: ValueKey((dark, zoom)),
              options: MapOptions(
                initialCenter: LatLng(place.lat, place.lon),
                initialZoom: zoom,
              ),
              children: [
                vt.VectorTileLayer(
                  theme: MapStyle.of(isDark: dark),
                  tileProviders: tiles.sources,
                  diskCacheMaximumSizeInBytes: 0,
                  tileFadeDuration: Duration.zero,
                  labelFadeDuration: Duration.zero,
                  logger: const vt.Logger.console(),
                ),
              ],
            ),
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.runAsync(() async {
        final image = await tester
            .renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')))
            .toImage();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        // Into the log: that's how the picture gets out of CI.
        final text = base64.encode(png!.buffer.asUint8List());
        for (var i = 0; i < text.length; i += 4000) {
          final end = i + 4000 > text.length ? text.length : i + 4000;
          // ignore: avoid_print
          print('SHOT ${dark ? 'dark' : 'light'}$zoom ${text.substring(i, end)}');
        }
      });
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    home.deleteSync(recursive: true);
  });
}

class _RealNetwork extends HttpOverrides {}
