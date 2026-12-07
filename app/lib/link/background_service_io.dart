import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'background_service.dart';

/// The service's own isolate does nothing: its only job is to keep the app's
/// process (and so the BLE link and timers in the main isolate) running.
@pragma('vm:entry-point')
void keepAliveCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAlive());
}

class _KeepAlive extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

/// Android: a foreground service (type `connectedDevice`) with a quiet ongoing
/// notification. iOS: nothing (Bluetooth background mode does the job).
class PlatformBackgroundService implements BackgroundService {
  static const _serviceId = 4271;
  bool _initialized = false;

  bool get _supported => !kIsWeb && Platform.isAndroid;

  void _init() {
    if (_initialized) return;
    _initialized = true;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'board_link_v1',
        channelName: 'Board connection',
        channelDescription:
            'Keeps your LoRa board connected while LoRaChat is in the background',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        // Swiping the app away stops the service too: the link lives in the
        // app, so there'd be nothing left to keep alive.
        stopWithTask: true,
      ),
    );
  }

  @override
  Future<void> show(String title, String text) async {
    if (!_supported) return;
    try {
      _init();
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: title,
          notificationText: text,
        );
      } else {
        await FlutterForegroundTask.startService(
          serviceId: _serviceId,
          serviceTypes: const [ForegroundServiceTypes.connectedDevice],
          notificationTitle: title,
          notificationText: text,
          callback: keepAliveCallback,
        );
      }
    } catch (e) {
      debugPrint('Background service failed: $e');
    }
  }

  @override
  Future<void> hide() async {
    if (!_supported) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (e) {
      debugPrint('Background service stop failed: $e');
    }
  }
}
