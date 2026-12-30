import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import '../theme/app_colors.dart';
import '../theme/app_haptics.dart';
import 'message_notifier.dart';
import 'reply_port_stub.dart' if (dart.library.io) 'reply_port_io.dart';

/// A notification tap or inline reply, in a form that can cross isolates.
class NotificationTap {
  const NotificationTap({
    this.conversationId,
    this.replyText,
    this.sosMsgId,
    this.action,
  });
  final String? conversationId;
  final String? replyText;

  /// Set for an SOS alert: the SOS bubble's msg id.
  final int? sosMsgId;

  /// The action button used, if any (e.g. [PluginNotificationSink.sosAckAction]).
  final String? action;

  /// Payload of an SOS notification: `sos:<msg id>`.
  static const sosPrefix = 'sos:';

  Map<String, String?> toMap() => {
    'c': conversationId,
    'r': replyText,
    's': sosMsgId?.toString(),
    'a': action,
  };
  static NotificationTap fromMap(Map<dynamic, dynamic> m) => NotificationTap(
    conversationId: m['c'] as String?,
    replyText: m['r'] as String?,
    sosMsgId: int.tryParse(m['s'] as String? ?? ''),
    action: m['a'] as String?,
  );

  static NotificationTap fromResponse(NotificationResponse r) {
    final p = r.payload;
    if (p != null && p.startsWith(sosPrefix)) {
      return NotificationTap(
        sosMsgId: int.tryParse(p.substring(sosPrefix.length)),
        action: r.actionId,
      );
    }
    return NotificationTap(
      conversationId: p,
      replyText: r.actionId == PluginNotificationSink.replyAction
          ? r.input
          : null,
      action: r.actionId,
    );
  }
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

  /// Shows [alert] later, unless it's cancelled (or planned again) first.
  Future<void> showAt(MessageAlert alert, DateTime at);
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
  Future<void> showAt(MessageAlert alert, DateTime at) async {}
  @override
  Future<void> cancel(int id) async {}
}

/// Runs in a separate isolate when a notification's Reply action is used
/// (the plugin starts one for actions that don't open the app). It hands the
/// reply to the running app through [MessageNotifier.portName].
@pragma('vm:entry-point')
Future<void> notificationActionInBackground(NotificationResponse r) async {
  final tap = NotificationTap.fromResponse(r);
  if (ReplyPort.send(MessageNotifier.portName, tap.toMap())) return;
  // The app isn't running, so there's no board to send with. Say so, with the
  // text, instead of losing it silently.
  final text = tap.replyText?.trim() ?? '';
  final chat = tap.conversationId;
  if (text.isEmpty || chat == null) return;
  WidgetsFlutterBinding.ensureInitialized();
  await PluginNotificationSink().showUnsentReply(chat, text);
}

/// flutter_local_notifications on Android and iOS.
class PluginNotificationSink implements NotificationSink {
  static const replyAction = 'reply';
  static const _category = 'message';

  /// "I see it" on an SOS alert: stops the alarm (DECISIONS #88).
  static const sosAckAction = 'sos_ack';
  static const _sosCategory = 'sos';
  static const _sosChannel = 'sos_v1';

  /// Android FLAG_INSISTENT: sound and vibration repeat until the
  /// notification is cancelled or the shade is opened.
  static const _flagInsistent = 4;

  /// iOS can't repeat a notification's sound by itself, so an SOS is
  /// re-posted every [sosRepeatEvery], [sosRepeats] times ahead (refreshed
  /// by MessageNotifier while the SOS keeps arriving).
  static const sosRepeatEvery = Duration(seconds: 6);
  static const sosRepeats = 30;

  /// SOS notification id -> how many repeats are scheduled for it (iOS).
  final Map<int, int> _sosScheduled = {};

  /// Channel settings are fixed once created: change the id to change them
  /// (UI_GUIDELINES.md §3).
  static const _loudChannel = 'messages_v1';
  static const _quietChannel = 'messages_in_app_v1';
  static const _urgentChannel = 'urgent_v1';

  final _plugin = FlutterLocalNotificationsPlugin();

  /// A reply typed while the app was closed. Tap opens the chat.
  Future<void> showUnsentReply(String conversationId, String text) async {
    try {
      await _plugin.show(
        id: MessageNotifier.notificationId(conversationId),
        title: 'Not sent: LoRaChat is closed',
        body: 'Open it, connect your board and send again: "$text"',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _loudChannel,
            'Messages',
            icon: '@mipmap/ic_launcher',
          ),
          iOS: DarwinNotificationDetails(),
        ),
        payload: conversationId,
      );
    } catch (e) {
      debugPrint('Notification failed: $e');
    }
  }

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
                _sosCategory,
                actions: [DarwinNotificationAction.plain(sosAckAction, 'I see it')],
              ),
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
      // Android 14+: lets an SOS open full screen over the lock screen.
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestFullScreenIntentPermission();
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
    if (a.sosMsgId != null) return _showSos(a);
    try {
      await _plugin.show(
        id: a.id,
        title: a.title,
        body: a.body,
        notificationDetails: _details(a),
        payload: a.conversationId,
      );
    } catch (e) {
      debugPrint('Notification failed: $e');
    }
  }

  /// Notifications waiting for their time (Android).
  final Map<int, Timer> _later = {};

  /// iOS keeps the plan itself, also with the app closed. On Android the app
  /// keeps running while the board is connected, so a timer does it: the
  /// system's own scheduler can be many minutes late.
  @override
  Future<void> showAt(MessageAlert a, DateTime at) async {
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      _later[a.id]?.cancel();
      _later[a.id] = Timer(at.difference(DateTime.now()), () {
        _later.remove(a.id);
        show(a);
      });
      return;
    }
    try {
      await _plugin.zonedSchedule(
        id: a.id,
        title: a.title,
        body: a.body,
        scheduledDate: tz.TZDateTime.from(at, tz.UTC),
        notificationDetails: _details(a),
        androidScheduleMode: AndroidScheduleMode.inexact,
        payload: a.conversationId,
      );
    } catch (e) {
      debugPrint('Reminder failed: $e');
    }
  }

  static NotificationDetails _details(MessageAlert a) {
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
      actions: [
        if (a.canReply)
          const AndroidNotificationAction(
            replyAction,
            'Reply',
            inputs: [AndroidNotificationActionInput(label: 'Message')],
            allowGeneratedReplies: true,
          ),
      ],
    );
    final ios = DarwinNotificationDetails(
      categoryIdentifier: a.canReply ? _category : null,
      threadIdentifier: a.conversationId,
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: a.loud,
    );
    return NotificationDetails(android: android, iOS: ios);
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

  /// Someone's SOS while the app is in the background (DECISIONS #88).
  /// Android: a full-screen, insistent alarm that rings and vibrates until
  /// "I see it". iOS: a time-sensitive alert, re-posted every few seconds.
  Future<void> _showSos(MessageAlert a) async {
    final isIos = defaultTargetPlatform == TargetPlatform.iOS;
    // Android keeps ringing on its own; re-posting would restart it.
    if (a.refresh && !isIos) return;
    final payload = '${NotificationTap.sosPrefix}${a.sosMsgId}';
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _sosChannel,
        'SOS alerts',
        channelDescription:
            'Someone nearby needs help. Rings and vibrates until you tap '
            '"I see it".',
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.alarm,
        fullScreenIntent: true,
        ongoing: true,
        autoCancel: false,
        visibility: NotificationVisibility.public,
        audioAttributesUsage: AudioAttributesUsage.alarm,
        enableVibration: true,
        vibrationPattern: Int64List.fromList(AppHaptics.sosPattern),
        additionalFlags: Int32List.fromList(const [_flagInsistent]),
        color: AppColors.sos,
        actions: const [
          AndroidNotificationAction(
            sosAckAction,
            'I see it',
            cancelNotification: true,
          ),
        ],
      ),
      iOS: const DarwinNotificationDetails(
        categoryIdentifier: _sosCategory,
        threadIdentifier: _sosCategory,
        presentAlert: true,
        presentBanner: true,
        presentList: true,
        presentSound: true,
        interruptionLevel: InterruptionLevel.timeSensitive,
      ),
    );
    try {
      await _plugin.show(
        id: a.id,
        title: a.title,
        body: a.body,
        notificationDetails: details,
        payload: payload,
      );
      if (!isIos) return;
      await _cancelSosRepeats(a.id);
      // Noted first: "I see it" during the loop below must cancel them all.
      _sosScheduled[a.id] = sosRepeats;
      final now = tz.TZDateTime.now(tz.UTC);
      for (var k = 1; k <= sosRepeats; k++) {
        if (!_sosScheduled.containsKey(a.id)) return; // cancelled meanwhile
        await _plugin.zonedSchedule(
          id: _repeatId(a.id, k),
          title: a.title,
          body: a.body,
          scheduledDate: now.add(sosRepeatEvery * k),
          notificationDetails: details,
          androidScheduleMode: AndroidScheduleMode.inexact,
          payload: payload,
        );
        if (!_sosScheduled.containsKey(a.id)) {
          await _plugin.cancel(id: _repeatId(a.id, k));
          return;
        }
      }
    } catch (e) {
      debugPrint('SOS notification failed: $e');
    }
  }

  static int _repeatId(int id, int k) => (id + k) & 0x7FFFFFFF;

  Future<void> _cancelSosRepeats(int id) async {
    final n = _sosScheduled.remove(id) ?? 0;
    for (var k = 1; k <= n; k++) {
      await _plugin.cancel(id: _repeatId(id, k));
    }
  }

  @override
  Future<void> cancel(int id) async {
    if (kIsWeb) return;
    _later.remove(id)?.cancel();
    try {
      await _plugin.cancel(id: id);
      await _cancelSosRepeats(id);
    } catch (_) {}
  }
}
