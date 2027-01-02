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
    this.sosMsgId,
    this.refresh = false,
    this.canReply = true,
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
  /// Set for someone's SOS: the SOS bubble's msg id. The alert keeps ringing
  /// until it's acknowledged or cancelled (DECISIONS #88).
  final int? sosMsgId;

  /// An SOS alert that's already showing, sent again to keep it going.
  final bool refresh;

  /// False for something from the app itself, not from a person.
  final bool canReply;
}

/// Turns incoming messages and reactions into local notifications, and
/// handles taps and inline replies (DECISIONS #48–#50).
class MessageNotifier with WidgetsBindingObserver {
  MessageNotifier({
    required this.store,
    required this.service,
    required this.sink,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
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
  final DateTime Function() _now;

  /// Settings (AppSettings writes these).
  bool get enabled => _enabled;
  bool _enabled = true;
  set enabled(bool v) {
    _enabled = v;
    _syncMeetUps();
  }

  /// Notifications say who wrote, not what. An SOS always shows in full.
  bool get hideText => _hideText;
  bool _hideText = false;
  set hideText(bool v) {
    _hideText = v;
    _syncMeetUps();
  }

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
    store
      ..addListener(_syncSos)
      ..addListener(_syncMeetUps);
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
    _started = true;
    _syncMeetUps();
    if (launch != null) unawaited(handleResponse(launch));
  }

  Future<void> requestPermission() => sink.requestPermission();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    store.foreground = _foreground;
    // Back in an open chat: what arrived meanwhile is read now.
    final open = store.openConversationId;
    if (_foreground && open != null) store.markRead(open, _now());
    // Open: the full-screen alert takes over. Closed: the notification does.
    _syncSos();
    _syncOffer();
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
    if (e.kind == ChatEventKind.expired) {
      sink.cancel(notificationId(e.conversationId));
      return;
    }
    final alert = switch (e.kind) {
      ChatEventKind.incoming => _incomingAlert(e),
      ChatEventKind.reaction => _reactionAlert(e),
      ChatEventKind.meetUp => _meetUpAlert(e),
      ChatEventKind.missed => _missedAlert(e),
      _ => null,
    };
    if (alert != null) sink.show(alert);
  }

  /// Rules: notifications on; never for #mesh (an SOS has its own alarm), nor for
  /// the conversation you're looking at.
  bool shouldNotify(String conversationId) {
    if (!enabled) return false;
    if (conversationId == ChatService.meshRoomId) return false;
    if (isMuted(conversationId)) return false;
    if (_foreground && store.openConversationId == conversationId) {
      return false;
    }
    return true;
  }

  /// A muted chat makes no sound at all, urgent messages included. SOS
  /// doesn't go through here (DECISIONS #89).
  bool isMuted(String conversationId) =>
      store.conversation(conversationId)?.isMuted(_now()) ?? false;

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
        : 'Replied to "${_short(quoted.preview)}": ';
    return MessageAlert(
      id: notificationId(c.id),
      conversationId: c.id,
      title: isRoom ? c.title : m.senderName,
      body: hideText
          ? (isRoom ? 'New message from ${m.senderName}' : 'New message')
          : isRoom
          ? '${m.senderName}: $prefix${m.preview}'
          : '$prefix${m.preview}',
      loud: !_foreground,
    );
  }

  /// "12 missed messages", without a sound. Urgent ones don't ring either:
  /// they were sent a while ago.
  MessageAlert? _missedAlert(ChatEvent e) {
    final c = store.conversation(e.conversationId);
    if (c == null || !shouldNotify(c.id)) return null;
    return MessageAlert(
      id: notificationId(c.id),
      conversationId: c.id,
      title: c.title,
      body: e.count == 1 ? '1 missed message' : '${e.count} missed messages',
      loud: false,
    );
  }

  MessageAlert? _reactionAlert(ChatEvent e) {
    final m = e.message;
    final c = store.conversation(e.conversationId);
    final r = e.reaction;
    if (m == null || c == null || r == null || !shouldNotify(c.id)) {
      return null;
    }
    final who = store.peer(e.byUserId ?? 0)?.displayName ?? 'Someone';
    return MessageAlert(
      id: notificationId(c.id),
      conversationId: c.id,
      title: c.kind == ConversationKind.room ? c.title : who,
      body: hideText
          ? '$who reacted to your message'
          : '$who ${Reactions.verbs[r]} "${_short(m.preview)}" ${Reactions.emoji[r]}',
      loud: !_foreground,
    );
  }

  // -------------------------------------------------------------- meet-ups

  /// "Sam set a meet-up: Main gate, 21:30".
  MessageAlert? _meetUpAlert(ChatEvent e) {
    final c = store.conversation(e.conversationId);
    final m = e.message;
    if (c == null || m == null || !shouldNotify(c.id)) return null;
    return MessageAlert(
      id: notificationId('meet-up:${c.id}'),
      conversationId: c.id,
      title: c.title,
      body: hideText ? 'New meet-up from ${m.senderName}' : m.text,
      loud: !_foreground,
      canReply: false,
    );
  }

  /// How long before a meet-up everyone is reminded.
  static const remindBefore = Duration(minutes: 10);

  /// Planned reminders by notification id: when, and what they say.
  final Map<int, (DateTime, String)> _reminders = {};
  bool _started = false;
  bool _cleanedUp = false;

  static int reminderId(String conversationId, int placeId) =>
      notificationId('meet-up:$conversationId:$placeId');

  /// Plans a reminder for every meet-up ahead, yours too, and drops the ones
  /// for meet-ups that were removed or whose chat is muted.
  void _syncMeetUps() {
    if (!_started) return;
    final now = _now();
    final want = <int, (DateTime, MessageAlert)>{};
    if (enabled) {
      for (final p in store.places) {
        final meet = p.place.meetTime;
        if (meet == null || !meet.isAfter(now)) continue;
        final at = meet.subtract(remindBefore);
        // Muted until 19:00 is no reason to miss one at 20:50.
        final c = store.conversation(p.conversationId);
        if (c == null || c.isMuted(at)) continue;
        final id = reminderId(p.conversationId, p.place.id);
        want[id] = (
          at,
          MessageAlert(
            id: id,
            conversationId: p.conversationId,
            title: 'Meet-up in ${remindBefore.inMinutes} minutes',
            body: hideText
                ? p.groupName
                : '${p.groupName}: '
                      '${p.place.name.isEmpty ? 'see the map' : p.place.name}, '
                      '${p.place.meetText(at)}',
            loud: true,
            canReply: false,
          ),
        );
      }
    }
    _reminders.removeWhere((id, r) {
      if (want.containsKey(id)) return false;
      // Called off or muted: also if it's late, or on screen. Once the time to
      // meet has passed, it stays until it's read.
      if (r.$1.add(remindBefore).isAfter(now)) sink.cancel(id);
      return true;
    });
    if (!_cleanedUp) {
      _cleanedUp = true;
      // The system may still have some from before the app closed.
      for (final p in [...store.places, ...store.removedPlaces]) {
        if (p.place.meetTime == null) continue;
        final id = reminderId(p.conversationId, p.place.id);
        if (!want.containsKey(id)) sink.cancel(id);
      }
    }
    want.forEach((id, w) {
      final (at, alert) = w;
      final plan = (at, alert.body);
      if (_reminders[id] == plan || !at.isAfter(now)) return;
      _reminders[id] = plan;
      sink.showAt(alert, at);
    });
  }

  // -------------------------------------------------------- Bluetooth mode

  bool _offering = false;
  bool _offerShown = false;
  static final _offerId = notificationId('app:bluetooth-mode');

  /// The board has been gone for a while: with the app open a card asks, and
  /// with the phone locked this does. Tapping it opens the app and its card.
  void offerPhones(bool asking) {
    _offering = asking;
    _syncOffer();
  }

  void _syncOffer() {
    final show = _offering && enabled && !_foreground;
    if (show == _offerShown) return;
    _offerShown = show;
    if (!show) {
      sink.cancel(_offerId);
    } else {
      sink.show(
        MessageAlert(
          id: _offerId,
          conversationId: '',
          title: "Your board isn't connected",
          body: 'Tap to switch to Bluetooth mode and message nearby phones.',
          loud: true,
          canReply: false,
        ),
      );
    }
  }

  // ------------------------------------------------------------------ SOS

  /// SOS notification id -> when it was last posted.
  final Map<int, DateTime> _sosShown = {};

  /// While an SOS keeps arriving, its alert is re-posted this often (iOS
  /// schedules its repeats ahead; Android keeps ringing by itself).
  static const sosRefresh = Duration(seconds: 60);

  static int sosNotificationId(int msgId) => notificationId('sos:$msgId');

  /// Someone's SOS you haven't acknowledged rings until you tap "I see it" or
  /// they cancel (DECISIONS #88). With the app open the full-screen alert
  /// does that, so the notification is only used in the background. Only the
  /// main switch turns it off.
  void _syncSos() {
    final want = <int, PersonLocation>{};
    if (enabled && !_foreground) {
      for (final p in store.unacknowledgedSos) {
        want[sosNotificationId(p.message.msgId)] = p;
      }
    }
    for (final id in _sosShown.keys.toList()) {
      if (want.containsKey(id)) continue;
      _sosShown.remove(id);
      sink.cancel(id);
    }
    final now = DateTime.now();
    want.forEach((id, p) {
      final last = _sosShown[id];
      if (last != null && now.difference(last) < sosRefresh) return;
      _sosShown[id] = now;
      final note = p.location.note;
      sink.show(
        MessageAlert(
          id: id,
          conversationId: p.conversationId,
          title: '🆘 ${p.name} needs help',
          body:
              '${note.isEmpty ? '' : '${p.location.sosLine}. '}'
              '${p.location.sosId == null ? '' : 'Private SOS to ${store.conversation(p.conversationId)?.title}. '}'
              '${p.location.doubtAbout(p.name) == null ? '' : 'Not confirmed. '}'
              'Tap to find them, or "I see it" to stop the alarm.',
          loud: true,
          sosMsgId: p.message.msgId,
          refresh: last != null,
        ),
      );
    });
  }

  /// An urgent message in a DM or a group (not #mesh) starts a
  /// repeating alert, unless notifications are off, it's already on screen,
  /// or its sender started one in the last 10 minutes.
  bool _startUrgent(ChatEvent e) {
    final m = e.message;
    final c = store.conversation(e.conversationId);
    if (m == null || c == null || !m.urgent || !enabled) return false;
    if (c.id == ChatService.meshRoomId || isMuted(c.id)) return false;
    if (_foreground && store.openConversationId == c.id) return false;
    _urgentAlerts[c.id] = MessageAlert(
      id: urgentNotificationId(c.id),
      conversationId: c.id,
      title: '‼️ Urgent from ${m.senderName}',
      body: hideText
          ? 'Open LoRaChat to read it'
          : c.kind == ConversationKind.room
          ? '${c.title}: ${m.preview}'
          : m.preview,
      loud: true,
      urgent: true,
    );
    return urgent.onUrgent(c.id, m.senderUserId);
  }

  bool _urgentOpened(String conversationId) {
    final c = store.conversation(conversationId);
    if (c == null) return true;
    // Turned off or muted while it was repeating: stop too.
    if (!enabled || isMuted(conversationId)) return true;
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
    final sos = t.sosMsgId;
    if (sos != null) {
      // "I see it" stops the alarm. A tap on the alert just opens the app,
      // where the full-screen SOS alert is waiting.
      if (t.action == PluginNotificationSink.sosAckAction) {
        store.acknowledgeSos(sos);
      }
      return;
    }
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
    store
      ..removeListener(_syncSos)
      ..removeListener(_syncMeetUps);
    WidgetsBinding.instance.removeObserver(this);
    _port?.close();
  }
}
