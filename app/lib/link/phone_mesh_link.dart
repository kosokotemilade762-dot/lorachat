import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../protocol/ble_message.dart';
import '../protocol/frame.dart';
import '../protocol/phone_message.dart';
import 'ble_node_link.dart';
import 'ble_transport.dart';
import 'node_link.dart';
import 'phone_transport.dart';

class _Phone {
  _Phone(this.linkId, this.deviceId, {required this.outgoing});
  final String linkId;
  final String deviceId;
  final bool outgoing;
  final splitter = PhoneSplitter();
  final joiner = PhoneJoiner();
  Timer? helloTimer;

  /// Known once their HELLO is in; only then does anything else flow.
  int? userId;

  /// The last write, so messages never mix their pieces.
  Future<void> tail = Future.value();
}

/// Other phones, directly over Bluetooth (PROTOCOL.md §7): instead of a board
/// in Bluetooth mode, and next to it while the app only listens.
///
/// To the chat code it looks like a board that is `connected` while at least
/// one phone is linked and `scanning` otherwise. Every phone advertises and
/// scans at once. Frames only go to directly linked phones; relaying is a
/// later slice (docs/design/bluetooth-phone-mesh.md).
class PhoneMeshLink extends NodeLink {
  PhoneMeshLink({
    required this.bluetooth,
    required this.transport,
    required this.userId,
    super.now,
    Random? random,
  }) : _rng = random ?? Random();

  /// Permissions and on/off; the same Bluetooth the board link uses.
  final BleTransport bluetooth;
  final PhoneTransport transport;
  final int userId;
  final Random _rng;

  /// Phones have few connections to spare; tune by testing.
  static const maxLinks = 4;
  static const helloTimeout = Duration(seconds: 10);
  static const retryAfter = Duration(seconds: 5);
  static const byeTimeout = Duration(seconds: 2);
  static const writeTimeout = Duration(seconds: 10);

  /// Two phones that see each other at the same moment would both connect.
  static const maxConnectDelayMs = 1500;

  final Map<String, _Phone> _phones = {}; // by link id

  /// The newest connection per link id, also while it says goodbye. A write
  /// that was stuck on an older one must not go on through it.
  final Map<String, _Phone> _newest = {};
  final Map<String, Timer> _connecting = {}; // by device id
  final Map<String, DateTime> _retryAt = {};
  final Map<String, int> _userOf = {}; // device id -> user id
  final Map<String, int> _rssi = {};
  StreamSubscription<PhoneEvent>? _events;
  StreamSubscription<BleRadioStatus>? _status;

  /// Counts starts and stops, so an older start can tell it's out of date.
  int _run = 0;

  /// Turning the radio on and off, one at a time and in order.
  Future<void> _radio = Future.value();
  bool _disposed = false;

  /// Our last ANNOUNCE, for phones that link up later.
  BleSend? _announce;

  BleProblem? _problem;
  BleProblem? get problem => _problem;

  int get phoneId => phoneIdOf(userId);

  @override
  Set<int> get near => {for (final p in _phones.values) ?p.userId};

  @override
  bool get isDemo => false;
  @override
  bool get isPhones => true;
  @override
  String get notReadyText => 'No LoRaChat phones nearby yet';

  Future<void> openSettings() => bluetooth.openSettings();

  // ------------------------------------------------------------ on and off

  /// Turns Bluetooth mode on. On failure [problem] says why.
  @override
  Future<void> startScan() async {
    if (state != LinkState.idle && state != LinkState.lost) return;
    final run = ++_run;
    _problem = null;
    setBoard(
      const DiscoveredBoard(id: 'phones', name: 'Bluetooth mode', rssi: 0),
    );
    setState(LinkState.scanning);
    _status ??= bluetooth.statusChanges().listen(_onRadio, onError: (_) {});
    try {
      final problem = await _blocker();
      if (run != _run) return;
      if (problem != null) return _failed(problem);
      await _inOrder(() async {
        if (run != _run) return;
        // Only now: before its turn, events are still from the last session.
        _events = transport.events.listen(_onEvent);
        await transport.start();
      });
    } catch (e) {
      debugPrint('Bluetooth mode: $e');
      if (run == _run) _failed(BleProblem.scanFailed);
    }
  }

  Future<void> _inOrder(Future<void> Function() f) {
    final done = _radio.then((_) => f());
    _radio = done.catchError((Object _) {}); // the caller handles it
    return done;
  }

  Future<void> _radioOff() => _inOrder(transport.stop);

  bool get _on => state == LinkState.scanning || state == LinkState.connected;

  Future<BleProblem?> _blocker() async {
    var p = await bluetooth.ensurePermissions();
    if (p == BlePermission.granted) {
      p = await transport.ensureAdvertisePermission();
    }
    if (p == BlePermission.blocked) return BleProblem.permissionBlocked;
    if (p == BlePermission.denied) return BleProblem.permissionDenied;
    return switch (await bluetooth.readyStatus()) {
      BleRadioStatus.ready => null,
      BleRadioStatus.off => BleProblem.bluetoothOff,
      BleRadioStatus.locationOff => BleProblem.locationOff,
      BleRadioStatus.unauthorized => BleProblem.permissionBlocked,
      BleRadioStatus.unsupported => BleProblem.unsupported,
      BleRadioStatus.unknown => BleProblem.notReady,
    };
  }

  void _failed(BleProblem p) {
    _run++;
    _drop();
    _newest.clear();
    unawaited(_radioOff());
    _problem = p;
    setState(LinkState.lost);
  }

  void _onRadio(BleRadioStatus s) {
    if (s == BleRadioStatus.off && _on) {
      _failed(BleProblem.bluetoothOff);
    } else if (s == BleRadioStatus.ready &&
        state == LinkState.lost &&
        _problem == BleProblem.bluetoothOff) {
      unawaited(startScan());
    }
  }

  void _drop() {
    unawaited(_events?.cancel());
    _events = null;
    for (final t in _connecting.values) {
      t.cancel();
    }
    _connecting.clear();
    for (final p in _phones.values) {
      p.helloTimer?.cancel();
    }
    _phones.clear();
    _retryAt.clear();
  }

  /// Turns Bluetooth mode off, telling linked phones so they let go too.
  @override
  Future<void> disconnect() async {
    _run++;
    final phones = _phones.values.toList();
    _drop();
    _problem = null;
    unawaited(_status?.cancel());
    _status = null;
    setBoard(null);
    setState(LinkState.idle);
    await _inOrder(() async {
      // A stuck write must not keep this phone findable.
      await Future.wait([for (final p in phones) _write(p, const PhoneBye())])
          .timeout(byeTimeout, onTimeout: () => const []);
      _newest.clear();
      await transport.stop();
    });
  }

  @override
  Future<void> stopScan() => disconnect();
  @override
  Future<void> connect(DiscoveredBoard board) => startScan();

  // ---------------------------------------------------------------- links

  void _onEvent(PhoneEvent e) {
    switch (e) {
      case final PhoneFound f:
        _onFound(f);
      case final PhoneOpened o:
        _onOpened(o);
      case final PhoneClosed c:
        _remove(c.linkId);
      case final PhoneData d:
        final p = _phones[d.linkId];
        final whole = p?.joiner.add(d.chunk);
        final m = whole == null ? null : PhoneMessage.decode(whole);
        if (m != null) _onMessage(p!, m);
    }
  }

  void _onFound(PhoneFound f) {
    final id = f.deviceId;
    if (f.rssi != null) _rssi[id] = f.rssi!;
    final wait = _retryAt[id];
    if (_connecting.containsKey(id) ||
        _phones.length + _connecting.length >= maxLinks ||
        _phones.values.any((p) => p.deviceId == id) ||
        near.contains(_userOf[id]) ||
        (wait != null && now().isBefore(wait))) {
      return;
    }
    _connecting[id] = Timer(
      Duration(milliseconds: _rng.nextInt(maxConnectDelayMs)),
      () => _connect(id),
    );
  }

  Future<void> _connect(String id) async {
    final run = _run;
    // They may have connected to us while we waited.
    if (!_phones.values.any((p) => p.deviceId == id)) {
      try {
        await transport.connect(id);
      } catch (_) {
        if (run == _run) _retryAt[id] = now().add(retryAfter);
      }
    }
    if (run == _run) _connecting.remove(id);
  }

  void _onOpened(PhoneOpened o) {
    _remove(o.linkId); // the same phone again: the old link is dead
    final p = _Phone(o.linkId, o.deviceId, outgoing: o.outgoing);
    _newest[o.linkId] = p;
    _connecting.remove(o.deviceId)?.cancel();
    if (_phones.length >= maxLinks) {
      unawaited(_close(p));
      return;
    }
    _phones[o.linkId] = p;
    p.helloTimer = Timer(helloTimeout, () => _close(p));
    if (o.outgoing) unawaited(_write(p, PhoneHello(userId)));
  }

  void _onMessage(_Phone p, PhoneMessage m) {
    switch (m) {
      case final PhoneHello h:
        if (p.userId == null) _onHello(p, h.userId);
      case PhoneBye():
        unawaited(_close(p, bye: false));
      case final PhoneFrame f:
        if (p.userId != null) _onFrame(p, f.raw);
    }
  }

  void _onHello(_Phone p, int user) {
    if (user == userId) {
      unawaited(_close(p)); // our own key on another phone
      return;
    }
    p.helloTimer?.cancel();
    if (!p.outgoing) unawaited(_write(p, PhoneHello(userId)));
    final other = _phones.values
        .where((x) => x != p && x.userId == user)
        .firstOrNull;
    p.userId = user;
    _userOf[p.deviceId] = user;
    if (other != null) {
      // Both phones connected. Keep the link made by the higher user_id, so
      // both sides pick the same one; of two alike, keep the older.
      final keepOutgoing = userId > user;
      final extra = other.outgoing != p.outgoing && p.outgoing == keepOutgoing
          ? other
          : p;
      if (extra.outgoing) unawaited(_close(extra));
      return;
    }
    if (state == LinkState.connected) {
      final a = _announce;
      if (a != null) unawaited(_write(p, _frame(a, msgId: _newId())));
      notifyListeners();
      return;
    }
    onBytesFromNode(
      BleNodeInfo(
        nodeId: phoneId,
        protoVer: protocolVersion,
        defaultTtl: 0,
        queueDepth: 0,
        batteryMv: 0,
        fwVersion: 'phone',
      ).encode(),
    );
    setState(LinkState.connected); // ChatService announces us now
  }

  int _newId() => _rng.nextInt(0xFFFFFFFF) + 1;

  void _onFrame(_Phone p, Uint8List raw) {
    final Frame f;
    try {
      f = Frame.decode(raw);
    } on FrameFormatException {
      return;
    }
    if (f.dst != broadcastId && f.dst != phoneId) return;
    // 0 = not measured: some links come from a phone we never scanned.
    final rssi = (_rssi[p.deviceId] ?? 0).clamp(-128, 0);
    onBytesFromNode(BleRecv(rssi: rssi, frame: raw).encode());
  }

  Future<void> _close(_Phone p, {bool bye = true}) async {
    _retryAt[p.deviceId] = now().add(retryAfter);
    _remove(p.linkId);
    if (bye && !p.outgoing) await _write(p, const PhoneBye());
    if (_isNewest(p)) await transport.close(p.linkId);
  }

  bool _isNewest(_Phone p) => identical(_newest[p.linkId], p);

  void _remove(String linkId) {
    final p = _phones.remove(linkId);
    if (p == null) return;
    p.helloTimer?.cancel();
    if (state == LinkState.connected && nearby == 0) {
      setState(LinkState.scanning);
    } else {
      notifyListeners();
    }
  }

  // -------------------------------------------------------------- sending

  PhoneFrame _frame(BleSend s, {int? msgId}) => PhoneFrame(
    Frame(
      type: s.type,
      ttl: s.ttl,
      src: phoneId,
      dst: s.dst,
      msgId: msgId ?? s.msgId,
      payload: s.payload,
    ).encode(),
  );

  /// Everyone, or just the recipient. A second link to the same person only
  /// lasts a moment, and their phone ignores copies.
  Iterable<_Phone> _targets(int dst) => _phones.values.where((p) {
    final user = p.userId;
    return user != null && (dst == broadcastId || phoneIdOf(user) == dst);
  });

  Future<bool> _write(_Phone p, PhoneMessage m) {
    final done = p.tail.then((_) async {
      try {
        final size = await transport.maxChunk(p.linkId);
        for (final chunk in p.splitter.split(m.encode(), size)) {
          if (!_isNewest(p)) return false;
          await transport.write(p.linkId, chunk).timeout(writeTimeout);
        }
        return true;
      } on TimeoutException {
        // An SOS over LoRa may be waiting for this answer. Only the side that
        // connected can end the link; the other one still hears this phone.
        if (p.outgoing && _phones[p.linkId] == p) {
          unawaited(_close(p, bye: false));
        }
        return false;
      } catch (_) {
        return false; // a dead link reports itself as closed
      }
    });
    p.tail = done;
    return done;
  }

  @override
  Future<void> writeBytes(Uint8List bytes) => submit(BleMessage.decode(bytes));

  final Map<int, Set<int>> _took = {}; // msg_id -> user ids
  @override
  Set<int> tookIt(int msgId) => _took[msgId] ?? const {};

  /// Answers like a board. False if no phone got it.
  @override
  Future<bool> submit(BleMessage message) async {
    if (message is! BleSend) return true; // questions only a board can answer
    if (message.type == FrameType.announce) _announce = message;
    final took = <int>{};
    await Future.wait([
      for (final p in _targets(message.dst))
        _write(p, _frame(message)).then((ok) {
          if (ok) took.add(p.userId!);
        }),
    ]);
    if (_disposed || took.isEmpty) return false;
    _took[message.msgId] = took;
    if (_took.length > 32) _took.remove(_took.keys.first);
    onBytesFromNode(
      BleTxDone(msgId: message.msgId, status: TxStatus.sent).encode(),
    );
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _run++;
    _drop();
    unawaited(_status?.cancel());
    if (state != LinkState.idle) unawaited(_radioOff());
    super.dispose();
  }
}
