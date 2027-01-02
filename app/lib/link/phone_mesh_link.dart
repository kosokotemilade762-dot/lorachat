import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../crypto/user_id.dart';
import '../protocol/ble_message.dart';
import '../protocol/bridge_payload.dart';
import '../protocol/crc16.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';
import '../protocol/phone_message.dart';
import 'ble_node_link.dart';
import 'ble_transport.dart';
import 'history_exchange.dart';
import 'node_link.dart';
import 'phone_transport.dart';
import 'photo_exchange.dart';

class _Phone {
  _Phone(this.linkId, this.deviceId, {required this.outgoing});
  final String linkId;
  final String deviceId;
  final bool outgoing;

  /// Came in while every place was taken: only stays if it's a contact.
  bool extra = false;
  final splitter = PhoneSplitter();
  final joiner = PhoneJoiner();
  Timer? helloTimer;

  /// Runs while this is a second link to the same person.
  Timer? twinTimer;

  /// Known once their HELLO is in; only then does anything else flow.
  int? userId;

  /// When something last came in.
  DateTime? heardAt;

  /// The last write, so messages never mix their pieces.
  Future<void> tail = Future.value();

  /// Writes not finished yet.
  int writing = 0;

  /// Missed messages waiting for a free moment: photos let them go first.
  int patient = 0;

  double _relays = PhoneMeshLink.relayBurst.toDouble();
  DateTime? _relaysAt;

  /// Whether one more frame from this link may be passed on now.
  bool mayRelay(DateTime now) {
    final last = _relaysAt;
    _relaysAt = now;
    if (last != null) {
      // Not below 0: the clock may be set back.
      final s = max(0, now.difference(last).inMilliseconds) / 1000;
      _relays = min(
        PhoneMeshLink.relayBurst.toDouble(),
        _relays + s * PhoneMeshLink.relaysPerSecond,
      );
    }
    if (_relays < 1) return false;
    _relays--;
    return true;
  }
}

/// Other phones, directly over Bluetooth (PROTOCOL.md §7): instead of a board
/// in Bluetooth mode, and next to it while the app only listens.
///
/// To the chat code it looks like a board that is `connected` while at least
/// one phone is linked and `scanning` otherwise. Every phone advertises and
/// scans at once. Phones pass frames on to each other ([_relayOn]); what goes
/// on to a board is up to [onPassing] (PROTOCOL.md §7.6, §7.7).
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

  /// The other phone closes the second link it made to us in much less.
  static const twinTimeout = Duration(seconds: 10);
  static const writeTimeout = Duration(seconds: 10);

  /// Hops a frame from here may take; the most the header can carry.
  static const phoneTtl = maxTtl;

  /// The random wait before passing a frame on. Copies that come in meanwhile
  /// show who has it already.
  static const minRelayDelayMs = 50, maxRelayDelayMs = 250;

  /// One link can't make this phone pass on more than this: a burst, then a
  /// steady rate.
  static const relayBurst = 40, relaysPerSecond = 4;

  static const _maxSeen = 512;
  static const _maxWaiting = 64;

  /// Somebody further away is in reach this long after their last frame. They
  /// announce themselves about every 10 minutes.
  static const reachFor = Duration(minutes: 15);

  /// Not more often than this do we answer someone new further away.
  static const answerGap = Duration(seconds: 10);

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

  /// Whether this phone has no working board, so that its frames ask a bridge
  /// to send them on (PROTOCOL.md §7.7).
  bool Function() needsLora = () => false;

  /// Missed group messages, from link to link (PROTOCOL.md §7.8).
  HistoryExchange? history;

  /// Full photos (§7.9), after everything else.
  PhotoExchange? photos;

  /// Whether [userId] is a contact. They get a stranger's place when all are
  /// taken. A HELLO isn't proven, so somebody can still pose as one.
  bool Function(int userId) knows = (_) => false;

  /// Gets every new frame that isn't for this phone's user.
  void Function(Frame f, {required bool direct})? onPassing;

  /// One of somebody else's reached another phone through this one. Once for
  /// each phone.
  void Function(Frame f)? onPassedOn;

  /// People heard on LoRa through a bridge: user id -> when.
  final Map<int, DateTime> _onLora = {};
  _Phone? _bridge;
  DateTime? _bridgeAt;

  /// Whose phone brings this one LoRa messages, or null.
  int? get loraVia {
    final at = _bridgeAt;
    return at == null || now().difference(at) >= reachFor || !needsLora()
        ? null
        : _bridge?.userId;
  }

  final Set<int> _stay = {};
  @override
  void stayNearby(int msgId) {
    _stay.add(msgId);
    if (_stay.length > 64) _stay.remove(_stay.first);
  }

  BleProblem? _problem;
  BleProblem? get problem => _problem;

  int get phoneId => phoneIdOf(userId);

  @override
  Set<int> get near => {for (final p in _phones.values) ?p.userId};

  /// Linked, or heard through other phones a short while ago.
  @override
  bool reaches(int userId) =>
      reachesByPhones(userId) ||
      loraVia != null &&
          now().difference(_onLora[userId] ?? DateTime(0)) < reachFor;

  @override
  bool reachesByPhones(int userId) =>
      near.contains(userId) || _inReach(phoneIdOf(userId));

  bool _inReach(int phone) =>
      _far[phone]?.values.any((at) => now().difference(at) < reachFor) ?? false;

  /// Phones heard through others: phone id -> over which links, and when.
  final Map<int, Map<_Phone, DateTime>> _far = {};
  Timer? _answerTimer;
  DateTime? _answeredAt;

  /// Frames sent or heard lately, and who is known to have each: a copy of one
  /// is neither shown nor passed on again. The same rule as the boards' (§6.4).
  final Map<String, Set<_Phone>> _seen = {};
  final Map<String, Timer> _waiting = {}; // about to be passed on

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
      p.twinTimer?.cancel();
      if (p.userId case final user?) _sideClosed(user);
    }
    _phones.clear();
    _retryAt.clear();
    for (final t in _waiting.values) {
      t.cancel();
    }
    _waiting.clear();
    _seen.clear();
    _far.clear();
    _onLora.clear();
    _bridge = _bridgeAt = null;
    _answerTimer?.cancel();
    _answerTimer = null;
    _answeredAt = null;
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
        p?.heardAt = now();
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
      // One more may say who it is.
      if (o.outgoing || _phones.length > maxLinks) {
        unawaited(_close(p));
        return;
      }
      p.extra = true;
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
      case HistRooms() || HistHave() || HistItem():
        if (p.userId != null) history?.onMessage(p.userId!, m);
      case PhotoGet() || PhotoPiece():
        if (p.userId != null) photos?.onMessage(p.userId!, m);
    }
  }

  void _onHello(_Phone p, int user) {
    if (user == userId) {
      unawaited(_close(p)); // our own key on another phone
      return;
    }
    if (p.extra && _phones.length > maxLinks && !_makeRoom(p, user)) {
      unawaited(_close(p));
      return;
    }
    p.extra = false;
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
      if (extra.outgoing) {
        unawaited(_close(extra));
      } else {
        // Theirs to close. If they don't, it still can't keep the place: the
        // one they last used stays, the other may be dead.
        p.twinTimer = Timer(twinTimeout, () => _closeTwins(user));
      }
      // They may have restarted, and know nothing of what we did before.
      _sideOpened(user);
      return;
    }
    if (state == LinkState.connected) {
      _sideOpened(user);
      final a = _announce;
      if (a != null) {
        unawaited(_write(p, PhoneFrame(_frame(a, msgId: _newId()).encode())));
      }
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
    _sideOpened(user);
  }

  void _sideOpened(int user) {
    history?.onLinked(user);
    photos?.onLinked(user);
  }

  void _sideClosed(int user) {
    history?.onClosed(user);
    photos?.onClosed(user);
  }

  /// Lets go of the stranger not heard for longest, if [user] is a contact who
  /// has no link yet.
  bool _makeRoom(_Phone p, int user) {
    if (!knows(user) || near.contains(user)) return false;
    DateTime last(_Phone x) => x.heardAt ?? DateTime(0);
    final strangers =
        _phones.values
            .where((x) => x != p && !(x.userId != null && knows(x.userId!)))
            .toList()
          ..sort((a, b) => last(a).compareTo(last(b)));
    if (strangers.isEmpty) return false;
    unawaited(_close(strangers.first));
    return true;
  }

  /// Leaves [user] the one link they last used.
  void _closeTwins(int user) {
    DateTime last(_Phone x) => x.heardAt ?? DateTime(0);
    final links = _phones.values.where((x) => x.userId == user).toList()
      ..sort((a, b) => last(b).compareTo(last(a)));
    for (final extra in links.skip(1)) {
      unawaited(_close(extra));
    }
  }

  int _newId() => _rng.nextInt(0xFFFFFFFF) + 1;

  void _onFrame(_Phone p, Uint8List raw) {
    final Frame f;
    try {
      f = Frame.decode(raw);
    } on FrameFormatException {
      return;
    }
    final key = _keyOf(f);
    final bridged = f.type == FrameType.bridged;
    final has = _seen[key];
    // With the TTL it was sent with: two people can share a phone id.
    final direct =
        p.userId != null &&
        phoneIdOf(p.userId!) == f.src &&
        (f.ttl == phoneTtl || f.type == FrameType.roomAck);
    if (has != null) {
      has.add(p); // no need to send it there any more
      if (!direct && !bridged && f.src != phoneId) {
        (_far[f.src] ??= {})[p] = now();
      }
      // From a courier, when our receipt was lost: the chat code answers it
      // again, but not a copy that is seconds old. It is never passed on.
      if (f.type == FrameType.dm && isFor(userId, f)) {
        onBytesFromNode(BleRecv(rssi: 0, frame: raw).encode());
      }
      return;
    }
    _remember(key).add(p);
    if (bridged) {
      _heardLora(p, f);
    } else if (!direct) {
      _heardFar(p, f);
    }
    if (!isFor(userId, f)) {
      if (f.ttl > 0) _relayLater(p, f, key);
      onPassing?.call(f, direct: direct);
    } else if (f.type == FrameType.dmAck) {
      _tellCarriers(p, f);
    }
    if (f.dst != broadcastId && f.dst != phoneId) return;
    // 0 = not measured: it came through others, or the link comes from a phone
    // we never scanned.
    final rssi = direct ? (_rssi[p.deviceId] ?? 0).clamp(-128, 0) : 0;
    onBytesFromNode(BleRecv(rssi: rssi, frame: raw).encode());
  }

  // ------------------------------------------------------------ passing on

  static String _keyOf(Frame f) => '${f.src}:${f.msgId}:${crc16(f.payload)}';

  Set<_Phone> _remember(String key) {
    if (_seen.length >= _maxSeen) _seen.remove(_seen.keys.first);
    return _seen[key] = {};
  }

  /// Our DM arrived. Phones that took a copy may not have seen its receipt, and
  /// would keep trying (PROTOCOL.md §7.7). They don't pass this on.
  void _tellCarriers(_Phone from, Frame f) {
    final int acked;
    try {
      acked = DmAckPayload.decode(f.payload).ackedMsgId;
    } on PayloadFormatException {
      return;
    }
    final done = Frame(
      type: f.type,
      ttl: 0,
      src: f.src,
      dst: f.dst,
      msgId: f.msgId,
      payload: f.payload,
    ).encode();
    if (_sending.containsKey(acked)) _sending[acked] = done;
    for (final p in _phones.values.toList()) {
      if (p != from && tookIt(acked).contains(p.userId)) {
        unawaited(_write(p, PhoneFrame(done)));
      }
    }
  }

  /// Messages still being written to somebody, with the receipt if it is here
  /// already.
  final Map<int, Uint8List?> _sending = {};

  void _heardLora(_Phone p, Frame f) {
    _bridge = p;
    _bridgeAt = now();
    try {
      final inner = BridgedPayload.decode(f.payload);
      if (inner.type == FrameType.announce) {
        final a = AnnouncePayload.decode(inner.payload);
        _onLora[userIdFromPublicKey(a.publicKey)] = now();
      }
    } on PayloadFormatException {
      // Not ours to judge: the chat code ignores it.
    }
  }

  /// Sends a frame from LoRa to the linked phones, unless it is known here.
  void pass(Frame f) {
    if (state != LinkState.connected) return;
    final key = _keyOf(f);
    // The bridge lets the same DM through twice only for a courier's copy.
    if (_seen.containsKey(key) && f.type != FrameType.dm) return;
    _remember(key);
    final frame = PhoneFrame(f.encode());
    for (final p in _targets(f)) {
      unawaited(_passOn(p, frame, f));
    }
  }

  Future<void> _passOn(
    _Phone p,
    PhoneFrame frame,
    Frame f, {
    bool Function()? skip,
  }) async {
    if (await _write(p, frame, skip: skip)) onPassedOn?.call(f);
  }

  /// Hands [f] to one linked phone: it may know the way from there. False if it
  /// didn't get it.
  Future<bool> passTo(int userId, Frame f) async {
    final p = _phones.values.where((p) => p.userId == userId).firstOrNull;
    if (p == null) return false;
    final key = _keyOf(f);
    (_seen[key] ?? _remember(key)).add(p);
    final ok = await _write(p, PhoneFrame(f.encode()));
    if (!ok) _seen[key]?.remove(p);
    return ok;
  }

  /// Someone further away. If they are new, they don't know about us either:
  /// say who we are, a little later so that not everyone does at once.
  void _heardFar(_Phone p, Frame f) {
    final known =
        _inReach(f.src) || near.any((user) => phoneIdOf(user) == f.src);
    (_far[f.src] ??= {})[p] = now();
    if (known || f.type != FrameType.announce || _announce == null) return;
    if (_answerTimer?.isActive ?? false) return;
    final last = _answeredAt;
    final gap = last == null
        ? Duration.zero
        : answerGap - now().difference(last);
    final wait = Duration(milliseconds: 500 + _rng.nextInt(2000));
    _answerTimer = Timer(gap > wait ? gap : wait, () {
      _answeredAt = now();
      final frame = _frame(_announce!, msgId: _newId());
      for (final to in _targets(frame)) {
        unawaited(_write(to, PhoneFrame(frame.encode())));
      }
    });
  }

  void _relayLater(_Phone from, Frame f, String key) {
    if (_waiting.length >= _maxWaiting || !from.mayRelay(now())) return;
    final wait =
        minRelayDelayMs + _rng.nextInt(maxRelayDelayMs - minRelayDelayMs);
    _waiting[key] = Timer(Duration(milliseconds: wait), () {
      _waiting.remove(key);
      _relayOn(f, key);
    });
  }

  /// Passes [f] on to linked phones that aren't known to have it. Hearing it
  /// from one phone doesn't cancel the others: unlike on LoRa, they may not
  /// have heard that copy.
  void _relayOn(Frame f, String key) {
    final has = _seen[key] ?? const <_Phone>{};
    final frame = PhoneFrame(
      Frame(
        type: f.type,
        flags: f.flags,
        ttl: f.ttl - 1,
        src: f.src,
        dst: f.dst,
        msgId: f.msgId,
        payload: f.payload,
      ).encode(),
    );
    for (final p in _targets(f)) {
      // Asked when it is really sent: it may have to wait for other writes.
      unawaited(_passOn(p, frame, f, skip: () => has.contains(p)));
    }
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
    p.twinTimer?.cancel();
    _far.removeWhere((_, via) => (via..remove(p)).isEmpty);
    if (_bridge == p) _bridge = _bridgeAt = null;
    if (p.userId != null && !near.contains(p.userId)) {
      _sideClosed(p.userId!);
    }
    if (state == LinkState.connected && nearby == 0) {
      setState(LinkState.scanning);
    } else {
      notifyListeners();
    }
  }

  // -------------------------------------------------------------- sending

  /// Our own frame. The app's TTL setting is for LoRa; only "one hop" (0)
  /// means the same here.
  Frame _frame(BleSend s, {int? msgId}) {
    final f = Frame(
      type: s.type,
      flags: _marks(s) ? FrameFlags.needsLora : 0,
      ttl: s.ttl == 0 ? 0 : phoneTtl,
      src: phoneId,
      dst: s.dst,
      msgId: msgId ?? s.msgId,
      payload: s.payload,
    );
    _remember(_keyOf(f)); // so that a copy coming back is ignored
    return f;
  }

  /// Whether [s] should cross to LoRa: not if its recipient is right here.
  bool _marks(BleSend s) {
    if (!needsLora() ||
        !BridgedPayload.canCarry(s.type) ||
        _stay.contains(s.msgId)) {
      return false;
    }
    final f = Frame(
      type: s.type,
      ttl: 0,
      src: phoneId,
      dst: s.dst,
      msgId: s.msgId,
      payload: s.payload,
    );
    return !near.any((user) => isFor(user, f));
  }

  /// Just the recipient if they are linked, otherwise everyone: somebody may
  /// know the way. A second link to the same person only lasts a moment, and
  /// their phone ignores copies.
  List<_Phone> _targets(Frame f) {
    final all = _phones.values.where((p) => p.userId != null).toList();
    final them = all.where((p) => isFor(p.userId!, f)).toList();
    return them.isEmpty ? all : them;
  }

  /// Whether [f] is addressed to [user]. Two people can share a phone id, so
  /// the user id decides where the payload has one.
  static bool isFor(int user, Frame f) {
    if (f.dst == broadcastId) return false;
    try {
      switch (f.type) {
        case FrameType.dm:
          return DmPayload.decode(f.payload).toUser == user;
        case FrameType.dmAck:
          return DmAckPayload.decode(f.payload).toUser == user;
      }
    } on PayloadFormatException {
      // Fall back to the address.
    }
    return f.dst == phoneIdOf(user);
  }

  /// For what can wait (missed messages, and photos [last]): goes out once
  /// nothing else is waiting for this link. False if it didn't get there.
  /// The newest link counts: an older one to the same person is about to close.
  Future<bool> sendWhenIdle(
    int user,
    PhoneMessage m, {
    bool last = false,
    bool Function()? skip,
  }) async {
    while (true) {
      final p = _phones.values.where((p) => p.userId == user).lastOrNull;
      if (p == null) return false;
      if (p.writing == 0 && !(last && p.patient > 0)) {
        return _write(p, m, skip: skip);
      }
      if (!last) p.patient++;
      await p.tail;
      if (!last) p.patient--;
    }
  }

  Future<bool> _write(_Phone p, PhoneMessage m, {bool Function()? skip}) {
    p.writing++;
    final done = p.tail.then((_) async {
      try {
        if (skip?.call() ?? false) return false;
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
      } finally {
        p.writing--;
      }
    });
    p.tail = done;
    return done;
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final BleMessage m;
    try {
      m = BleMessage.decode(bytes);
    } on BleFormatException {
      return; // not a message: nothing to send
    }
    await submit(m);
  }

  final Map<int, Set<int>> _took = {}; // msg_id -> user ids
  @override
  Set<int> tookIt(int msgId) => _took[msgId] ?? const {};

  final Set<int> _marked = {}; // of [_took]: couriers only keep marked ones
  @override
  Set<int> carriersOf(int msgId) =>
      _marked.contains(msgId) ? tookIt(msgId) : const {};

  /// Answers like a board. False if no phone got it.
  @override
  Future<bool> submit(BleMessage message) async {
    if (message is! BleSend) return true; // questions only a board can answer
    if (message.type == FrameType.announce) _announce = message;
    final took = <int>{};
    final frame = _frame(message);
    final raw = PhoneFrame(frame.encode());
    final id = message.msgId;
    _sending[id] = null;
    await Future.wait([
      for (final p in _targets(frame))
        _write(p, raw).then((ok) {
          if (ok) took.add(p.userId!);
        }),
    ]);
    final receipt = _sending.remove(id);
    if (receipt != null) {
      for (final p in _phones.values.toList()) {
        if (took.contains(p.userId)) unawaited(_write(p, PhoneFrame(receipt)));
      }
    }
    if (_disposed || took.isEmpty) return false;
    _took[message.msgId] = took;
    if (frame.flags & FrameFlags.needsLora != 0) {
      _marked.add(message.msgId);
    } else {
      _marked.remove(message.msgId);
    }
    if (_took.length > 32) {
      final oldest = _took.keys.first;
      _took.remove(oldest);
      _marked.remove(oldest);
    }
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
