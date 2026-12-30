import 'dart:typed_data';

import '../chat/models/photo.dart';
import '../protocol/payloads.dart' show maxPhotoBytes, maxPhotoSide;
import 'image_shrink.dart';

/// Makes the full photo that goes over Bluetooth
/// (docs/design/missed-messages.md part E). The phone draws it again as a new
/// WebP, so what the camera wrote in the file (place, time, model) is gone.
class PhotoEncoder {
  PhotoEncoder(this.encoder);
  final ThumbnailEncoder encoder;

  /// Small enough to arrive within half a minute or so.
  static const aim = 120 * 1024;

  static const sides = [maxPhotoSide, 800, 640];
  static const qualities = [80, 65, 50, 40];

  /// The best photo within [aim]; else the smallest, if it may be sent at
  /// all. Null if there is none.
  Future<FullPhoto?> make(Uint8List source) async {
    Uint8List? best;
    search:
    for (final side in sides) {
      for (final q in qualities) {
        final out = await encoder.encodeWebp(source, maxSide: side, quality: q);
        if (out == null) return null; // can't decode or encode at all
        if (best == null || out.length < best.length) best = out;
        if (out.length <= aim) break search;
      }
    }
    if (best == null || best.length > maxPhotoBytes) return null;
    final size = webpSize(best);
    if (size == null || hasCameraData(best)) return null;
    return (bytes: best, width: size.$1, height: size.$2);
  }
}

/// Whether a WebP file has a part for camera data (EXIF or XMP).
bool hasCameraData(Uint8List webp) {
  final d = ByteData.sublistView(webp);
  var at = 12;
  while (at + 8 <= webp.length) {
    final tag = String.fromCharCodes(webp.sublist(at, at + 4));
    if (tag == 'EXIF' || tag == 'XMP ') return true;
    final size = d.getUint32(at + 4, Endian.little);
    at += 8 + size + (size & 1);
  }
  return false;
}
