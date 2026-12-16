import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../theme/app_haptics.dart';
import 'message_notifier.dart';
import 'reply_port_stub.dart' if (dart.library.io) 'reply_port_io.dart';

/// A notification tap or inline reply, in a form that can cross isolates.
class NotificationTap {
  const NotificationTap({this.conversationId, this.replyText});
  final String? conversationId;
  final String? replyText;

  Map<String, String?> toMap() => {'c': conversationId, 'r': replyText};
  static NotificationTap fromMap(Map<dynamic, dynamic> m) => NotificationTap(
    conversationId: m['c'] as String?,
    replyText: m['r'] as String?,
  );

  static NotificationTap fromResponse(NotificationResponse r) =>
      NotificationTap(
        conversationId: r.payload,
        replyText: r.actionId == PluginNotificationSink.replyAction
            ? r.input
            : null,
      );
}

/// Where notifications go. The phone uses [PluginNotificationSink]; the web
/// preview and tests use [NoNotifications] or a fake.
abstract class NotificationSink {
  /// Returns the tap that launched the app, if it was launched from one.
  Future<NotificationTap?> init({
    required void Function(NotificationTap) onResponse,
  });
  Future<void> requestPermission();
  Future<void> show(MessageAlert alert);
  Future<void> cancel(int id);
}

class NoNotifications implements NotificationSink {
  @override
  Future<NotificationTap?> init({
    required void Function(NotificationTap) onResponse,
  }) async => null;
  @override
  Future<void> requestPermission() async {}
  @override
  Future<void> show(MessageAlert alert) async {}
  @override
  Future<void> cancel(int id) async {}
}

/// Runs in a separate isolate when a notification's Reply action is used
/// (the plugin starts one for actions that don't open the app). It hands the
/// reply to the running app through [MessageNotifier.portName].
@pragma('vm:entry-point')
void notificationActionInBackground(NotificationResponse r) {
  ReplyPort.send(
    MessageNotifier.portName,
    NotificationTap.fromResponse(r).toMap(),
  );
  // No port: the app isn't running, so there's no board link to send with.
  // The reply is dropped; the next app start shows the conversation as usual.
}

/// flutter_local_notifications on Android and iOS.
class PluginNotificationSink implements NotificationSink {
  static const replyAction = 'reply';
  static const _category = 'message';

  /// Channel settings are fixed once created: change the id to change them
  /// (UI_GUIDELINES.md §3).
  static const _loudChannel = 'messages_v1';
  static const _quietChannel = 'messages_in_app_v1';
  static const _urgentChannel = 'urgent_v1';

  final _plugin = FlutterLocalNotificationsPlugin();

  @override
  Future<NotificationTap?> init({
    required void Function(NotificationTap) onResponse,
  }) async {
    if (kIsWeb) return null;
    try {
      await _plugin.initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
            notificationCategories: [
              DarwinNotificationCategory(
                _category,
                actions: [
                  DarwinNotificationAction.text(
                    replyAction,
                    'Reply',
                    buttonTitle: 'Send',
                    placeholder: 'Message',
                  ),
                ],
              ),
            ],
          ),
        ),
        onDidReceiveNotificationResponse: (r) =>
            onResponse(NotificationTap.fromResponse(r)),
        onDidReceiveBackgroundNotificationResponse:
            notificationActionInBackground,
      );
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final r = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true && r != null) {
        return NotificationTap.fromResponse(r);
      }
    } catch (e) {
      debugPrint('Notifications unavailable: $e');
    }
    return null;
  }

  @override
  Future<void> requestPermission() async {
    if (kIsWeb) return;
    try {
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: true, sound: true);
    } catch (e) {
      debugPrint('Notification permission request failed: $e');
    }
  }

  @override
  Future<void> show(MessageAlert a) async {
    if (kIsWeb) return;
    if (a.urgent) return _showUrgent(a);
    final android = AndroidNotificationDetails(
      a.loud ? _loudChannel : _quietChannel,
      a.loud ? 'Messages' : 'Messages while the app is open',
      channelDescription: a.loud
          ? 'New messages and reactions'
          : 'Banners for other chats while LoRaChat is open (no vibration)',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.message,
      enableVibration: a.loud,
      playSound: a.loud,
      vibrationPattern: a.loud
          ? Int64List.fromList(AppHaptics.incomingPattern)
          : null,
      actions: const [
        AndroidNotificationAction(
          replyAction,
          'Reply',
          inputs: [AndroidNotificationActionInput(label: 'Message')],
          allowGeneratedReplies: true,
        ),
      ],
    );
    final ios = DarwinNotificationDetails(
      categoryIdentifier: _category,
      threadIdentifier: a.conversationId,
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: a.loud,
    );
    try {
      await _plugin.show(
        id: a.id,
        title: a.title,
        body: a.body,
        notificationDetails: NotificationDetails(android: android, iOS: ios),
        payload: a.conversationId,
      );
    } catch (e) {
      debugPrint('Notification failed: $e');
    }
  }

  /// URGENT (fix 10): highest priority, sound and a long vibration, and the
  /// full text on the lock screen. Repeated by UrgentAlerts until opened.
  Future<void> _showUrgent(MessageAlert a) async {
    final android = AndroidNotificationDetails(
      _urgentChannel,
      'Urgent messages',
      channelDescription:
          'Messages a friend marked urgent: repeats every 30 s until opened',
      importance: Importance.max,
      priority: Priority.max,
      category: AndroidNotificationCategory.message,
      visibility: NotificationVisibility.public,
      enableVibration: true,
      playSound: true,
      vibrationPattern: Int64List.fromList(AppHaptics.urgentPattern),
    );
    const ios = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
    );
    try {
      await _plugin.show(
        id: a.id,
        title: a.title,
        body: a.body,
        notificationDetails: NotificationDetails(android: android, iOS: ios),
        payload: a.conversationId,
      );
    } catch (e) {
      debugPrint('Urgent notification failed: $e');
    }
  }

  @override
  Future<void> cancel(int id) async {
    if (kIsWeb) return;
    try {
      await _plugin.cancel(id: id);
    } catch (_) {}
  }
}
