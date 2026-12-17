import 'dart:typed_data';

import 'super_resolver_stub.dart'
    if (dart.library.io) 'super_resolver_tflite.dart' as impl;

/// The on-device AI upscaler (ESRGAN ×4 via TensorFlow Lite).
///
/// Phones only. The web preview has no TFLite, so [loadSuperResolver]
/// returns null there and the enhancer uses the classic path.
abstract class SuperResolver {
  /// Upscales an encoded image ×4 (then fits it inside [maxSide]) and
  /// returns PNG bytes. Throws if the model fails; returns null if the bytes
  /// aren't an image.
  Future<Uint8List?> enhance(Uint8List encoded, {required int maxSide});

  void dispose();
}

/// Loads the model from the app bundle. Returns null when it isn't bundled
/// (e.g. a build where CI couldn't download it) or the platform has no TFLite.
Future<SuperResolver?> loadSuperResolver(String assetKey) =>
    impl.loadSuperResolver(assetKey);
