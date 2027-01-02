// The full photo for Bluetooth (docs/design/missed-messages.md part E).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/media/photo_encoder.dart';

import 'image_shrink_test.dart' show FailingEncoder, FakeEncoder;

/// Leaves camera data in the file, as a faulty phone might.
class LeakyEncoder implements ThumbnailEncoder {
  @override
  Future<Uint8List?> encodeWebp(
    Uint8List source, {
    required int maxSide,
    required int quality,
  }) async => withChunk('EXIF');
}

/// A 1024 x 768 WebP with one more part, called [tag].
Uint8List withChunk(String tag) {
  final b = Uint8List(12 + 18 + 8 + 4);
  b.setAll(0, 'RIFF'.codeUnits);
  b.setAll(8, 'WEBPVP8X'.codeUnits);
  b[16] = 10;
  b.setAll(24, [0xFF, 3, 0, 0xFF, 2, 0]);
  b.setAll(30, tag.codeUnits);
  b[34] = 4;
  return b;
}

void main() {
  final source = Uint8List(1000);

  test('1024 px at the best quality that stays near 100 KB', () async {
    final enc = FakeEncoder((side, q) => side * q * 2);
    final p = await PhotoEncoder(enc).make(source);
    expect(enc.calls, [(1024, 80), (1024, 65), (1024, 50)]);
    expect([p!.width, p.height], [1024, 768]);
    expect(p.bytes.length, lessThanOrEqualTo(PhotoEncoder.aim));
  });

  test('a busy photo is sent larger, but never over 300 KB', () async {
    final busy = FakeEncoder((side, q) => side * q * 8);
    final p = await PhotoEncoder(busy).make(source);
    expect([p!.width, p.bytes.length], [640, 640 * 40 * 8]);
    final silly = FakeEncoder((side, q) => side * q * 100);
    expect(await PhotoEncoder(silly).make(source), isNull);
  });

  test('a file the phone can\'t read gives none', () async {
    expect(await PhotoEncoder(FailingEncoder()).make(source), isNull);
  });

  test('E5: never a file with camera data in it', () async {
    expect(hasCameraData(withChunk('EXIF')), isTrue);
    expect(hasCameraData(withChunk('XMP ')), isTrue);
    expect(hasCameraData(withChunk('ICCP')), isFalse);
    expect(await PhotoEncoder(LeakyEncoder()).make(source), isNull);
  });
}
