import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the app running with the screen off, so the board stays connected
/// (DECISIONS #117). Android shows a quiet notification meanwhile.
abstract class BackgroundService {
  /// Starts it, or changes what its notification says. False if Android
  /// doesn't allow it right now.
  Future<bool> show(String text);
  Future<void> hide();
}

/// BoardLinkService.kt.
class AndroidBackgroundService implements BackgroundService {
  static const _channel = MethodChannel('lorachat/background');

  /// An iPhone keeps Bluetooth apps going itself; the web has no Bluetooth.
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> show(String text) async {
    try {
      return await _channel.invokeMethod<bool>('show', text) ?? false;
    } on MissingPluginException {
      return false; // tests
    } on PlatformException catch (e) {
      debugPrint('Background service: $e');
      return false;
    }
  }

  @override
  Future<void> hide() async {
    try {
      await _channel.invokeMethod<void>('hide');
    } on MissingPluginException {
      // Tests.
    } on PlatformException catch (e) {
      debugPrint('Background service: $e');
    }
  }
}
