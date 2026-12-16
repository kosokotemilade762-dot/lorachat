import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'image_shrink.dart';

/// WebP encoding and photo picking through the phone's own code, via the
/// `lorachat/thumbnail` channel: `MainActivity.kt` on Android (`Bitmap.compress`)
/// and `AppDelegate.swift` on iOS (ImageIO + libwebp from Swift Package
/// Manager). DECISIONS #68 (Android) and #84 (iOS).
///
/// We don't use a plugin such as flutter_image_compress: it needs CocoaPods on
/// iOS, and the iOS build is Swift Package Manager only (DECISIONS #45). The
/// web preview and desktop have no encoder, so they can only show thumbnails.
class NativeThumbnailEncoder implements ThumbnailEncoder {
  static const _channel = MethodChannel('lorachat/thumbnail');

  @override
  Future<Uint8List?> encodeWebp(
    Uint8List source, {
    required int maxSide,
    required int quality,
  }) async {
    try {
      return await _channel.invokeMethod<Uint8List>('encodeWebp', {
        'source': source,
        'maxSide': maxSide,
        'quality': quality,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

/// Lets the user choose a photo with the phone's own picker (no photo-library
/// permission needed on either platform). Returns the file's bytes, or null if
/// they cancelled. Throws [PlatformException] if the photo couldn't be read,
/// and [MissingPluginException] where there's no picker (tests, web).
Future<Uint8List?> pickPhoto() =>
    NativeThumbnailEncoder._channel.invokeMethod<Uint8List>('pickImage');

/// The encoder for this platform, or null where thumbnails can't be made
/// (web, desktop).
ThumbnailEncoder? platformThumbnailEncoder() =>
    !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)
    ? NativeThumbnailEncoder()
    : null;
