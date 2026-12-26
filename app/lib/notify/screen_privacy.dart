import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android can keep the app out of screenshots and the app switcher
/// (FLAG_SECURE). An iPhone has nothing like it.
abstract final class ScreenPrivacy {
  static const _channel = MethodChannel('lorachat/alerts');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<void> set({required bool private}) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('setPrivateScreen', private);
    } on MissingPluginException {
      // Tests.
    } on PlatformException catch (e) {
      debugPrint('ScreenPrivacy: $e');
    }
  }
}
