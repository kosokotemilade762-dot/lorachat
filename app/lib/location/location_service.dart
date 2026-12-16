import 'dart:async';

import 'package:flutter/foundation.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../chat/models.dart';
import '../geo/geo.dart';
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
  SosState({required this.startedAt, this.note = ''});
  final DateTime startedAt;
  int? bubbleId;
  String note;

  /// Times it went out over the radio.
  int sent = 0;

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
  Timer? _sosTimer;
  Timer? _cancelTimer;

  /// Latest position of this phone (null until the first fix).
  GeoFix? get fix => _fix;
  LocationAccess? get access => _access;

  /// True when [fix] is the demo stand-in, not GPS.
  bool get usingDemoPosition => _usingDemoPosition;
  LiveShare? get live => _live;
  SosState? get sos => _sos;

  /// Asks for permission (once) and starts following the phone's position.
  Future<LocationAccess> start() => _starting ??= _start();

  Future<LocationAccess> _start() async {
    final a = await positions.requestAccess();
    _access = a;
    if (a == LocationAccess.granted) {
      _sub = positions.watch().listen(
        _onFix,
        onError: (Object _) {}, // GPS hiccups: keep the last fix
      );
    } else {
      _starting = null; // allow asking again later
      _useDemoPositionIfAny();
    }
    notifyListeners();
    return a;
  }

  /// Opens the OS settings so the user can allow location / turn GPS on.
  Future<void> openSettings() =>
      positions.openSettings(_access ?? LocationAccess.denied);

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
    final s = _sos;
    if (first && s != null) _sendSos();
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
    final f = _fix;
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
    final f = _fix;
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
    final f = _fix;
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
    final f = _fix;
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
  /// [sosEvery] until cancelled.
  Future<void> startSos({String note = ''}) async {
    unawaited(start());
    _cancelTimer?.cancel();
    _sos ??= SosState(startedAt: _now(), note: note);
    notifyListeners();
    await _sendSos();
    _sosTimer?.cancel();
    _sosTimer = Timer.periodic(sosEvery, (_) => _sendSos());
  }

  /// The app was closed while your SOS was on: keep sending it (you never
  /// said you're safe). Called once at startup.
  Future<void> resumeSos() async {
    final found = store.unfinishedOwnSos;
    if (found == null || _sos != null) return;
    final (_, m) = found;
    _sos = SosState(startedAt: m.at, note: m.location!.note)
      ..bubbleId = m.msgId;
    await startSos(note: m.location!.note);
  }

  /// Changes the note; it goes out with the next repeat (and now).
  Future<void> setSosNote(String note) async {
    final s = _sos;
    if (s == null || s.note == note) return;
    s.note = note;
    await _sendSos();
  }

  Future<void> _sendSos() async {
    final s = _sos;
    if (s == null) return;
    final (id, error) = await service.sendSos(
      active: true,
      fix: _usingDemoPosition && !_demoAllowed ? null : _fix,
      note: s.note,
      bubbleId: s.bubbleId,
    );
    if (_sos != s) return; // cancelled meanwhile
    s
      ..bubbleId = id ?? s.bubbleId
      ..lastError = error;
    if (error == null) s.sent++;
    notifyListeners();
  }

  /// The demo position is only "real" in demo mode, where everyone is fake.
  bool get _demoAllowed => service.link.isDemo;

  /// "I'm safe": cancels the SOS, sent twice [cancelRepeatAfter] apart.
  Future<void> cancelSos() async {
    final s = _sos;
    if (s == null) return;
    _sosTimer?.cancel();
    _sosTimer = null;
    _sos = null;
    notifyListeners();
    Future<void> send() => service.sendSos(
      active: false,
      fix: _fix,
      note: s.note,
      bubbleId: s.bubbleId,
    );
    await send();
    _cancelTimer = Timer(cancelRepeatAfter, send);
  }

  // ---------------------------------------------------------------- people

  /// Distance from you to [p], if both positions are known.
  double? distanceTo(PersonLocation p) => ChatStore.distanceTo(_fix?.point, p);

  @override
  void dispose() {
    _sub?.cancel();
    _liveTimer?.cancel();
    _sosTimer?.cancel();
    _cancelTimer?.cancel();
    _historyTimer?.cancel();
    super.dispose();
  }
}
