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

  /// Where it went out. "I'm safe" has to go the same way: LoRa and phones
  /// nearby reach different people.
  bool viaLora = false;

  /// Whose phones got it. After a restart that isn't known any more.
  final Set<int> _gotIt = {};
  bool _gotItUnknown = false;

  /// What really went out, for the SOS screen.
  bool sentLora = false;
  bool sentPhones = false;

  /// How often "I'm safe" still has to go out over LoRa, and how often each
  /// phone was told.
  int _loraLeft = 2;
  final Map<int, int> _told = {};
  late DateTime _cancelledAt;
  bool _cancelTried = false;
  bool _allTold = false;

  bool _isTold(int user) => (_told[user] ?? 0) >= 2;
  Iterable<int> get _untold => _gotIt.where((u) => !_isTold(u));

  /// The next send is a full one, not just an update for phones nearby.
  bool _full = false;

  /// This round is already counted in [sent].
  bool _counted = false;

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
    this.phoneEvery = const Duration(seconds: 12),
    this.liveFor = const Duration(minutes: 60),
    this.sosEvery = const Duration(seconds: 60),
    this.cancelRepeatAfter = const Duration(seconds: 15),
    this.demoPosition,
    this._history = LocationHistory.fallback,
  }) : _now = now ?? DateTime.now {
    service.onFindRequest = _onFindRequest;
  }

  final ChatService service;
  final ChatStore store;
  final PositionSource positions;
  final HeadingSource headings;
  final DateTime Function() _now;

  final Duration liveEvery;

  /// Extra updates of a live share or SOS for phones nearby: no airtime to
  /// save there, and someone that close is probably looking for you.
  final Duration phoneEvery;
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
    _changed();
    return null;
  }

  Timer? _phoneTimer;

  /// Keeps what depends on a running share or SOS in step with it.
  void _changed() {
    service.link.needPhones(
      sosRunning || _owedToPhones.isNotEmpty,
    );
    if (sosRunning || _live != null) {
      _phoneTimer ??= Timer.periodic(phoneEvery, (_) => _phoneTick());
    } else {
      _phoneTimer?.cancel();
      _phoneTimer = null;
    }
    notifyListeners();
  }

  void _phoneTick() {
    for (final s in _running) {
      _sendSos(s, phonesOnly: true);
    }
    final l = _live;
    final f = fix;
    if (l == null || f == null || !_now().isBefore(l.until)) return;
    service.sendLive(
      l.conversationId,
      l.approximate ? f.approximate() : f,
      until: l.until,
      bubbleId: l.bubbleId,
      untilStopped: l.untilStopped,
      phonesOnly: true,
    );
  }

  // ------------------------------------------------------------------ find

  /// While somebody is looking for you, over LoRa: positions this often, for
  /// this long. Then they have to ask again.
  static const findEvery = Duration(seconds: 20);
  static const findFor = Duration(minutes: 5);
  Timer? _findTimer;
  DateTime? _findUntil;

  /// Somebody is looking for you right now.
  bool get beingFound => _findTimer != null;

  void _onFindRequest(String conversationId, int from) {
    final l = _live;
    // Only where you share live already. A ~1 km grid doesn't get better with
    // more updates, and phones nearby get one every few seconds anyway.
    if (l == null ||
        l.conversationId != conversationId ||
        l.approximate ||
        _findTimer != null ||
        _near.contains(from)) {
      return;
    }
    _findUntil = _now().add(findFor);
    _findTimer = Timer.periodic(findEvery, (_) {
      if (_live != l || !_now().isBefore(_findUntil!)) {
        _stopFind();
      } else {
        _liveTick(always: true);
      }
    });
    _liveTick(always: true);
    notifyListeners();
  }

  void _stopFind() {
    _findTimer?.cancel();
    _findTimer = null;
    notifyListeners();
  }

  final Map<int, DateTime> _askedToFind = {};

  /// You opened the arrow to [userId]: ask their phone for more positions, if
  /// they share live and aren't right here. Again every [findFor].
  void find(int userId) {
    final p = store.locationOf(userId);
    final now = _now();
    if (p == null ||
        p.location.kind != LocationKind.live ||
        !p.location.isActive(now) ||
        _near.contains(userId)) {
      return;
    }
    final last = _askedToFind[userId];
    if (last != null && now.difference(last) < findFor) return;
    _askedToFind[userId] = now;
    unawaited(
      service.askToFind(p.conversationId, userId).then((error) {
        // It didn't go out: ask again at the next chance.
        if (error != null) _askedToFind.remove(userId);
      }),
    );
  }

  Future<void> _liveTick({bool always = false}) async {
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
      always: always,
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
        always: true, // they need the new end time
      );
    }
  }

  Future<void> stopLive() async {
    final l = _live;
    if (l == null) return;
    _liveTimer?.cancel();
    _liveTimer = null;
    _live = null;
    _stopFind();
    _changed();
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
    _safeMissed.remove(_roomOf(s));
    _owedToPhones.remove(_roomOf(s));
    final old = _cancelling.remove(_roomOf(s));
    if (old != null && old.groupId == null) {
      // Everyone's "I'm safe" now belongs to the new one, and so do the people
      // who still wait for the old one's.
      _owe(old, false);
      s
        .._gotIt.addAll(old._untold)
        .._gotItUnknown |= old._gotItUnknown
        ..viaLora |= old.viaLora && old._loraLeft > 0
        ..handedOver |= old.handedOver;
    }
    if (s.groupId == null) {
      _sos = s;
    } else {
      _groupSos = s;
    }
    _changed();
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
      if (s.groupId == null && store.unfinishedOwnSos != null) {
        _owe(s, false); // it would end the newer one, which has its own
        continue;
      }
      _safeWaiting[_roomOf(s)] = null;
      s._cancelledAt = _now();
      _owedToPhones.add(_roomOf(s));
      _cancelling[_roomOf(s)] = s;
      unawaited(_sendCancel(s));
      _changed();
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

  SosState _restored(String room, ChatMessage m) {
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
      // Not saved: it may have gone out on both.
      ..viaLora = true
      .._gotItUnknown = service.link.on(phones: true) != null;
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

  bool _up({required bool phones}) {
    final l = service.link.on(phones: phones);
    // Sending needs the board's node id, which comes just after connecting.
    return l?.state == LinkState.connected && l?.nodeInfo != null;
  }

  /// Whose phones are linked right now.
  Set<int> get _near => service.link.on(phones: true)?.near ?? const {};

  /// An SOS that didn't go out over LoRa is sent the moment a board connects,
  /// and to phones as they come near, instead of at the next repeat.
  void _retryWhenConnected() {
    if (_listening) return;
    _listening = true;
    var board = _up(phones: false);
    var near = _near;
    void onLink() {
      final now = _up(phones: false);
      final back = now && !board;
      board = now;
      final linked = _near;
      final joined = linked.difference(near).isNotEmpty;
      near = linked;
      for (final s in _running.toList()) {
        if (back && (s.lastError != null || !s.viaLora)) {
          _sendSos(s);
        } else if (joined) {
          _sendSos(s, phonesOnly: now);
        }
      }
    }

    service.link.addListener(onLink);
    _stopListening = () => service.link.removeListener(onLink);
  }

  void Function()? _stopListening;

  /// One send at a time per SOS: two at once would make two bubbles. A change
  /// that comes in meanwhile (first position, note) goes out right after.
  Future<void> _sendSos(SosState s, {bool phonesOnly = false}) {
    if (!phonesOnly) s._full = true;
    final running = s._sending;
    if (running != null) {
      if (!phonesOnly) s._again = true;
      return running;
    }
    return s._sending = _sendLatest(s).whenComplete(() => s._sending = null);
  }

  Future<void> _sendLatest(SosState s) async {
    do {
      s._again = false;
      final full = s._full;
      s._full = false;
      if (sosIn(s.groupId) != s) return;
      if (full) s._counted = false;
      final (id, error) = await service.sendSos(
        active: true,
        fix: fix,
        note: s.note,
        bubbleId: s.bubbleId,
        groupId: s.groupId,
        sosId: s.sosId,
        phonesOnly: !full,
        onResult: (step, {phones}) =>
            _onSosResult(s, step, phones: phones, full: full),
      );
      // Also when it was cancelled meanwhile: "I'm safe" needs the bubble.
      s.bubbleId = id ?? s.bubbleId;
      if (sosIn(s.groupId) != s) return;
      if (error != null && full) {
        s.lastError = error;
        notifyListeners();
      }
    } while (s._again);
  }

  /// The board's own answer, or a phone that took it ([phones]: whose):
  /// only that counts as sent.
  void _onSosResult(
    SosState s,
    SendStep step, {
    required Set<int>? phones,
    required bool full,
  }) {
    if (step != SendStep.failed) {
      s.handedOver = true;
      phones != null ? s._gotIt.addAll(phones) : s.viaLora = true;
      s.sentPhones |= phones?.isNotEmpty ?? false;
      if (phones == null && step == SendStep.sent) s.sentLora = true;
    }
    if (_disposed) return;
    if (phones != null && phones.isNotEmpty) _tellLate(s, phones);
    if (sosIn(s.groupId) != s || step == SendStep.handed) return;
    if (!full && s.sent > 0) return;
    if (step == SendStep.sent) {
      if (!s._counted) s.sent++;
      s
        .._counted = true
        ..lastError = null;
    } else {
      s.lastError ??= phones != null
          ? 'The phone nearby did not get it'
          : 'Your board could not send it';
    }
    notifyListeners();
  }

  /// A slow phone says it got [s] after everyone else heard "I'm safe".
  void _tellLate(SosState s, Set<int> phones) {
    final key = _roomOf(s);
    final newer = sosIn(s.groupId) ?? _cancelling[key];
    if (s.groupId == null && newer != null && newer != s) {
      newer
        .._gotIt.addAll(phones)
        ..handedOver = true;
      return;
    }
    if (!s._allTold || sosIn(s.groupId) != null || _cancelling[key] != null) {
      return;
    }
    s._allTold = false;
    _cancelling[key] = s;
    _owedToPhones.add(key);
    _owe(s, true);
    unawaited(_sendCancel(s));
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
    s._cancelledAt = _now();
    _owedToPhones.add(_roomOf(s));
    _cancelling[_roomOf(s)] = s;
    // "I'm safe" is on its way from here on, not "nothing to send".
    if (s.handedOver) _safeWaiting[_roomOf(s)] = null;
    _over(s);
    _changed();
    await s._sending; // its bubble may not exist yet
    _over(s);
    await _sendCancel(s);
  }

  /// "I'm safe" messages nobody can have heard yet, by room, with why the
  /// last try failed (null = on its way).
  final Map<String, String?> _safeWaiting = {};

  /// The SOS each room's "I'm safe" is about. An answer about an older one can
  /// still come in after a newer one was cancelled too.
  final Map<String, SosState> _cancelling = {};
  bool _replaced(SosState s) =>
      sosIn(s.groupId) != null || _cancelling[_roomOf(s)] != s;

  /// Rooms with an "I'm safe" that phones may still have to hear.
  final Set<String> _owedToPhones = {};

  /// Rooms where a phone got the SOS and never came back for "I'm safe".
  final Set<String> _safeMissed = {};
  bool safeMissed(String? groupId) =>
      _safeMissed.contains(groupId ?? ChatService.meshRoomId);

  /// True until "I'm safe" went out at least once everywhere the SOS did.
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
  static const _phonesWait =
      "phones that got it over Bluetooth hear you're safe when they're near "
      'you again';

  /// Phones that walked away may never come back: stop waiting for them.
  static const _phonesWaitFor = Duration(minutes: 30);

  Future<void> _sendCancel(SosState s) async {
    // Everyone's SOS has no id: this would end the new one.
    if (s.groupId == null && _replaced(s)) return _owe(s, false);
    final board = _up(phones: false);
    final phonesOnly = s._loraLeft <= 0;
    final due = _near.any(
      (u) => (s._gotItUnknown || s._gotIt.contains(u)) && !s._isTold(u),
    );
    // The first time also ends it on this phone.
    if (s._cancelTried && !due && (phonesOnly || !board)) {
      return _afterCancel(s, 'No board and no phones nearby yet');
    }
    s._cancelTried = true;
    final answer = Completer<String?>();
    final (_, error) = await service.sendSos(
      active: false,
      fix: fix,
      note: s.note,
      bubbleId: s.bubbleId,
      groupId: s.groupId,
      sosId: s.sosId,
      phonesOnly: phonesOnly,
      onResult: (step, {phones}) {
        if (step == SendStep.handed) return;
        final sent = step == SendStep.sent;
        for (final u in phones ?? const <int>{}) {
          s._told[u] = (s._told[u] ?? 0) + 1;
        }
        if (sent && phones == null) s._loraLeft--;
        // The board's answer is still to come.
        if (phones != null && board && !phonesOnly) return;
        if (answer.isCompleted) return;
        answer.complete(sent ? null : 'Your board could not send it');
      },
    );
    if (_disposed) return;
    if (s.groupId == null && _replaced(s)) return _owe(s, false);
    // Nobody ever got the SOS, so nobody waits for the all-clear.
    if (!s.handedOver) return _safeDone(s);
    _owe(s, true);
    if (error != null) return _afterCancel(s, error);
    // Only what the board really sent counts. Not awaited: the screen
    // doesn't have to wait for the radio.
    unawaited(
      answer.future
          .timeout(_onAirWait, onTimeout: () => 'Your board could not send it')
          .then((problem) {
            if (!_disposed) _afterCancel(s, problem);
          }),
    );
  }

  /// Who still has to hear "I'm safe", and why they haven't yet.
  void _afterCancel(SosState s, String? problem) {
    if (_replaced(s)) return;
    final waited = _now().difference(s._cancelledAt);
    final late = waited > _phonesWaitFor;
    // With no board to come back, LoRa can't be waited for forever.
    final lora = s.viaLora && waited < allClearFor ? s._loraLeft : 0;
    final unheard = s._untold.any((u) => !s._told.containsKey(u));
    final key = _roomOf(s);
    final phonesDone = late || s._untold.isEmpty && !s._gotItUnknown;
    if (phonesDone) _owedToPhones.remove(key);
    if (lora <= 0 && phonesDone) {
      if (unheard) _safeMissed.add(key);
      return _safeDone(s);
    }
    final phones = unheard && !late;
    if (lora < 2 && !phones) {
      _safeWaiting.remove(key);
    } else if (lora == 2 && !phones && s._told.isNotEmpty) {
      _safeWaiting[key] = _loraWaits;
    } else if (phones && lora < 2 && (s._loraLeft < 2 || s._told.isNotEmpty)) {
      _safeWaiting[key] = _phonesWait;
    } else {
      _safeWaiting[key] = problem ?? 'Your board could not send it';
    }
    _cancelLater(s);
    _changed();
  }

  void _owe(SosState s, bool owed) {
    final bubble = s.bubbleId;
    if (bubble == null) return;
    store.updateLocation(_roomOf(s), bubble, (l) => l.safeOwed = owed);
  }

  /// Saved at once, so that closing the app now can't lose the "I'm safe".
  void _over(SosState s) {
    final bubble = s.bubbleId;
    if (bubble == null) return;
    store.updateLocation(
      _roomOf(s),
      bubble,
      (l) => l
        ..ended = true
        // Still being sent: somebody may have it already.
        ..safeOwed = s.handedOver || s._sending != null,
    );
  }

  void _safeDone(SosState s) {
    _owe(s, false);
    s._allTold = true;
    if (_replaced(s)) return;
    _cancelling.remove(_roomOf(s));
    _owedToPhones.remove(_roomOf(s));
    _safeWaiting.remove(_roomOf(s));
    _changed();
  }

  void _cancelLater(SosState s) {
    if (_replaced(s)) return;
    final key = _roomOf(s);
    _cancels[key]?.cancel();
    _cancels[key] = Timer(cancelRepeatAfter, () {
      _cancels.remove(key);
      _sendCancel(s);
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
    _phoneTimer?.cancel();
    _findTimer?.cancel();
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
