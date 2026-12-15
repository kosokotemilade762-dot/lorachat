// The thumbnail shrink loop and the WebP size reader (lib/media/image_shrink.dart).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/media/image_shrink.dart';

/// Pretends to encode: output size shrinks with side and quality, and the
/// bytes are a minimal VP8X WebP header so webpSize can read them.
class FakeEncoder implements ThumbnailEncoder {
  FakeEncoder(this.sizeOf);
  final int Function(int side, int quality) sizeOf;
  final calls = <(int, int)>[];

  @override
  Future<Uint8List?> encodeWebp(
    Uint8List source, {
    required int maxSide,
    required int quality,
  }) async {
    calls.add((maxSide, quality));
    final n = sizeOf(maxSide, quality);
    final b = Uint8List(n < 30 ? 30 : n);
    b.setAll(0, 'RIFF'.codeUnits);
    b.setAll(8, 'WEBPVP8X'.codeUnits);
    // Landscape 4:3: width = side, height = side * 3 / 4 (stored minus one).
    final w = maxSide - 1, h = maxSide * 3 ~/ 4 - 1;
    b.setAll(24, [w & 0xFF, (w >> 8) & 0xFF, 0, h & 0xFF, (h >> 8) & 0xFF, 0]);
    return b;
  }
}

class FailingEncoder implements ThumbnailEncoder {
  @override
  Future<Uint8List?> encodeWebp(
    Uint8List source, {
    required int maxSide,
    required int quality,
  }) async => null;
}

void main() {
  final photo = Uint8List(1000);

  test('first setting that fits wins, and its size is reported', () async {
    // 64 px: 30 bytes per quality point -> quality 20 gives 600, 30 gives 900.
    final enc = FakeEncoder((side, q) => side * q * 30 ~/ 64);
    final t = await ImageShrinker(enc).shrink(photo);
    expect(t, isNotNull);
    expect(t!.size, lessThanOrEqualTo(thumbnailBudget));
    expect((t.width, t.height, t.quality), (64, 48, 30));
    expect(enc.calls.first, (64, 80)); // best quality tried first
  });

  test('falls back to smaller sides when 64 px never fits', () async {
    final enc = FakeEncoder((side, q) => side >= 56 ? 2000 : 700);
    final t = await ImageShrinker(enc).shrink(photo);
    expect((t!.width, t.quality), (48, 80));
  });

  test('null when nothing fits or the photo cannot be decoded', () async {
    expect(
      await ImageShrinker(FakeEncoder((_, _) => 5000)).shrink(photo),
      isNull,
    );
    expect(await ImageShrinker(FailingEncoder()).shrink(photo), isNull);
  });

  test('a bigger budget for the future 3 KB tier', () async {
    final enc = FakeEncoder((side, q) => side * q * 35 ~/ 64); // 2800 B at q80
    final t = await ImageShrinker(enc, budget: 3072).shrink(photo);
    expect((t!.width, t.quality), (64, 80));
  });

  group('webpSize reads real files (made with libwebp via Pillow)', () {
    Uint8List fx(String name) =>
        File('test/media/fixtures/$name').readAsBytesSync();
    test(
      'lossy VP8',
      () => expect(webpSize(fx('sunset_64x48.webp')), (64, 48)),
    );
    test(
      'lossless VP8L',
      () => expect(webpSize(fx('lossless_30x20.webp')), (30, 20)),
    );
    test(
      'extended VP8X with alpha',
      () => expect(webpSize(fx('alpha_17x300.webp')), (17, 300)),
    );
    test('not a WebP file', () {
      expect(webpSize(Uint8List(40)), isNull);
      expect(webpSize(Uint8List(5)), isNull);
    });
    test('the lossy fixture fits the thumbnail budget', () {
      expect(
        fx('sunset_64x48.webp').length,
        lessThanOrEqualTo(thumbnailBudget),
      );
    });
  });
}
