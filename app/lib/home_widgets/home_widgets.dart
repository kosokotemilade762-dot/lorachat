import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../chat/chat_store.dart';
import '../chat/models.dart';
import '../link/node_link.dart';
import '../location/location_service.dart';
import '../protocol/payloads.dart' show DisappearTimer;
import '../settings/app_settings.dart';
import '../ui/format.dart';

/// The widgets to choose from (DECISIONS #94), by their name on the Android
/// side (HomeWidgets.kt).
enum HomeWidgetKind {
  unread('Unread messages', 'How many, and from whom'),
  board('Board status', 'Connection, battery, people nearby'),
  pinned('Pinned chats', 'Open a pinned chat with one tap'),
  sos('SOS shortcut', 'Opens the SOS screen, never sends by itself');

  const HomeWidgetKind(this.label, this.about);
  final String label;
  final String about;
}

/// Keeps the Android Home Screen widgets up to date: the app hands them a small
/// snapshot when something changes. It's stored outside the encrypted
/// database, so it holds names and counts, and message text only if you turned
/// that on.
class HomeWidgets {
  HomeWidgets({
    required this.store,
    required this.link,
    required this.settings,
    required this.location,
  });
  final ChatStore store;
  final NodeLink link;
  final AppSettings settings;
  final LocationService location;

  static const _channel = MethodChannel('lorachat/widgets');
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Changes come in bursts; the widgets get the result once.
  static const _settle = Duration(seconds: 1);

  /// How long someone counts as nearby after they were heard.
  static const _nearby = Duration(minutes: 10);
  Timer? _timer;
  String? _last;

  /// Follows the app. Only called by main(), on Android.
  void start() {
    for (final l in <Listenable>[store, link, settings, location]) {
      l.addListener(_later);
    }
    _text = settings.widgetText;
    settings.addListener(_textSwitched);
    _later();
  }

  bool _text = false;

  /// Message text switched off: take it off the Home Screen now, not after
  /// the next pause. The app may be closed before that.
  void _textSwitched() {
    final had = _text;
    _text = settings.widgetText;
    if (had && !_text) _push();
  }

  void _later() => _timer ??= Timer(_settle, () {
    _timer = null;
    _push();
  });

  Future<void> _push() async {
    final now = link.now();
    final data = snapshot(now);
    final json = jsonEncode(data);
    if (json == _last) return; // nothing a widget shows has changed
    try {
      await _channel.invokeMethod<void>(
        'update',
        jsonEncode({...data, 'updated': formatTime(now)}),
      );
      _last = json; // only now: a failed update is tried again
    } on MissingPluginException {
      // No widgets here.
    } on PlatformException catch (e) {
      debugPrint('HomeWidgets: $e');
    }
  }

  /// Everything the widgets show.
  Map<String, Object?> snapshot(DateTime now) {
    final unread = store.activeConversations
        .where((c) => c.unread > 0 && !c.isMuted(now))
        .toList();
    final connected = link.state == LinkState.connected && !link.isPhones;
    final battery = batteryPercent(link.batteryMv);
    final near = store.peers
        .where((p) => !p.blocked && now.difference(p.lastSeen) < _nearby)
        .length;
    return {
      'unread': unread.fold<int>(0, (n, c) => n + c.unread),
      'chats': [
        for (final c in unread.take(3)) {'id': c.id, 'line': _line(c)},
      ],
      'board': {
        'line': connected ? 'Board connected' : 'Board not connected',
        'detail': connected
            ? [
                if (battery != null) '$battery% battery',
                _signal[rssiLevel(link.lastRssi, link.lastHeardAt, now)],
                '$near nearby',
              ].join(' · ')
            : 'Tap to connect',
      },
      'pinned': [
        for (final c in store.pinnedConversations.take(4))
          {
            'id': c.id,
            'letter': _letter(c.title),
            'line': c.unread > 0 ? '${c.title} · ${c.unread}' : c.title,
          },
      ],
      'sos': location.sos != null,
    };
  }

  String _line(Conversation c) {
    final m = store.lastVisible(c);
    // Hidden and disappearing messages never leave the app.
    final showText =
        settings.widgetText &&
        m != null &&
        !m.concealed &&
        m.timer == DisappearTimer.off;
    return showText ? '${c.title}: ${m.text}' : '${c.title} · ${c.unread} new';
  }

  /// In words, by signal bars: a number would change with every packet.
  static const _signal = [
    'nothing heard',
    'weak signal',
    'fair signal',
    'good signal',
    'strong signal',
  ];

  static String _letter(String title) {
    final t = title.replaceFirst('#', '');
    return t.isEmpty ? '?' : String.fromCharCode(t.runes.first).toUpperCase();
  }

  void dispose() {
    _timer?.cancel();
    settings.removeListener(_textSwitched);
    for (final l in <Listenable>[store, link, settings, location]) {
      l.removeListener(_later);
    }
  }

  /// Android's own "add to Home Screen" dialog. False where the launcher
  /// can't do that (then: long-press the Home Screen, Widgets).
  static Future<bool> add(HomeWidgetKind kind) async {
    try {
      return await _channel.invokeMethod<bool>('add', kind.name) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Calls [open] when a widget is tapped: "chats", "board", "sos" or
  /// "chat:(id)". Also for the tap that started the app.
  static Future<void> onOpen(void Function(String route) open) async {
    if (!supported) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open') open(call.arguments as String);
    });
    try {
      final first = await _channel.invokeMethod<String>('takeRoute');
      if (first != null) open(first);
    } on MissingPluginException {
      // Tests.
    }
  }
}
