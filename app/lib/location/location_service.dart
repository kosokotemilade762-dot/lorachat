import 'dart:async';

import 'package:flutter/foundation.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../chat/models.dart';
import '../geo/geo.dart';
import 'position_source.dart';

/// Your running live share (one at a time).
class LiveShare {
  LiveShare(this.conversationId, this.bubbleId, this.until);
  final String conversationId;
  final int bubbleId;
  DateTime until;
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

  /// Most live shares can be extended to this (the wire limit is 255 min).
  static const maxLive = Duration(minutes: 255);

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

  /// Starts sharing your position in [conversationId] for [liveFor]
  /// (stops any other live share first). Returns a user-facing error or null.
  Future<String?> startLive(String conversationId) async {
    await start();
    final f = _fix;
    if (f == null) return _noFixReason();
    if (_live != null) await stopLive();
    final until = _now().add(liveFor);
    final (id, error) = await service.sendLive(conversationId, f, until: until);
    if (id == null) return error;
    _live = LiveShare(conversationId, id, until);
    _liveTimer = Timer.periodic(liveEvery, (_) => _liveTick());
    notifyListeners();
    return null;
  }

  Future<void> _liveTick() async {
    final l = _live;
    final f = _fix;
    if (l == null) return;
    if (!_now().isBefore(l.until)) {
      await stopLive();
      return;
    }
    if (f == null) return;
    // A failed update (board away) is simply skipped; the next one may work.
    await service.sendLive(
      l.conversationId,
      f,
      until: l.until,
      bubbleId: l.bubbleId,
    );
  }

  /// Adds [liveFor] to the running share (up to [maxLive] from now).
  Future<void> extendLive() async {
    final l = _live;
    final f = _fix;
    if (l == null) return;
    final now = _now();
    var until = l.until.add(liveFor);
    if (until.difference(now) > maxLive) until = now.add(maxLive);
    l.until = until;
    notifyListeners();
    if (f != null) {
      await service.sendLive(
        l.conversationId,
        f,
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

  /// One-off pin of where you are now.
  Future<String?> sendPin(String conversationId) async {
    await start();
    final f = _fix;
    if (f == null) return _noFixReason();
    return service.sendPin(conversationId, f);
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
    super.dispose();
  }
}
