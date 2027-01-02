import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Thumbnail images for DMs (PROTOCOL.md §3.8, DECISIONS #67).
///
/// A picked photo is shrunk ONCE to a tiny lossy WebP that fits [thumbnailBudget].
/// The final bytes are kept and reused for every retry; nothing is re-encoded.

/// Byte budget of the first release: 900 B = 1 offer + 5 chunk frames.
const int thumbnailBudget = 900;

/// Longest side of a thumbnail, in pixels.
const int thumbnailMaxSide = 64;

/// A shrunk image ready to send.
class Thumbnail {
  const Thumbnail({
    required this.bytes,
    required this.width,
    required this.height,
    this.quality = 0,
  });
  final Uint8List bytes; // WebP file
  final int width;
  final int height;
  final int quality; // encoder quality it was made with (0 = unknown)

  int get size => bytes.length;
}

/// Turns any photo (JPEG, PNG, HEIC... whatever the platform decodes) into a
/// lossy WebP whose longest side is [maxSide] pixels, at [quality] (1–100).
/// Returns null if the platform can't do it.
abstract class ThumbnailEncoder {
  Future<Uint8List?> encodeWebp(
    Uint8List source, {
    required int maxSide,
    required int quality,
  });
}

/// The shrink loop: tries smaller sides and lower qualities until the result
/// fits the budget.
class ImageShrinker {
  ImageShrinker(this.encoder, {this.budget = thumbnailBudget});

  final ThumbnailEncoder encoder;
  final int budget;

  /// Sides and qualities, best first. 64 px at quality 80 is usually ~1–2 KB
  /// for a busy photo, so most photos land around 64 px / quality 40–60.
  static const sides = [64, 56, 48, 40, 32];
  static const qualities = [80, 70, 60, 50, 40, 30, 20];

  /// The best thumbnail that fits [budget], or null if even the smallest
  /// setting is too big (or the photo couldn't be decoded).
  Future<Thumbnail?> shrink(Uint8List source) async {
    for (final side in sides) {
      for (final q in qualities) {
        final out = await encoder.encodeWebp(source, maxSide: side, quality: q);
        if (out == null) return null; // can't decode or encode at all
        if (out.length <= budget) {
          final dims = webpSize(out);
          if (dims == null) return null;
          return Thumbnail(
            bytes: out,
            width: dims.$1,
            height: dims.$2,
            quality: q,
          );
        }
      }
    }
    return null;
  }
}

/// False for a picture whose header claims a huge size. Bytes that aren't a
/// known picture are fine: they just don't show.
bool isSmallImage(Uint8List bytes, {int maxSide = 1024}) {
  // HEIC and AVIF: the phone can open them, but nothing here reads their size.
  if (bytes.length > 8 &&
      String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp') {
    return false;
  }
  // The canvas size of an extended WebP, which the package below skips.
  final webp = webpSize(bytes);
  if (webp != null && (webp.$1 > maxSide || webp.$2 > maxSide)) return false;
  try {
    final info = img.findDecoderForData(bytes)?.startDecode(bytes);
    return info == null || (info.width <= maxSide && info.height <= maxSide);
  } catch (_) {
    return true;
  }
}

/// Width and height of a WebP file, read from its header, or null if [b]
/// isn't a WebP file we understand. Handles all three kinds: VP8 (lossy),
/// VP8L (lossless) and VP8X (extended).
(int, int)? webpSize(Uint8List b) {
  if (b.length < 30) return null;
  String tag(int o) => String.fromCharCodes(b.sublist(o, o + 4));
  if (tag(0) != 'RIFF' || tag(8) != 'WEBP') return null;
  int u24(int o) => b[o] | (b[o + 1] << 8) | (b[o + 2] << 16);
  switch (tag(12)) {
    case 'VP8 ':
      // Frame header after the 3-byte frame tag and start code 9D 01 2A.
      if (b[23] != 0x9D || b[24] != 0x01 || b[25] != 0x2A) return null;
      return ((b[26] | (b[27] << 8)) & 0x3FFF, (b[28] | (b[29] << 8)) & 0x3FFF);
    case 'VP8L':
      if (b[20] != 0x2F) return null;
      final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
      return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
    case 'VP8X':
      return (u24(24) + 1, u24(27) + 1);
    default:
      return null;
  }
}
