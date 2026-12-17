import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'classic_enhance.dart';
import 'super_resolver.dart';

/// How an image was enhanced. Show "AI enhanced" vs "Enhanced" in the UI:
/// the AI path invents plausible detail, so it's not a true photo.
enum EnhanceMethod { ai, classic }

class EnhancedImage {
  const EnhancedImage({
    required this.png,
    required this.width,
    required this.height,
    required this.method,
  });

  final Uint8List png;
  final int width;
  final int height;
  final EnhanceMethod method;
}

/// Makes a received thumbnail bigger and sharper, fully offline
/// (DECISIONS #87).
///
/// ```dart
/// final enhancer = ImageEnhancer();          // one per app is enough
/// final result = await enhancer.enhance(thumbnailBytes);
/// Image.memory(result.png);
/// ```
///
/// - Phones with the bundled ESRGAN model: AI ×4 super-resolution, run in a
///   background isolate.
/// - Otherwise (web preview, model missing, image too big for the model, or
///   the model fails): bicubic upscale + sharpening, also off the UI thread.
class ImageEnhancer {
  ImageEnhancer({
    this.modelAsset = defaultModelAsset,
    this.maxSide = 1024,
    this.aiMaxInputSide = 160,
    Future<SuperResolver?> Function(String assetKey)? loader,
  }) : _loader = loader ?? loadSuperResolver;

  /// Downloaded by CI into the app bundle (DECISIONS #87, tools/fetch_sr_model.sh).
  static const defaultModelAsset = 'assets/models/esrgan.tflite';

  final String modelAsset;

  /// The enhanced image's longest side is at most this many pixels.
  final int maxSide;

  /// Images with a longer side than this skip the AI path. ESRGAN needs one
  /// run per 40×40 block, so 160 px = 16 runs ≈ 2–8 s on a phone.
  final int aiMaxInputSide;

  final Future<SuperResolver?> Function(String) _loader;
  Future<SuperResolver?>? _resolver;

  /// True if the AI model loaded on this device.
  Future<bool> get hasAi async => (await _getResolver()) != null;

  /// Throws [FormatException] if [encoded] isn't a JPEG/PNG/WebP/GIF/BMP.
  Future<EnhancedImage> enhance(Uint8List encoded) async {
    final size = _peekSize(encoded);
    if (size == null) {
      throw const FormatException('Not a supported image');
    }

    final longest = size.$1 > size.$2 ? size.$1 : size.$2;
    if (longest <= aiMaxInputSide) {
      final resolver = await _getResolver();
      if (resolver != null) {
        try {
          final png = await resolver.enhance(encoded, maxSide: maxSide);
          if (png != null) return _result(png, EnhanceMethod.ai);
        } catch (e) {
          debugPrint('ImageEnhancer: AI path failed ($e); using classic');
        }
      }
    }

    final png = await compute(classicEnhanceToPng, ClassicJob(encoded, maxSide));
    if (png == null) throw const FormatException('Not a supported image');
    return _result(png, EnhanceMethod.classic);
  }

  void dispose() {
    _resolver?.then((r) => r?.dispose());
    _resolver = null;
  }

  Future<SuperResolver?> _getResolver() => _resolver ??= _loader(modelAsset);

  EnhancedImage _result(Uint8List png, EnhanceMethod method) {
    final size = _peekSize(png)!;
    return EnhancedImage(png: png, width: size.$1, height: size.$2, method: method);
  }

  /// Width and height from the file header, without decoding pixels.
  static (int, int)? _peekSize(Uint8List bytes) {
    try {
      final decoder = img.findDecoderForData(bytes);
      final info = decoder?.startDecode(bytes);
      if (info == null || info.width <= 0 || info.height <= 0) return null;
      return (info.width, info.height);
    } catch (_) {
      return null;
    }
  }
}
