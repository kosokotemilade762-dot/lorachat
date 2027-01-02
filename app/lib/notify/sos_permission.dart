import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 14+ can refuse full-screen alerts, which an SOS needs to cover the
/// lock screen (DECISIONS #92). Everywhere else there's nothing to allow.
abstract final class SosPermission {
  static const _channel = MethodChannel('lorachat/alerts');

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> get allowed async {
    if (!_android) return true;
    try {
      return await _channel.invokeMethod<bool>('canFullScreen') ?? true;
    } on MissingPluginException {
      return true; // tests
    } on PlatformException {
      return true;
    }
  }

  /// The last full-screen SOS alert is closing. While it was up the app could
  /// show over the lock screen; the chats under it must not.
  static Future<void> alertGone() async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<void>('sosAlertGone');
    } on MissingPluginException {
      // Tests.
    } on PlatformException catch (e) {
      debugPrint('SosPermission: $e');
    }
  }

  static Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<void>('openFullScreenSettings');
    } on MissingPluginException {
      // Nothing to open.
    }
  }
}
