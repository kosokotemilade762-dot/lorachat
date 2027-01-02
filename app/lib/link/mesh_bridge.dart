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
import 'couriers.dart';
import 'helped.dart';
import 'node_link.dart';
import 'phone_mesh_link.dart';

/// Carries frames between phones nearby and the LoRa mesh, for people whose
/// own board is missing or dead (PROTOCOL.md §7.7, DECISIONS #118). It can't
/// read them.
///
/// Towards LoRa it only takes what a phone marked as needing it
/// ([FrameFlags.needsLora]); everybody with a working board sends their own.
class MeshBridge {
  MeshBridge({
    required this.board,
    required this.phones,
    required this.userId,
    required this.now,
    Random? random,
  }) : _rng = random ?? Random() {
    phones
      ..onPassing = onPhoneFrame
      ..onPassedOn = helped.count
      ..addListener(_onPhones);
    toGuests = GuestLink(board, phoneIdOf(userId), doors: doors, now: now);
  }

  final NodeLink board;
  final PhoneMeshLink phones;
  final int userId;
  final DateTime Function() now;
  final Random _rng;

  /// What this phone did for others today.
  late final helped = Helped(now: now);

  /// Through whose board people without one were heard last.
  late final doors = Doors(now: now);

  /// To people who are behind somebody else's bridge.
  late final GuestLink toGuests;

  late final couriers = Couriers(
    now: now,
    near: () => phones.near,
    give: (userId, f) async {
      final ok = await phones.passTo(userId, f);
      if (ok) helped.count(f);
      return ok;
    },
    toBoard: _again,
  );
  Set<int> _near = const {};

  void _onPhones() {
    final near = phones.near;
    for (final gone in _near.difference(near)) {
      final id = phoneIdOf(gone);
      if (_unwelcomed.contains(id)) _missedWelcome.add(id);
    }
    final joined = near.difference(_near).isNotEmpty;
    _near = near;
    if (joined) couriers.check();
  }

  /// Like the app's own messages.
  static const loraTtl = 3;

  /// The random wait before a frame goes on to LoRa: another bridge may be
  /// first. DMs wait less and receipts hardly, or the sender tries again.
  static const minWaitMs = 300, maxWaitMs = 3000;
  static const maxDmWaitMs = 2000, maxAckWaitMs = 300;

  /// Everybody's messages together: a burst, then a steady rate.
  static const burst = 8;
  static const refill = Duration(seconds: 5);
  static const maxWaiting = 16;

  /// Phones are kept up to date this long after their last marked frame.
  static const guestFor = Duration(minutes: 15);

  /// One less than a phone's own: these aren't straight from their sender.
  static const _ttl = PhoneMeshLink.phoneTtl - 1;

  /// After this the same copy of a DM comes from a courier, not a relay.
  static const againAfter = Duration(minutes: 2);

  /// A board that is gone or busy gets this many more tries, [refill] apart.
  static const maxRetries = 6;

  static const answerWithin = Duration(seconds: 60);
  static const _noNews = -1;

  /// Anybody can make up new people, and everyone linked hears a welcome: not
  /// more often than this. One counts for all who came meanwhile.
  static const welcomeGap = Duration(seconds: 15);
  static const maxGuests = 64;

  /// Sends [f], which came over the internet, to LoRa (PROTOCOL.md §8.4) with
  /// the same waits and limits as for phones nearby. Completes with whether it
  /// is there now: another bridge may have been first. Null: not now, or it
  /// crossed already. [urgent], for an SOS: at once, and it always fits.
  /// [waitMs]: whose turn it is was worked out already.
  Future<bool>? fromInternet(Frame f, {bool urgent = false, int? waitMs}) {
    final p = BridgedPayload.wrap(f, fromBoard: false);
    if (p == null || !_boardUp) return null;
    if (_waiting.length >= maxWaiting && !urgent) return null;
    final key = _keyOf(f);
    if (!_cross(key)) return null;
    final (least, most) = switch (f.type) {
      _ when urgent => (0, 1),
      FrameType.dmAck => (0, maxAckWaitMs),
      FrameType.dm => (minWaitMs, maxDmWaitMs),
      _ => (minWaitMs, maxWaitMs),
    };
    return _later(
      key,
      waitMs != null && !urgent
          ? waitMs
          : least + _rng.nextInt(most - least),
      f,
      p.encode(),
      urgent: urgent,
    );
  }

  /// Whether [f] went from one side to the other already.
  bool crossed(Frame f) => _crossed.containsKey(_keyOf(f));

  /// A DM or receipt from LoRa for somebody else, as between phones: they may
  /// be on the internet.
  void Function(Frame inner)? onForOthers;

  static const _maxCrossed = 512;
  static const _maxPeople = 16;

  bool _enabled = true;

  /// Settings: "Help nearby phones reach LoRa".
  bool get enabled => _enabled;
  set enabled(bool v) {
    _enabled = v;
    if (!v) {
      _forget();
      couriers.clear();
    }
  }

  void _forget() {
    for (final w in _waiting.values) {
      w.finish(sent: false);
    }
    _waiting.clear();
    _guests.clear();
    _unwelcomed.clear();
    _missedWelcome.clear();
    _welcomeTimer?.cancel();
  }

  /// Frames that crossed, either way: none ever goes back.
  final _crossed = <String, DateTime>{};
  final Map<String, _Waiting> _waiting = {};

  /// Boards' answers we wait for, by msg_id.
  final Map<int, Completer<int>> _answers = {};

  final Map<int, DateTime> _guests = {}; // phone id -> last heard

  /// The newest ANNOUNCE of people on LoRa, as it goes to phones: a new guest
  /// would otherwise wait up to 10 minutes for the next one.
  final Map<int, (Frame, DateTime)> _people = {};

  double _tokens = burst.toDouble();
  late DateTime _tokensAt = now();

  bool get _boardUp =>
      board.state == LinkState.connected && board.identified;

  /// How many phones without a board this one is helping.
  int get guests {
    final since = now().subtract(guestFor);
    _guests.removeWhere((_, at) => at.isBefore(since));
    return _guests.length;
  }

  bool isGuest(int phoneId) => guests > 0 && _guests.containsKey(phoneId);

  static String _keyOf(Frame f) => '${f.src}:${f.msgId}:${crc16(f.payload)}';

  bool _cross(String key) {
    if (_crossed.containsKey(key)) return false;
    _crossed[key] = now();
    if (_crossed.length > _maxCrossed) _crossed.remove(_crossed.keys.first);
    return true;
  }

  /// A DM for somebody we help that a courier sends again: their first receipt
  /// was lost, so they must get it once more to answer it.
  bool _onceMore(String key, Frame inner) {
    final at = _crossed[key];
    if (at == null ||
        inner.type != FrameType.dm ||
        !isGuest(inner.dst) ||
        now().difference(at) < againAfter) {
      return false;
    }
    _crossed[key] = now();
    return true;
  }

  // ------------------------------------------------------- phones -> LoRa

  /// A frame passing by on Bluetooth, not for this phone's user.
  /// [direct]: straight from its sender, who is linked to us.
  void onPhoneFrame(Frame f, {required bool direct}) {
    if (!_enabled) return;
    if (f.type == FrameType.dmAck) couriers.onAck(f);
    if (f.flags & FrameFlags.needsLora == 0) return;
    if (f.type == FrameType.dm && direct) couriers.keep(f);
    if (!_boardUp) return;
    if (f.type == FrameType.locList) return; // only boards' owners write those
    _welcome(f.src);
    final p = BridgedPayload.wrap(f, fromBoard: false);
    if (p == null || _waiting.length >= maxWaiting) return;
    final key = _keyOf(f);
    if (!_cross(key)) return;
    final most = switch (f.type) {
      FrameType.dmAck => maxAckWaitMs,
      FrameType.dm => maxDmWaitMs,
      _ => maxWaitMs,
    };
    final least = f.type == FrameType.dmAck ? 0 : minWaitMs;
    unawaited(
      _later(key, least + _rng.nextInt(most - least), f, p.encode()),
    );
  }

  /// A carried frame, once more. Boards have forgotten the last time by now.
  /// Null if there's no room for it now; otherwise whether the board sent it.
  Future<bool>? _again(Frame f) {
    final p = BridgedPayload.wrap(f, fromBoard: false);
    if (p == null) return Future.value(true); // never fits: don't keep trying
    if (!_enabled || !_boardUp || _waiting.length >= maxWaiting) return null;
    final key = _keyOf(f);
    if (_waiting.containsKey(key)) return Future.value(false); // on its way
    _cross(key);
    return _later(key, _rng.nextInt(maxWaitMs), f, p.encode());
  }

  /// Sends [payload] after [ms]. It can be called off until the board has
  /// answered: then nothing is tried again.
  Future<bool> _later(
    String key,
    int ms,
    Frame f,
    Uint8List payload, {
    bool urgent = false,
  }) {
    final w = _waiting[key] = _Waiting(key, f, payload, urgent: urgent);
    _start(w, ms);
    return w.done.future;
  }

  void _start(_Waiting w, int ms) =>
      w.timer = Timer(Duration(milliseconds: ms), () => _try(w));

  Future<void> _try(_Waiting w) async {
    if (!_boardUp) return _retry(w);
    final t = now();
    final passed = max(0, t.difference(_tokensAt).inMilliseconds);
    _tokensAt = t;
    _tokens = min(burst.toDouble(), _tokens + passed / refill.inMilliseconds);
    if (_tokens < 1 && !w.urgent) {
      final missing = (1 - _tokens) * refill.inMilliseconds;
      return _start(w, missing.ceil() + 1);
    }
    _tokens = max(0, _tokens - 1);
    // The board says later whether it went on air; its queue may be full.
    final answer = _answers[w.msgId] = Completer<int>();
    var ok = await board.submit(
      BleSend(
        type: FrameType.bridged,
        dst: broadcastId,
        ttl: loraTtl,
        msgId: w.msgId,
        payload: w.payload,
      ),
    );
    if (ok && !w.over) {
      final status = await answer.future.timeout(
        answerWithin,
        onTimeout: () => _noNews,
      );
      // Also if this was called off meanwhile: it is on air.
      if (status == TxStatus.sent) helped.count(w.frame);
      // No news: rather once than twice. And trying again doesn't help one
      // that is invalid.
      ok =
          status == TxStatus.sent ||
          status == TxStatus.invalid ||
          status == _noNews;
    }
    if (_answers[w.msgId] == answer) _answers.remove(w.msgId);
    if (w.over) return;
    if (!ok) return _retry(w);
    _waiting.remove(w.key);
    w.finish(sent: true);
  }

  void _retry(_Waiting w) {
    if (w.tries++ < maxRetries) return _start(w, refill.inMilliseconds);
    _waiting.remove(w.key);
    _crossed.remove(w.key); // a new copy may cross
    w.finish(sent: false);
  }

  Timer? _welcomeTimer;

  /// New guests waiting for the next welcome, and those who left before it.
  final Set<int> _unwelcomed = {}, _missedWelcome = {};
  DateTime? _welcomedAt;

  void _welcome(int phone) {
    final known = isGuest(phone);
    _guests.remove(phone); // the newest go last
    _guests[phone] = now();
    if (known && !_missedWelcome.remove(phone)) return;
    _unwelcomed.add(phone);
    if (_guests.length > maxGuests) {
      // Those linked to us are really there; the others may be made up.
      final linked = phones.near.map(phoneIdOf).toSet();
      final others = _guests.keys.where((g) => g != phone);
      _guests.remove(
        others.firstWhere(
          (g) => !linked.contains(g),
          orElse: () => others.first,
        ),
      );
      _unwelcomed.removeWhere((p) => !_guests.containsKey(p));
      _missedWelcome.removeWhere((p) => !_guests.containsKey(p));
    }
    if (_welcomeTimer?.isActive ?? false) return;
    final last = _welcomedAt;
    final wait = last == null
        ? Duration.zero
        : welcomeGap - now().difference(last);
    if (wait <= Duration.zero) return _introduce();
    // The clock may have been set back.
    _welcomeTimer = Timer(wait < welcomeGap ? wait : welcomeGap, _introduce);
  }

  /// Tells the phones nearby who is on LoRa.
  void _introduce() {
    _welcomedAt = now();
    _unwelcomed.clear();
    final since = now().subtract(guestFor);
    _people.removeWhere((_, p) => p.$2.isBefore(since));
    for (final (f, _) in _people.values) {
      // A new id: phones that had it before drop the old one.
      phones.pass(_copy(f, msgId: _rng.nextInt(0xFFFFFFFF) + 1));
    }
  }

  static Frame _copy(Frame f, {required int msgId}) => Frame(
    type: f.type,
    ttl: f.ttl,
    src: f.src,
    dst: f.dst,
    msgId: msgId,
    payload: f.payload,
  );

  // ------------------------------------------------------- LoRa -> phones

  /// Everything the board says.
  void onBoardMessage(BleMessage m) {
    if (m is BleTxDone) {
      final a = _answers.remove(m.msgId);
      if (a != null && !a.isCompleted) a.complete(m.status);
      return;
    }
    final (raw, ageS) = switch (m) {
      BleRecv(:final frame) => (frame, 0),
      BlePeer(:final frame, :final ageS) => (frame, ageS),
      _ => (null, 0),
    };
    if (raw == null) return;
    final Frame f;
    try {
      f = Frame.decode(raw);
    } on FrameFormatException {
      return;
    }
    if (m is BleRecv && _enabled) {
      if (_announcer(f) case final who?) couriers.onHeard(who);
    }
    final out = _forPhones(f, live: m is BleRecv);
    if (out == null) return;
    if (f.type == FrameType.announce) {
      _people.remove(f.src);
      _people[f.src] = (out, now().subtract(Duration(seconds: ageS)));
      if (_people.length > _maxPeople) _people.remove(_people.keys.first);
    }
    if (m is BleRecv && _enabled && guests > 0) phones.pass(out);
  }

  /// Who says "I'm here" in [f], if that's what it is.
  static int? _announcer(Frame f) {
    try {
      final inner = f.type == FrameType.bridged
          ? BridgedPayload.decode(f.payload).unwrap(f)
          : f;
      return inner.type == FrameType.announce
          ? userIdFromPublicKey(AnnouncePayload.decode(inner.payload).publicKey)
          : null;
    } on PayloadFormatException {
      return null;
    }
  }

  /// [f] as phones get it, or null if it isn't for them.
  Frame? _forPhones(Frame f, {required bool live}) {
    if (f.type == FrameType.bridged) {
      final BridgedPayload p;
      try {
        p = BridgedPayload.decode(f.payload);
      } on PayloadFormatException {
        return null;
      }
      if (p.fromBoard) return null; // that kind only travels between phones
      final inner = p.unwrap(f);
      if (live) doors.heard(inner.src, board: f.src, ttlLeft: f.ttl);
      final key = _keyOf(inner);
      _waiting.remove(key)?.finish(sent: true); // another bridge was first
      if (inner.type == FrameType.dmAck) couriers.onAck(inner);
      if (PhoneMeshLink.isFor(userId, inner)) return null;
      final first = _cross(key);
      if (first && inner.dst != broadcastId) onForOthers?.call(inner);
      if (!first && !_onceMore(key, inner)) return null;
      final out = Frame(
        type: inner.type,
        ttl: _ttl,
        src: inner.src,
        dst: inner.dst,
        msgId: inner.msgId,
        payload: inner.payload,
      );
      // Someone we help, who may just have walked off.
      if (_enabled &&
          first &&
          inner.type == FrameType.dm &&
          isGuest(inner.dst)) {
        couriers.keep(out);
      }
      return out;
    }
    if (f.dst != broadcastId) return null; // for this board's owner
    final p = BridgedPayload.wrap(f, fromBoard: true);
    if (p == null) return null;
    // The board's own id, so two bridges make the same frame.
    return Frame(
      type: FrameType.bridged,
      ttl: _ttl,
      src: f.src,
      dst: broadcastId,
      msgId: f.msgId,
      payload: p.encode(),
    );
  }

  void dispose() {
    _forget();
    couriers.dispose();
    phones
      ..onPassing = null
      ..onPassedOn = null
      ..removeListener(_onPhones);
    toGuests.dispose();
  }
}

/// A frame about to go out, until the board has answered.
class _Waiting {
  _Waiting(this.key, this.frame, this.payload, {this.urgent = false});
  final String key;
  final Frame frame;
  int get msgId => frame.msgId;
  final Uint8List payload;

  /// Doesn't wait for its turn.
  final bool urgent;
  final done = Completer<bool>();
  Timer? timer;
  int tries = 0;

  bool get over => done.isCompleted;
  void finish({required bool sent}) {
    timer?.cancel();
    if (!over) done.complete(sent);
  }
}

/// This phone's own messages for people who have no board: sealed as between
/// phones, sent by its board in an envelope (PROTOCOL.md §7.7).
class GuestLink extends NodeLink {
  GuestLink(this._board, int phoneId, {required this.doors, super.now})
    : _info = BleNodeInfo(
        nodeId: phoneId,
        protoVer: protocolVersion,
        defaultTtl: 0,
        queueDepth: 0,
        batteryMv: 0,
        fwVersion: 'guest',
      );
  final NodeLink _board;
  final Doors doors;
  final BleNodeInfo _info;

  @override
  LinkState get state => _board.state;
  @override
  BleNodeInfo? get nodeInfo => _info;
  @override
  bool get isDemo => false;

  @override
  Future<bool> submit(BleMessage message) async {
    if (message is! BleSend) return false;
    final p = BridgedPayload.wrap(
      Frame(
        type: message.type,
        ttl: 0,
        src: _info.nodeId,
        dst: message.dst,
        msgId: message.msgId,
        payload: message.payload,
      ),
      fromBoard: false,
    );
    if (p == null) return false;
    // The way they came, and no further; or to everyone.
    final door = message.dst == broadcastId
        ? null
        : doors.to(message.dst, msgId: message.msgId);
    return _board.submit(
      BleSend(
        type: FrameType.bridged,
        dst: door?.board ?? broadcastId,
        ttl: door?.hops ?? message.ttl,
        msgId: message.msgId,
        payload: p.encode(),
      ),
    );
  }

  @override
  Future<void> send(BleMessage message) => submit(message);
  @override
  Future<void> writeBytes(Uint8List bytes) async {}
  @override
  Future<void> startScan() async {}
  @override
  Future<void> stopScan() async {}
  @override
  Future<void> connect(DiscoveredBoard board) async {}
  @override
  Future<void> disconnect() async {}
}

/// The board of the bridge that somebody without a board was heard through:
/// answers go there and not to everyone (PROTOCOL.md §8.5). People walk about,
/// so a door is soon forgotten.
class Doors {
  Doors({required this.now});
  final DateTime Function() now;

  static const openFor = Duration(minutes: 30);

  /// A message goes this often through the same door before it is given up.
  static const tries = 2;
  static const _max = 64;

  final Map<int, _Door> _doors = {}; // by phone ID

  void heard(int phone, {required int board, required int ttlLeft}) {
    _doors.remove(phone); // the newest go last
    _doors[phone] = _Door(
      board,
      max(0, MeshBridge.loraTtl - ttlLeft),
      now(),
    );
    if (_doors.length > _max) _doors.remove(_doors.keys.first);
  }

  /// The board of whoever brings messages to [phone], or null.
  int? boardOf(int phone) {
    final d = _doors[phone];
    if (d == null || now().difference(d.at) > openFor) return null;
    return d.board;
  }

  /// Where a DM or receipt for [phone] goes, or null: to everyone.
  ({int board, int hops})? to(int phone, {required int msgId}) {
    final d = _doors[phone];
    if (d == null || boardOf(phone) == null) return null;
    // Each message counts by itself: several can wait for a receipt.
    final used = d.used[msgId] = (d.used[msgId] ?? 0) + 1;
    if (used > tries) {
      _doors.remove(phone);
      return null;
    }
    if (d.used.length > 32) d.used.remove(d.used.keys.first);
    return (board: d.board, hops: d.hops);
  }
}

class _Door {
  _Door(this.board, this.hops, this.at);
  final int board;
  final int hops;
  final DateTime at;

  /// Tries by msg_id.
  final Map<int, int> used = {};
}
