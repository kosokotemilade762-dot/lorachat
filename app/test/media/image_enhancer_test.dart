import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lorachat/media/classic_enhance.dart';
import 'package:lorachat/media/image_enhancer.dart';
import 'package:lorachat/media/sr_tiling.dart';
import 'package:lorachat/media/super_resolver.dart';

/// Stand-in for ESRGAN: nearest-neighbour ×4 of the 50×50 tile.
void nearestTile(Float32List input, Float32List output) {
  for (var y = 0; y < srTileOut; y++) {
    for (var x = 0; x < srTileOut; x++) {
      final s = ((y ~/ srScale) * srTileIn + (x ~/ srScale)) * 3;
      final d = (y * srTileOut + x) * 3;
      output[d] = input[s];
      output[d + 1] = input[s + 1];
      output[d + 2] = input[s + 2];
    }
  }
}

/// A test pattern with detail everywhere, so a misplaced tile shows up.
img.Image pattern(int w, int h, {bool alpha = false}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      im.setPixelRgba(x, y, (x * 7) % 256, (y * 11) % 256, (x * y) % 256,
          alpha ? (x + y) % 256 : 255);
    }
  }
  return im;
}

Uint8List png(img.Image im) => img.encodePng(im);
Uint8List jpg(img.Image im) => img.encodeJpg(im, quality: 40);

class FakeResolver implements SuperResolver {
  FakeResolver({this.fail = false});
  final bool fail;
  int calls = 0;
  bool disposed = false;

  @override
  Future<Uint8List?> enhance(Uint8List encoded, {required int maxSide}) async {
    calls++;
    if (fail) throw StateError('model crashed');
    return superResolveToPng(encoded, maxSide, nearestTile);
  }

  @override
  void dispose() => disposed = true;
}

void main() {
  group('superResolveTiled', () {
    for (final size in const [(50, 50), (40, 40), (37, 83), (96, 64), (1, 1)]) {
      test('stitches tiles with no seams at ${size.$1}x${size.$2}', () {
        final (w, h) = size;
        final src = pattern(w, h);
        final rgb = rgbaToRgbFloats(src);
        final out = superResolveTiled(rgb, w, h, nearestTile);

        expect(out.length, w * 4 * h * 4 * 3);
        // With a nearest-neighbour "model", tiling must give exactly the
        // nearest-neighbour upscale of the whole image.
        for (var y = 0; y < h * 4; y++) {
          for (var x = 0; x < w * 4; x++) {
            final s = ((y ~/ 4) * w + (x ~/ 4)) * 3;
            final d = (y * w * 4 + x) * 3;
            expect(out[d], rgb[s], reason: 'R at $x,$y');
            expect(out[d + 1], rgb[s + 1], reason: 'G at $x,$y');
            expect(out[d + 2], rgb[s + 2], reason: 'B at $x,$y');
          }
        }
      });
    }

    test('tile count', () {
      expect(srTileCount(40, 40), 1);
      expect(srTileCount(41, 40), 2);
      expect(srTileCount(96, 96), 9);
      expect(srTileCount(160, 160), 16);
    });
  });

  group('classic helpers', () {
    test('scale fits maxSide, between x1 and x4', () {
      expect(enhanceScaleFor(64, 64, 1024), 4);
      expect(enhanceScaleFor(300, 200, 1024), 3);
      expect(enhanceScaleFor(600, 100, 1024), 1);
      expect(enhanceScaleFor(2000, 2000, 1024), 1);
    });

    test('unsharp mask leaves flat areas alone and boosts edges', () {
      final flat = img.Image(width: 20, height: 20, numChannels: 4)
        ..clear(img.ColorRgba8(100, 150, 200, 255));
      final flatOut = unsharpMask(flat, amount: 1, radius: 2);
      // The image package's blur rounds slightly, so allow a tiny drift.
      expect(flatOut.getPixel(10, 10).r, closeTo(100, 3));
      expect(flatOut.getPixel(10, 10).b, closeTo(200, 5));

      final edge = img.Image(width: 20, height: 20, numChannels: 4);
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 20; x++) {
          final v = x < 10 ? 80 : 180;
          edge.setPixelRgba(x, y, v, v, v, 255);
        }
      }
      final edgeOut = unsharpMask(edge, amount: 1, radius: 2);
      expect(edgeOut.getPixel(9, 10).r, lessThan(80)); // dark side darker
      expect(edgeOut.getPixel(10, 10).r, greaterThan(180)); // light side lighter
    });

    test('AI pipeline keeps alpha and fits maxSide', () {
      final out = superResolveToPng(png(pattern(30, 20, alpha: true)), 1024, nearestTile)!;
      final im = img.decodePng(out)!;
      expect((im.width, im.height), (120, 80));
      expect(im.getPixel(0, 0).a, lessThan(40)); // source alpha 0 here
      expect(im.getPixel(119, 79).a, lessThan(255));

      final small = img.decodePng(superResolveToPng(png(pattern(30, 20)), 60, nearestTile)!)!;
      expect((small.width, small.height), (60, 40));
    });
  });

  group('ImageEnhancer', () {
    test('uses the classic path when there is no model', () async {
      final e = ImageEnhancer(loader: (_) async => null);
      final r = await e.enhance(jpg(pattern(64, 48)));
      expect(r.method, EnhanceMethod.classic);
      expect((r.width, r.height), (256, 192));
      expect(img.decodePng(r.png)!.width, 256);
      expect(await e.hasAi, isFalse);
    });

    test('uses the model when it loads', () async {
      final fake = FakeResolver();
      final e = ImageEnhancer(loader: (_) async => fake);
      final r = await e.enhance(png(pattern(50, 50)));
      expect(r.method, EnhanceMethod.ai);
      expect((r.width, r.height), (200, 200));
      expect(fake.calls, 1);
      e.dispose();
      await Future<void>.delayed(Duration.zero); // dispose runs after the load future
      expect(fake.disposed, isTrue);
    });

    test('falls back to classic if the model throws', () async {
      final e = ImageEnhancer(loader: (_) async => FakeResolver(fail: true));
      final r = await e.enhance(png(pattern(50, 50)));
      expect(r.method, EnhanceMethod.classic);
      expect((r.width, r.height), (200, 200));
    });

    test('skips the model for images bigger than a thumbnail', () async {
      final fake = FakeResolver();
      final e = ImageEnhancer(loader: (_) async => fake, aiMaxInputSide: 160);
      final r = await e.enhance(png(pattern(200, 100)));
      expect(r.method, EnhanceMethod.classic);
      expect(fake.calls, 0);
      expect((r.width, r.height), (800, 400));
    });

    test('loads the model once', () async {
      var loads = 0;
      final e = ImageEnhancer(loader: (_) async {
        loads++;
        return FakeResolver();
      });
      await e.enhance(png(pattern(20, 20)));
      await e.enhance(png(pattern(20, 20)));
      expect(loads, 1);
    });

    // The real thumbnails the app sends (ImageShrinker): lossy WebP, ≤ 64 px.
    for (final (file, w, h) in const [
      ('sunset_64x48.webp', 64, 48),
      ('alpha_17x300.webp', 17, 300),
      ('lossless_30x20.webp', 30, 20),
    ]) {
      test('enhances the WebP fixture $file', () async {
        final bytes = File('test/media/fixtures/$file').readAsBytesSync();
        final fake = FakeResolver();
        final e = ImageEnhancer(loader: (_) async => fake);
        final r = await e.enhance(bytes);
        final small = (w > h ? w : h) <= 160;
        expect(r.method, small ? EnhanceMethod.ai : EnhanceMethod.classic);
        final scale = enhanceScaleFor(w, h, 1024);
        expect((r.width, r.height), (w * scale, h * scale));
      });
    }

    test('rejects bytes that are not an image', () async {
      final e = ImageEnhancer(loader: (_) async => null);
      expect(
        () => e.enhance(Uint8List(0)),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
