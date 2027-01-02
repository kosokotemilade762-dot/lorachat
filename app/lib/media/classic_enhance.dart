import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'sr_tiling.dart';

/// Image helpers for the enhancer. Pure Dart (the `image` package), so they
/// run in the web preview, in tests and inside background isolates.

/// Decodes JPEG, PNG, WebP, GIF or BMP bytes into 8-bit RGBA.
/// Returns null if the bytes aren't an image this package can read.
img.Image? decodeRgba(Uint8List bytes) {
  final img.Image? decoded;
  try {
    // Check the size in the header first: a tiny file can claim a huge one.
    final info = img.findDecoderForData(bytes)?.startDecode(bytes);
    if (info == null || info.width * info.height > maxDecodePixels) return null;
    decoded = img.decodeImage(bytes);
  } catch (_) {
    return null;
  }
  if (decoded == null) return null;
  return decoded.convert(format: img.Format.uint8, numChannels: 4);
}

/// The largest picture the enhancer opens (4 megapixels).
const maxDecodePixels = 4 * 1000 * 1000;

/// [src] itself, or a smaller copy if it's over [maxSide].
img.Image fitInside(img.Image src, int maxSide) {
  final longest = src.width > src.height ? src.width : src.height;
  if (longest <= maxSide) return src;
  return img.copyResize(
    src,
    width: (src.width * maxSide / longest).round().clamp(1, maxSide),
    height: (src.height * maxSide / longest).round().clamp(1, maxSide),
    interpolation: img.Interpolation.average,
  );
}

/// Scale that fits the result inside [maxSide] px, at most ×4, at least ×1.
int enhanceScaleFor(int width, int height, int maxSide) {
  final longest = width > height ? width : height;
  if (longest <= 0) return 1;
  final s = maxSide ~/ longest;
  return s < 1 ? 1 : (s > srScale ? srScale : s);
}

/// The non-AI enhancer: bicubic upscale, unsharp mask, small contrast lift.
/// Works everywhere and is the fallback when the model isn't available.
img.Image classicEnhance(
  img.Image rgba, {
  required int scale,
  double sharpen = 0.8,
  int blurRadius = 2,
  double contrast = 1.08,
}) {
  var out = scale == 1
      ? rgba.clone()
      : img.copyResize(
          rgba,
          width: rgba.width * scale,
          height: rgba.height * scale,
          interpolation: img.Interpolation.cubic,
        );
  out = unsharpMask(out, amount: sharpen, radius: blurRadius);
  if (contrast != 1.0) {
    out = img.adjustColor(out, contrast: contrast);
  }
  return out;
}

/// sharp = original + amount × (original − blurred). Alpha is left alone.
img.Image unsharpMask(img.Image rgba, {required double amount, required int radius}) {
  if (amount <= 0 || radius <= 0) return rgba;
  final src = Uint8List.fromList(rgba.getBytes(order: img.ChannelOrder.rgba));
  final blurred = img
      .gaussianBlur(rgba.clone(), radius: radius)
      .getBytes(order: img.ChannelOrder.rgba);
  final out = Uint8List(src.length);
  for (var i = 0; i < src.length; i++) {
    if ((i & 3) == 3) {
      out[i] = src[i];
      continue;
    }
    final v = src[i] + amount * (src[i] - blurred[i]);
    out[i] = v < 0 ? 0 : (v > 255 ? 255 : v.round());
  }
  return img.Image.fromBytes(
    width: rgba.width,
    height: rgba.height,
    bytes: out.buffer,
    numChannels: 4,
  );
}

/// RGBA image → packed RGB floats (0–255) for the model.
Float32List rgbaToRgbFloats(img.Image rgba) {
  final bytes = rgba.getBytes(order: img.ChannelOrder.rgba);
  final n = rgba.width * rgba.height;
  final out = Float32List(n * 3);
  for (var p = 0; p < n; p++) {
    out[p * 3] = bytes[p * 4].toDouble();
    out[p * 3 + 1] = bytes[p * 4 + 1].toDouble();
    out[p * 3 + 2] = bytes[p * 4 + 2].toDouble();
  }
  return out;
}

/// Packed RGB floats + an alpha image of the same size → RGBA image.
/// Model output can go outside 0–255, so it's clamped.
img.Image rgbFloatsToRgba(Float32List rgb, img.Image alphaSource) {
  final w = alphaSource.width;
  final h = alphaSource.height;
  final alpha = alphaSource.getBytes(order: img.ChannelOrder.rgba);
  final out = Uint8List(w * h * 4);
  for (var p = 0; p < w * h; p++) {
    for (var c = 0; c < 3; c++) {
      final v = rgb[p * 3 + c];
      out[p * 4 + c] = v.isNaN ? 0 : (v < 0 ? 0 : (v > 255 ? 255 : v.round()));
    }
    out[p * 4 + 3] = alpha[p * 4 + 3];
  }
  return img.Image.fromBytes(width: w, height: h, bytes: out.buffer, numChannels: 4);
}

/// Full AI pipeline minus the model itself: decode → tile → [runTile] →
/// stitch → fit to [maxSide] → PNG. Runs in a background isolate on phones.
/// Returns null if the bytes aren't an image.
Uint8List? superResolveToPng(
  Uint8List encoded,
  int maxSide,
  SrTileRunner runTile,
) {
  final decoded = decodeRgba(encoded);
  if (decoded == null) return null;
  final src = fitInside(decoded, maxSide);
  final scale = enhanceScaleFor(src.width, src.height, maxSide);

  final rgb = superResolveTiled(rgbaToRgbFloats(src), src.width, src.height, runTile);
  // Alpha isn't something the model knows about: upscale it the plain way.
  final alpha = img.copyResize(
    src,
    width: src.width * srScale,
    height: src.height * srScale,
    interpolation: img.Interpolation.cubic,
  );
  var out = rgbFloatsToRgba(rgb, alpha);
  if (scale != srScale) {
    out = img.copyResize(
      out,
      width: src.width * scale,
      height: src.height * scale,
      interpolation: img.Interpolation.average,
    );
  }
  return img.encodePng(out);
}

/// Classic pipeline end to end. Top-level so it can go through `compute`.
Uint8List? classicEnhanceToPng(ClassicJob job) {
  final decoded = decodeRgba(job.bytes);
  if (decoded == null) return null;
  final src = fitInside(decoded, job.maxSide);
  final scale = enhanceScaleFor(src.width, src.height, job.maxSide);
  return img.encodePng(classicEnhance(src, scale: scale));
}

class ClassicJob {
  const ClassicJob(this.bytes, this.maxSide);
  final Uint8List bytes;
  final int maxSide;
}
