import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'image_shrink.dart';

/// WebP encoding through Android's own encoder (Bitmap.compress), via the
/// `lorachat/thumbnail` channel in MainActivity.kt (DECISIONS #68).
///
/// We don't use a plugin such as flutter_image_compress: it needs CocoaPods on
/// iOS, and the iOS build is Swift Package Manager only (DECISIONS #45). iOS
/// has no built-in WebP encoder, so for now only Android can SEND thumbnails;
/// every platform can show them.
class AndroidThumbnailEncoder implements ThumbnailEncoder {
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

/// Lets the user choose a photo with Android's own picker (no storage
/// permission needed). Returns the file's bytes, or null if they cancelled.
/// Throws [PlatformException] if the photo couldn't be read, and
/// [MissingPluginException] where there's no picker (tests, other platforms).
Future<Uint8List?> pickPhotoAndroid() =>
    AndroidThumbnailEncoder._channel.invokeMethod<Uint8List>('pickImage');

/// The encoder for this platform, or null where thumbnails can't be made yet.
ThumbnailEncoder? platformThumbnailEncoder() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android
    ? AndroidThumbnailEncoder()
    : null;
