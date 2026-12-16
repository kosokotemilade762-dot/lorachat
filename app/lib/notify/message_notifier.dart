import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../chat/models.dart';
import 'notification_sink.dart';
import 'urgent_alerts.dart';
import 'reply_port_stub.dart' if (dart.library.io) 'reply_port_io.dart';

/// What a notification is about. Built from chat events; shown by a [NotificationSink].
class MessageAlert {
  const MessageAlert({
    required this.id,
    required this.conversationId,
    required this.title,
    required this.body,
    required this.loud,
    this.urgent = false,
  });

  /// One notification per conversation: a newer message replaces the older one.
  final int id;
  final String conversationId;
  final String title;
  final String body;

  /// False while the app is open: the in-app haptic already played, so the
  /// banner shows without its own sound or vibration.
  final bool loud;

  /// URGENT (fix 10): its own loud channel, shown on the lock screen.
  final bool urgent;
}

/// Turns incoming messages and reactions into local notifications, and
/// handles taps and inline replies (DECISIONS #48–#50).
class MessageNotifier with WidgetsBindingObserver {
  MessageNotifier({
    required this.store,
    required this.service,
    required this.sink,
    DateTime Function()? now,
  }) {
    urgent = UrgentAlerts(
      now: now,
      isOpened: _urgentOpened,
      show: (convId, repeat) {
        final a = _urgentAlerts[convId];
        if (a != null) sink.show(a);
      },
      cancel: (convId) => sink.cancel(urgentNotificationId(convId)),
    );
  }

  /// Repeats urgent alerts until opened (fix 10).
  late final UrgentAlerts urgent;
  final Map<String, MessageAlert> _urgentAlerts = {};

  /// Port the notification-action isolate uses to hand replies to the app.
  static const portName = 'lorachat.notification_reply';

  final ChatStore store;
  final ChatService service;
  final NotificationSink sink;

  /// Settings (AppSettings writes these).
  bool enabled = true;
  bool meshEnabled = false;

  /// Opens a conversation on screen (set by the UI once it's built).
  void Function(String conversationId)? onOpen;

  StreamSubscription<ChatEvent>? _events;
  ReplyPort? _port;
  bool _foreground = true;
  String? _pendingOpen;

  /// True while the app is on screen.
  bool get inForeground => _foreground;

  Future<void> start() async {
    _events = store.events.listen(_onEvent);
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!kIsWeb) {
      // Replies typed into a notification arrive here from the action isolate.
      _port = ReplyPort(
        portName,
        (m) => handleResponse(NotificationTap.fromMap(m)),
      );
    }
    final launch = await sink.init(onResponse: handleResponse);
    if (launch != null) handleResponse(launch);
  }

  Future<void> requestPermission() => sink.requestPermission();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
  }

  /// Called by the UI once it can navigate (the app may have been launched
  /// from a notification before that).
  void attachNavigator(void Function(String conversationId) open) {
    onOpen = open;
    final pending = _pendingOpen;
    _pendingOpen = null;
    if (pending != null) open(pending);
  }

  // ------------------------------------------------------------- outgoing

  void _onEvent(ChatEvent e) {
    if (e.kind == ChatEventKind.incoming && _startUrgent(e)) return;
    final alert = switch (e.kind) {
      ChatEventKind.incoming => _incomingAlert(e),
      ChatEventKind.reaction => _reactionAlert(e),
      ChatEventKind.sos => _sosAlert(e),
      _ => null,
    };
    if (alert != null) sink.show(alert);
  }

  /// Rules: notifications on; #mesh only if its own switch is on; never for
  /// the conversation you're looking at.
  bool shouldNotify(String conversationId) {
    if (!enabled) return false;
    if (conversationId == ChatService.meshRoomId && !meshEnabled) return false;
    if (_foreground && store.openConversationId == conversationId) {
      return false;
    }
    return true;
  }

  MessageAlert? _incomingAlert(ChatEvent e) {
    final m = e.message;
    final c = store.conversation(e.conversationId);
    if (m == null || c == null || !shouldNotify(c.id)) return null;
    final isRoom = c.kind == ConversationKind.room;
    final quoted = m.replyTo == null
        ? null
        : store.findMessage(c.id, m.replyTo!);
    final prefix = quoted == null
        ? ''
        : 'Replied to "${_short(quoted.text)}": ';
    return MessageAlert(
      id: notificationId(c.id),
      conversationId: c.id,
      title: isRoom ? c.title : m.senderName,
      body: isRoom ? '${m.senderName}: $prefix${m.text}' : '$prefix${m.text}',
      loud: !_foreground,
    );
  }

  MessageAlert? _reactionAlert(ChatEvent e) {
    final m = e.message;
    final c = store.conversation(e.conversationId);
    final r = e.reaction;
    if (m == null || c == null || r == null || !shouldNotify(c.id)) {
      return null;
    }
    final who = store.peer(e.byUserId ?? 0)?.nickname ?? 'Someone';
    return MessageAlert(
      id: notificationId(c.id),
      conversationId: c.id,
      title: c.kind == ConversationKind.room ? c.title : who,
      body:
          '$who ${Reactions.verbs[r]} "${_short(m.text)}" ${Reactions.emoji[r]}',
      loud: !_foreground,
    );
  }

  /// Someone's SOS: shown even when #mesh notifications are off, and even
  /// in the open chat, because it's an emergency (DECISIONS #57). Only the
  /// main notifications switch turns it off.
  MessageAlert? _sosAlert(ChatEvent e) {
    final m = e.message;
    if (m == null || !enabled) return null;
    final note = m.location?.note ?? '';
    return MessageAlert(
      id: notificationId('sos:${m.senderUserId}'),
      conversationId: e.conversationId,
      title: '🆘 ${m.senderName} needs help',
      body: note.isEmpty
          ? 'Open LoRaChat to find them.'
          : '"$note" Open LoRaChat to find them.',
      loud: true,
    );
  }

  /// An urgent message in a DM or a private room (not #mesh) starts a
  /// repeating alert, unless notifications are off, it's already on screen,
  /// or its sender started one in the last 10 minutes.
  bool _startUrgent(ChatEvent e) {
    final m = e.message;
    final c = store.conversation(e.conversationId);
    if (m == null || c == null || !m.urgent || !enabled) return false;
    if (c.id == ChatService.meshRoomId) return false;
    if (_foreground && store.openConversationId == c.id) return false;
    _urgentAlerts[c.id] = MessageAlert(
      id: urgentNotificationId(c.id),
      conversationId: c.id,
      title: '‼️ Urgent from ${m.senderName}',
      body: c.kind == ConversationKind.room ? '${c.title}: ${m.text}' : m.text,
      loud: true,
      urgent: true,
    );
    return urgent.onUrgent(c.id, m.senderUserId);
  }

  bool _urgentOpened(String conversationId) {
    final c = store.conversation(conversationId);
    if (c == null) return true;
    return c.unread == 0 ||
        (_foreground && store.openConversationId == conversationId);
  }

  static int urgentNotificationId(String conversationId) =>
      notificationId('urgent:$conversationId');

  static String _short(String t) =>
      t.length <= 40 ? t : '${t.substring(0, 39)}…';

  /// Stable per-conversation id (FNV-1a, 31 bits: Android ids are Java ints).
  static int notificationId(String conversationId) {
    var h = 0x811C9DC5;
    for (final c in conversationId.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
    }
    return h & 0x7FFFFFFF;
  }

  // ------------------------------------------------------------- incoming

  /// A tap on a notification, or a reply typed into one.
  Future<void> handleResponse(NotificationTap t) async {
    final convId = t.conversationId;
    if (convId == null || store.conversation(convId) == null) return;
    urgent.stop(convId);
    final reply = t.replyText?.trim();
    if (reply == null || reply.isEmpty) {
      final open = onOpen;
      if (open == null) {
        _pendingOpen = convId;
      } else {
        open(convId);
      }
      return;
    }
    final error = await service.sendText(convId, reply);
    if (error == null) {
      store.markRead(convId);
      await sink.cancel(notificationId(convId));
    } else {
      await sink.show(
        MessageAlert(
          id: notificationId(convId),
          conversationId: convId,
          title: 'Reply not sent',
          body: '$error. Open LoRaChat to try again.',
          loud: false,
        ),
      );
    }
  }

  void dispose() {
    urgent.dispose();
    _events?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _port?.close();
  }
}
