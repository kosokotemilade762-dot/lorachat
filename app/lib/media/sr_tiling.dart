import 'dart:typed_data';

/// Tiling for the ESRGAN super-resolution model (DECISIONS #87).
///
/// The model only takes a fixed 50×50 RGB tile and returns 200×200 (×4).
/// To upscale any size, the image is cut into 40×40 blocks. Each block is
/// fed with a 5 px border of its neighbours (edge pixels are repeated at the
/// image border), and only the centre 160×160 of each output is kept. The
/// border hides the seams the model would otherwise leave between tiles.
///
/// Pure Dart (no Flutter, no TFLite) so it can be unit-tested with a fake
/// model and run inside a background isolate.
const int srTileIn = 50;
const int srScale = 4;
const int srTileOut = srTileIn * srScale; // 200
const int srMargin = 5;
const int srStep = srTileIn - 2 * srMargin; // 40

/// Runs the model on one tile.
/// [input] is 50×50×3 floats (0–255, RGB, row-major).
/// [output] must be filled with 200×200×3 floats.
typedef SrTileRunner = void Function(Float32List input, Float32List output);

/// Upscales a packed RGB float image ([width]×[height]×3, values 0–255) by 4.
/// Returns (width·4)×(height·4)×3 floats.
Float32List superResolveTiled(
  Float32List rgb,
  int width,
  int height,
  SrTileRunner runTile,
) {
  assert(rgb.length == width * height * 3);
  final outW = width * srScale;
  final outH = height * srScale;
  final out = Float32List(outW * outH * 3);
  final tileIn = Float32List(srTileIn * srTileIn * 3);
  final tileOut = Float32List(srTileOut * srTileOut * 3);

  const keep = srStep * srScale; // 160
  const offset = srMargin * srScale; // 20

  for (var by = 0; by < height; by += srStep) {
    for (var bx = 0; bx < width; bx += srStep) {
      // Fill the 50×50 input, repeating edge pixels outside the image.
      var i = 0;
      for (var ty = 0; ty < srTileIn; ty++) {
        final sy = _clamp(by - srMargin + ty, height - 1);
        for (var tx = 0; tx < srTileIn; tx++) {
          final sx = _clamp(bx - srMargin + tx, width - 1);
          final s = (sy * width + sx) * 3;
          tileIn[i++] = rgb[s];
          tileIn[i++] = rgb[s + 1];
          tileIn[i++] = rgb[s + 2];
        }
      }

      runTile(tileIn, tileOut);

      // Keep the centre 160×160 of the 200×200 output.
      final dx0 = bx * srScale;
      final dy0 = by * srScale;
      for (var oy = 0; oy < keep; oy++) {
        final dy = dy0 + oy;
        if (dy >= outH) break;
        for (var ox = 0; ox < keep; ox++) {
          final dx = dx0 + ox;
          if (dx >= outW) break;
          final s = ((oy + offset) * srTileOut + (ox + offset)) * 3;
          final d = (dy * outW + dx) * 3;
          out[d] = tileOut[s];
          out[d + 1] = tileOut[s + 1];
          out[d + 2] = tileOut[s + 2];
        }
      }
    }
  }
  return out;
}

/// Number of model runs needed for an image of this size.
int srTileCount(int width, int height) =>
    ((width + srStep - 1) ~/ srStep) * ((height + srStep - 1) ~/ srStep);

int _clamp(int v, int max) => v < 0 ? 0 : (v > max ? max : v);
