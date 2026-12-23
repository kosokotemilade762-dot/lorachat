// Splitting and reassembling images (PROTOCOL.md §3.8.1).
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/media/image_chunks.dart';
import 'package:lorachat/protocol/image_payloads.dart';

Uint8List randomImage(int n, int seed) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  test('chunk counts match the spec formula', () {
    expect(imageChunkCount(1), 1);
    expect(imageChunkCount(123), 1);
    expect(imageChunkCount(124), 2);
    expect(imageChunkCount(291), 2);
    expect(imageChunkCount(292), 3);
    expect(imageChunkCount(900), 6); // first-release budget: offer + 5 frames
    expect(imageChunkCount(3072), 19);
    expect(() => imageChunkCount(0), throwsArgumentError);
    expect(() => imageChunkCount(3073), throwsArgumentError);
  });

  for (final size in [1, 122, 123, 124, 291, 292, 900, 3072]) {
    test('split + reassemble in random order, $size bytes', () {
      final img = randomImage(size, size);
      final parts = splitImage(img);
      expect(parts.length, imageChunkCount(size));
      expect(parts.first.length, min(size, imageChunk0Bytes));
      for (final p in parts.skip(1).take(max(0, parts.length - 2))) {
        expect(p.length, imageChunkBytes);
      }
      final a = ImageAssembly(
        size: size,
        hash8: imageHash8(img),
        chunk0: parts[0],
      );
      final order = List.generate(parts.length - 1, (i) => i + 1)
        ..shuffle(Random(size));
      for (final i in order) {
        expect(a.isComplete, isFalse);
        expect(a.add(i, parts[i]), isTrue);
        expect(a.add(i, parts[i]), isFalse); // duplicate ignored
      }
      expect(a.isComplete, isTrue);
      expect(a.missing, isEmpty);
      expect(a.bytes, img);
    });
  }

  test('wrong lengths and indexes are refused', () {
    final img = randomImage(400, 1);
    final parts = splitImage(img);
    final a = ImageAssembly(size: 400, hash8: imageHash8(img));
    expect(a.add(1, Uint8List(10)), isFalse);
    expect(a.add(9, parts[1]), isFalse);
    expect(a.add(-1, parts[1]), isFalse);
    expect(a.missing, [1, 2]);
  });

  test('a hash mismatch gives no image', () {
    final img = randomImage(500, 2);
    final parts = splitImage(img);
    final a = ImageAssembly(size: 500, hash8: Uint8List(8), chunk0: parts[0]);
    for (var i = 1; i < parts.length; i++) {
      a.add(i, parts[i]);
    }
    expect(a.isComplete, isTrue);
    expect(a.bytes, isNull);
  });

  test('partial bytes keep received chunks in place, zeros elsewhere', () {
    final img = randomImage(500, 3);
    final parts = splitImage(img);
    final a = ImageAssembly(size: 500, hash8: imageHash8(img), chunk0: parts[0])
      ..add(2, parts[2]);
    final p = a.partialBytes();
    expect(p.sublist(0, 123), img.sublist(0, 123));
    expect(p.sublist(123, 291), everyElement(0));
    expect(p.sublist(291, 459), img.sublist(291, 459));
  });

  test('bitmaps round-trip and skip chunk 0 / bits past the end', () {
    final bm = imageBitmap([1, 7, 8, 18], 19);
    expect(bm.length, 3);
    expect(imageBitmapIndexes(bm, 19), [1, 7, 8, 18]);
    expect(imageBitmapIndexes(Uint8List.fromList([0xFF]), 6), [1, 2, 3, 4, 5]);
    expect(() => imageBitmap([0], 6), throwsArgumentError);
    expect(() => imageBitmap([6], 6), throwsArgumentError);
  });
}
