import 'dart:async';

import 'package:flutter/foundation.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../chat/models.dart';
import '../geo/geo.dart';
import '../link/node_link.dart';
import 'position_source.dart';

/// Your running live share (one at a time).
class LiveShare {
  LiveShare(
    this.conversationId,
    this.bubbleId,
    this.until, {
    this.approximate = false,
    this.untilStopped = false,
  });
  final String conversationId;
  final int bubbleId;

  /// When it ends; for [untilStopped], 10 minutes after the latest update.
  DateTime until;

  /// No end time: runs until you tap Stop (DECISIONS #83).
  final bool untilStopped;

  /// Updates go out snapped to a ~1 km grid (DECISIONS #66).
  final bool approximate;
}

/// How long positions others shared (and yours) stay on this phone
/// (Settings → Location history, DECISIONS #66).
enum LocationHistory {
  hour(Duration(hours: 1), '1 hour'),
  day(Duration(hours: 24), '24 hours'),
  week(Duration(days: 7), '7 days'),
  forever(null, 'Keep');

  const LocationHistory(this.keep, this.label);
  final Duration? keep;
  final String label;

  static const settingKey = 'location_history';
  static const fallback = LocationHistory.day;

  static LocationHistory parse(String? s) =>
      LocationHistory.values.asNameMap()[s] ?? fallback;
}

/// Your SOS while it's on.
class SosState {
  SosState({
    required this.startedAt,
    this.text = '',
    this.type = SosType.none,
    this.groupId,
    this.sosId,
  });
  final DateTime startedAt;
  int? bubbleId;

  /// What you typed, and the kind of emergency you picked.
  String text;
  SosType type;

  /// Private SOS: the room it goes to and its id. Null = #mesh, everyone.
  final String? groupId;
  final int? sosId;

  /// As stored and sent: "[Medical] twisted ankle".
  String get note => SosType.tag(type, text);

  Timer? _timer;

  /// A send that's still running, and whether something changed meanwhile.
  Future<void>? _sending;
  bool _again = false;

  /// Times the board confirmed it went out over the radio.
  int sent = 0;

  /// The board took it at least once (or it's from before a restart), so
  /// someone may be waiting for "I'm safe".
  bool handedOver = false;

  /// It went out over LoRa, so "I'm safe" must too: phones nearby don't count.
  bool viaLora = false;

  /// "I'm safe" sent to phones nearby while LoRa still waits for it.
  int _phonesTold = 0;

  /// Why the last attempt didn't go out (e.g. no board), or null.
  String? lastError;
}

/// GPS, compass, live sharing and SOS (PROTOCOL.md §3.6.2, DECISIONS #55–#60).
/// Location is only read once the user opens the map or shares something.
class LocationService extends ChangeNotifier {
  LocationService({
    required this.service,
    required this.store,
    required this.positions,
    required this.headings,
    DateTime Function()? now,
    this.liveEvery = const Duration(minutes: 2),
    this.liveFor = const Duration(minutes: 60),
    this.sosEvery = const Duration(seconds: 60),
    this.cancelRepeatAfter = const Duration(seconds: 15),
    this.demoPosition,
    this._history = LocationHistory.fallback,
  }) : _now = now ?? DateTime.now;

  final ChatService service;
  final ChatStore store;
  final PositionSource positions;
  final HeadingSource headings;
  final DateTime Function() _now;

  final Duration liveEvery;
  final Duration liveFor;
  final Duration sosEvery;
  final Duration cancelRepeatAfter;

  /// Demo mode without GPS (web preview, permission refused): pretend to be
  /// here so the map, radar and compass can still be tried.
  final GeoPoint? demoPosition;

  LocationHistory _history;
  Timer? _historyTimer;

  /// How long positions are kept on this phone.
  LocationHistory get history => _history;

  /// Changes (and saves) the history limit, and applies it now.
  Future<void> setHistory(LocationHistory h) async {
    _history = h;
    notifyListeners();
    pruneHistory();
    await store.repo.setSetting(LocationHistory.settingKey, h.name);
  }

  /// Deletes positions older than the history limit. Returns how many.
  int pruneHistory() {
    final keep = _history.keep;
    if (keep == null) return 0;
    final now = _now();
    return store.forgetLocationsBefore(now.subtract(keep), now);
  }

  /// Prunes now and then every [every] while the app runs.
  void startHistoryCleanup({Duration every = const Duration(minutes: 10)}) {
    pruneHistory();
    _historyTimer?.cancel();
    _historyTimer = Timer.periodic(every, (_) => pruneHistory());
  }

  /// Timed live shares can be extended to this (255 on the wire means
  /// "until stopped", DECISIONS #83).
  static const maxLive = Duration(minutes: 254);

  GeoFix? _fix;
  LocationAccess? _access;
  bool _usingDemoPosition = false;
  StreamSubscription<GeoFix>? _sub;
  Future<LocationAccess>? _starting;

  LiveShare? _live;
  Timer? _liveTimer;

  SosState? _sos;
  SosState? _groupSos;

  /// Cancels still to be sent, by room ("I'm safe" goes out twice).
  final Map<String, Timer> _cancels = {};
  bool _listening = false;

  /// Latest position of this phone (null until the first fix). The demo
  /// stand-in only counts while the demo board is in use: it must never go out
  /// over the real radio.
  GeoFix? get fix =>
      _usingDemoPosition && !service.link.isDemo ? null : _fix;
  LocationAccess? get access => _access;

  /// True when [fix] is the demo stand-in, not GPS.
  bool get usingDemoPosition => _usingDemoPosition;
  LiveShare? get live => _live;

  /// Your SOS to everyone nearby, and your private one to a room. Both can
  /// be on at the same time.
  SosState? get sos => _sos;
  SosState? get groupSos => _groupSos;
  SosState? sosIn(String? groupId) => groupId == null
      ? _sos
      : _groupSos?.groupId == groupId
      ? _groupSos
      : null;
  Iterable<SosState> get _running => [?_sos, ?_groupSos];
  bool get sosRunning => _running.isNotEmpty;

  /// Asks for permission (once) and starts following the phone's position.
  Future<LocationAccess> start() => _starting ??= _start();

  Future<LocationAccess> _start() async {
    final a = await positions.requestAccess();
    _access = a;
    if (a == LocationAccess.granted) {
      _follow();
    } else {
      _starting = null; // allow asking again later
      _useDemoPositionIfAny();
    }
    notifyListeners();
    return a;
  }

  /// Follows the GPS. Some phones end the stream after an error (location
  /// switched off and on), so it starts over a little later.
  void _follow() {
    _sub = positions.watch().listen(
      _onFix,
      onError: (Object _) {
        // Keep the last fix.
        _gpsRetry?.cancel();
        _gpsRetry = Timer(gpsRetryAfter, () {
          _sub?.cancel();
          if (!_disposed) _follow();
        });
      },
    );
  }

  Timer? _gpsRetry;
  static const gpsRetryAfter = Duration(seconds: 10);

  /// Opens the OS settings so the user can allow location / turn GPS on.
  Future<void> openSettings() {
    _inSettings = true;
    return positions.openSettings(_access ?? LocationAccess.denied);
  }

  bool _inSettings = false;

  /// The app is back in front: if the user was sent to the settings, look
  /// again. Only then, or every return would ask for permission.
  void onAppResumed() {
    if (!_inSettings) return;
    _inSettings = false;
    if (_access != LocationAccess.granted) unawaited(start());
  }

  void _useDemoPositionIfAny() {
    final p = demoPosition;
    // Only while the demo board is in use: with a real board, fake
    // positions would mislead real people.
    if (p == null || _fix != null || !service.link.isDemo) return;
    _usingDemoPosition = true;
    _fix = GeoFix(p, accuracyM: 5, at: _now());
  }

  void _onFix(GeoFix f) {
    final first = _fix == null || _usingDemoPosition;
    _usingDemoPosition = false;
    _fix = f;
    notifyListeners();
    // An SOS that went out without a position gets one as soon as we know it.
    if (first) _running.toList().forEach(_sendSos);
  }

  /// Compass heading stream, or null when the phone has none.
  Stream<double>? headingStream() => headings.watch(near: _fix?.point);

  // ------------------------------------------------------------ live share

  /// Starts sharing your position in [conversationId] for [liveFor], or
  /// with [untilStopped] until you stop it (stops any other live share
  /// first). Returns a user-facing error or null. With [approximate],
  /// positions are snapped to a ~1 km grid first.
  Future<String?> startLive(
    String conversationId, {
    bool approximate = false,
    bool untilStopped = false,
  }) async {
    await start();
    final f = fix;
    if (f == null) return _noFixReason();
    if (_live != null) await stopLive();
    final until = _now().add(
      untilStopped ? SharedLocation.untilStoppedStale : liveFor,
    );
    final (id, error) = await service.sendLive(
      conversationId,
      approximate ? f.approximate() : f,
      until: until,
      approximate: approximate,
      untilStopped: untilStopped,
    );
    if (id == null) return error;
    _live = LiveShare(
      conversationId,
      id,
      until,
      approximate: approximate,
      untilStopped: untilStopped,
    );
    _liveTimer = Timer.periodic(liveEvery, (_) => _liveTick());
    notifyListeners();
    return null;
  }

  Future<void> _liveTick() async {
    final l = _live;
    final f = fix;
    if (l == null) return;
    if (l.untilStopped) {
      l.until = _now().add(SharedLocation.untilStoppedStale);
    } else if (!_now().isBefore(l.until)) {
      await stopLive();
      return;
    }
    if (f == null) return;
    // A failed update (board away) is simply skipped; the next one may work.
    await service.sendLive(
      l.conversationId,
      l.approximate ? f.approximate() : f,
      until: l.until,
      bubbleId: l.bubbleId,
      untilStopped: l.untilStopped,
    );
  }

  /// Adds [liveFor] to the running share (up to [maxLive] from now).
  Future<void> extendLive() async {
    final l = _live;
    final f = fix;
    if (l == null || l.untilStopped) return;
    final now = _now();
    var until = l.until.add(liveFor);
    if (until.difference(now) > maxLive) until = now.add(maxLive);
    l.until = until;
    notifyListeners();
    if (f != null) {
      await service.sendLive(
        l.conversationId,
        l.approximate ? f.approximate() : f,
        until: until,
        bubbleId: l.bubbleId,
      );
    }
  }

  Future<void> stopLive() async {
    final l = _live;
    if (l == null) return;
    _liveTimer?.cancel();
    _liveTimer = null;
    _live = null;
    notifyListeners();
    await service.endLive(l.conversationId, l.bubbleId);
  }

  /// One-off pin of where you are now ([approximate]: ~1 km grid).
  Future<String?> sendPin(
    String conversationId, {
    bool approximate = false,
  }) async {
    await start();
    final f = fix;
    if (f == null) return _noFixReason();
    return service.sendPin(
      conversationId,
      approximate ? f.approximate() : f,
      approximate: approximate,
    );
  }

  String _noFixReason() => switch (_access) {
    LocationAccess.granted || null => 'Still finding your position…',
    LocationAccess.serviceOff => 'Turn on location (GPS) first',
    LocationAccess.unsupported => 'This device has no location',
    _ => 'Allow location access first',
  };

  // ------------------------------------------------------------------- SOS

  /// Turns SOS on: sends now (with or without a position), then every
  /// [sosEvery] until cancelled. With [groupId] only that room gets it.
  /// Returns why it couldn't start, or null.
  Future<String?> startSos({String note = '', String? groupId}) async {
    final other = _groupSos;
    if (groupId != null && other != null && other.groupId != groupId) {
      final name = store.conversation(other.groupId!)?.title ?? 'another chat';
      return 'Your SOS to $name is still on. Cancel it first.';
    }
    unawaited(start());
    _retryWhenConnected();
    var s = sosIn(groupId);
    if (s == null) {
      final (type, text) = SosType.parse(note);
      s = SosState(
        startedAt: _now(),
        text: text,
        type: type,
        groupId: groupId,
        sosId: groupId == null ? null : service.randomId(),
      );
      _set(s);
    }
    await _run(s);
    return null;
  }

  void _set(SosState s) {
    // A new SOS replaces a cancel that still had to go out.
    _cancels.remove(_roomOf(s))?.cancel();
    _safeWaiting.remove(_roomOf(s));
    if (s.groupId == null) {
      _sos = s;
    } else {
      _groupSos = s;
    }
    notifyListeners();
  }

  Future<void> _run(SosState s) async {
    await _sendSos(s);
    if (sosIn(s.groupId) != s) return;
    s._timer?.cancel();
    s._timer = Timer.periodic(sosEvery, (_) => _sendSos(s));
  }

  /// The app was closed while your SOS was on: keep sending it (you never
  /// said you're safe). Called once at startup.
  Future<void> resumeSos() async {
    for (final (room, m) in store.owedAllClears) {
      final l = m.location!;
      // Hours later nobody is looking any more.
      if (_now().difference(l.updatedAt) > allClearFor) {
        store.updateLocation(room, m.msgId, (l) => l.safeOwed = false);
        continue;
      }
      _retryWhenConnected();
      final s = _restored(room, m);
      if (sosIn(s.groupId) != null) continue;
      _safeWaiting[_roomOf(s)] = null;
      unawaited(_sendCancel(s, 2));
    }
    for (final found in [store.unfinishedOwnSos, store.unfinishedGroupSos]) {
      if (found == null) continue;
      final (room, m) = found;
      final s = _restored(room, m);
      if (sosIn(s.groupId) != null) continue;
      unawaited(start());
      _retryWhenConnected();
      _set(s);
      await _run(s);
    }
  }

  static const allClearFor = Duration(hours: 12);

  static SosState _restored(String room, ChatMessage m) {
    final l = m.location!;
    return SosState(
        startedAt: m.at,
        text: l.plainNote,
        type: l.sosType,
        groupId: l.sosId == null ? null : room,
        sosId: l.sosId,
      )
      ..bubbleId = m.msgId
      ..handedOver = true
      ..viaLora = true; // Bluetooth mode is never on after a restart
  }

  /// Changes the note; it goes out with the next repeat (and now).
  Future<void> setSosNote(String note, {String? groupId}) async {
    final s = sosIn(groupId);
    if (s == null || s.text == note) return;
    s.text = note;
    notifyListeners();
    await _sendSos(s);
  }

  Future<void> setSosType(SosType type, {String? groupId}) async {
    final s = sosIn(groupId);
    if (s == null || s.type == type) return;
    s.type = type;
    notifyListeners();
    await _sendSos(s);
  }

  /// An SOS that couldn't go out is sent the moment a board connects,
  /// instead of at the next repeat.
  void _retryWhenConnected() {
    if (_listening) return;
    _listening = true;
    // Sending needs the board's node id, which comes just after connecting.
    bool ready() =>
        service.link.state == LinkState.connected &&
        service.link.nodeInfo != null;
    var was = ready();
    void onLink() {
      final now = ready();
      if (now == was) return;
      was = now;
      if (!now) return;
      _running.where((r) => r.lastError != null).toList().forEach(_sendSos);
    }

    service.link.addListener(onLink);
    _stopListening = () => service.link.removeListener(onLink);
  }

  void Function()? _stopListening;

  /// One send at a time per SOS: two at once would make two bubbles. A change
  /// that comes in meanwhile (first position, note) goes out right after.
  Future<void> _sendSos(SosState s) {
    final running = s._sending;
    if (running != null) {
      s._again = true;
      return running;
    }
    return s._sending = _sendLatest(s).whenComplete(() => s._sending = null);
  }

  Future<void> _sendLatest(SosState s) async {
    do {
      s._again = false;
      if (sosIn(s.groupId) != s) return;
      // Noted before the send: the board may take it just as you switch.
      final lora = !service.link.isPhones;
      final (id, error) = await service.sendSos(
        active: true,
        fix: fix,
        note: s.note,
        bubbleId: s.bubbleId,
        groupId: s.groupId,
        sosId: s.sosId,
        onResult: (sent) => _onSosResult(s, sent),
      );
      // Also when it was cancelled meanwhile: "I'm safe" needs the bubble.
      s.bubbleId = id ?? s.bubbleId;
      if (error == null) {
        s.handedOver = true;
        if (lora || !service.link.isPhones) s.viaLora = true;
      }
      if (sosIn(s.groupId) != s) return;
      if (error != null) {
        s.lastError = error;
        notifyListeners();
      }
    } while (s._again);
  }

  /// The board's own answer: only this counts as sent.
  void _onSosResult(SosState s, bool sent) {
    if (sent && !service.link.isPhones) s.viaLora = true;
    if (_disposed || sosIn(s.groupId) != s) return;
    if (sent) {
      s
        ..sent += 1
        ..lastError = null;
    } else {
      s.lastError ??= 'Your board could not send it';
    }
    notifyListeners();
  }

  /// "I'm safe": cancels the SOS, sent twice [cancelRepeatAfter] apart. If no
  /// board is connected it keeps trying until both went out.
  Future<void> cancelSos({String? groupId}) async {
    final s = sosIn(groupId);
    if (s == null) return;
    s._timer?.cancel();
    if (groupId == null) {
      _sos = null;
    } else {
      _groupSos = null;
    }
    // "I'm safe" is on its way from here on, not "nothing to send".
    if (s.handedOver) _safeWaiting[_roomOf(s)] = null;
    notifyListeners();
    await s._sending; // its bubble may not exist yet
    await _sendCancel(s, 2);
  }

  /// "I'm safe" messages nobody can have heard yet, by room, with why the
  /// last try failed (null = on its way).
  final Map<String, String?> _safeWaiting = {};

  /// True until your board has sent "I'm safe" at least once.
  bool safeWaiting(String? groupId) =>
      _safeWaiting.containsKey(groupId ?? ChatService.meshRoomId);

  /// Why it couldn't go out yet, or null.
  String? safeProblem(String? groupId) =>
      _safeWaiting[groupId ?? ChatService.meshRoomId];

  static String _roomOf(SosState s) => s.groupId ?? ChatService.meshRoomId;

  /// How long the board may take to say it sent something.
  static const _onAirWait = Duration(seconds: 90);

  static const _loraWaits =
      "people who got it over LoRa hear you're safe when your board is back";

  Future<void> _sendCancel(SosState s, int left) async {
    if (service.link.isPhones && s.viaLora && s._phonesTold >= 2) {
      _cancelLater(s, left); // phones know; wait for the board
      return;
    }
    final onAir = Completer<bool>();
    var toPhones = false;
    final (_, error) = await service.sendSos(
      active: false,
      fix: fix,
      note: s.note,
      bubbleId: s.bubbleId,
      groupId: s.groupId,
      sosId: s.sosId,
      onResult: (sent) {
        toPhones = service.link.isPhones;
        if (!onAir.isCompleted) onAir.complete(sent);
      },
    );
    if (_disposed) return;
    // Nobody ever got the SOS, so nobody waits for the all-clear.
    if (error != null && !s.handedOver) return _safeDone(s);
    _owe(s, true);
    final key = _roomOf(s);
    if (error != null) {
      _safeWaiting[key] = error;
      _cancelLater(s, left);
      notifyListeners();
      return;
    }
    // Only what the board really sent counts. Not awaited: the screen
    // doesn't have to wait for the radio.
    unawaited(
      onAir.future.timeout(_onAirWait, onTimeout: () => false).then((sent) {
        if (_disposed || sosIn(s.groupId) != null) return;
        if (sent && toPhones && s.viaLora) {
          s._phonesTold++;
          _safeWaiting[key] = _loraWaits;
          _cancelLater(s, left);
          notifyListeners();
          return;
        }
        if (sent) {
          _safeWaiting.remove(key);
        } else {
          _safeWaiting[key] = 'Your board could not send it';
        }
        final more = sent ? left - 1 : left;
        if (more == 0) return _safeDone(s);
        _cancelLater(s, more);
        notifyListeners();
      }),
    );
  }

  void _owe(SosState s, bool owed) {
    final bubble = s.bubbleId;
    if (bubble == null) return;
    store.updateLocation(_roomOf(s), bubble, (l) => l.safeOwed = owed);
  }

  void _safeDone(SosState s) {
    _owe(s, false);
    _safeWaiting.remove(_roomOf(s));
    notifyListeners();
  }

  void _cancelLater(SosState s, int left) {
    if (sosIn(s.groupId) != null) return; // a new SOS replaced it
    final key = _roomOf(s);
    _cancels[key]?.cancel();
    _cancels[key] = Timer(cancelRepeatAfter, () {
      _cancels.remove(key);
      _sendCancel(s, left);
    });
  }

  bool _disposed = false;

  /// Why you can't switch between the demo and the real board now, or null:
  /// a practice SOS must never go out for real.
  String? get blocksBoardSwitch => _running.isNotEmpty
      ? 'Cancel your SOS first'
      : _live != null
      ? 'Stop sharing your location first'
      : _cancels.isNotEmpty || _safeWaiting.isNotEmpty
      ? "Your \"I'm safe\" is still going out. Try again in a moment."
      : null;

  // ---------------------------------------------------------------- people

  /// Distance from you to [p], if both positions are known.
  double? distanceTo(PersonLocation p) => ChatStore.distanceTo(_fix?.point, p);

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _gpsRetry?.cancel();
    _liveTimer?.cancel();
    _stopListening?.call();
    _sos?._timer?.cancel();
    _groupSos?._timer?.cancel();
    for (final t in _cancels.values) {
      t.cancel();
    }
    _historyTimer?.cancel();
    super.dispose();
  }
}
