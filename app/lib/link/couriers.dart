import 'dart:async';
import 'dart:typed_data';

import '../protocol/crc16.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';
import '../protocol/phone_message.dart';
import 'phone_mesh_link.dart';

/// A [CarriedFrame] as it is saved.
typedef SavedCarried = ({
  Uint8List frame,
  DateTime at,
  int boardTries,
  int heardTries,
});

/// A sealed DM (or its receipt) this phone carries for somebody else.
class CarriedFrame {
  CarriedFrame(this.frame, this.since);
  final Frame frame;
  final DateTime since;

  /// Phones that got it, by user id, and those a copy is on its way to.
  final Set<int> gaveTo = {};
  final Set<int> _giving = {};
  bool _onBoard = false; // our board is being asked to send it

  /// Handed to our own board this often, last at [boardAt].
  int boardTries = 0;
  DateTime? boardAt;

  /// And this often because its recipient was heard over LoRa.
  int heardTries = 0;

  String get key => Couriers.keyOf(frame);

  SavedCarried get saved => (
    frame: frame.encode(),
    at: since,
    boardTries: boardTries,
    heardTries: heardTries,
  );
}

/// DMs carried for people who are out of reach of everyone (PROTOCOL.md §7.7,
/// DECISIONS #118). They stay sealed: this phone can't read them.
class Couriers {
  Couriers({
    required this.now,
    required this.near,
    required this.give,
    required this.toBoard,
  });

  final DateTime Function() now;

  /// Whose phones are linked right now (user ids).
  final Set<int> Function() near;

  /// Hands a frame to one linked phone; false if it didn't get there.
  final Future<bool> Function(int userId, Frame f) give;

  /// Has our board send a frame. Null if it can't now; false if it failed.
  final Future<bool>? Function(Frame f) toBoard;

  /// Saving, set at start-up. [onKept] again when its tries change.
  void Function(CarriedFrame c)? onKept;
  void Function(String key)? onDropped;

  static const keepFor = Duration(hours: 24);
  static const maxFrames = 50, maxPerSender = 10;

  /// Before this, it's still on its normal way.
  static const waitFor = Duration(seconds: 60);
  static const boardEvery = Duration(minutes: 10);
  static const maxBoardTries = 3, maxHeardTries = 5;

  /// At most this many to one phone at a time: it passes them all on.
  static const _perVisit = 10;
  static const _checkEvery = Duration(seconds: 30);

  /// A copy starts its way over Bluetooth from here. The full TTL would mean
  /// "straight from its sender".
  static const _ttl = PhoneMeshLink.phoneTtl - 1;

  final Map<String, CarriedFrame> _carried = {};
  Timer? _timer;

  int get length => _carried.length;

  static String keyOf(Frame f) => '${f.src}:${f.msgId}:${crc16(f.payload)}';

  /// What was saved before a restart.
  void restore(Iterable<SavedCarried> saved) {
    for (final s in saved) {
      try {
        final c = CarriedFrame(Frame.decode(s.frame), s.at)
          ..boardTries = s.boardTries
          ..heardTries = s.heardTries;
        // When the last try was isn't saved: it may have been just now.
        if (c.boardTries + c.heardTries > 0) c.boardAt = now();
        _carried[c.key] = c;
      } on FrameFormatException {
        // Unreadable: it isn't kept, and goes with the next clean-up.
      }
    }
    _start();
  }

  void _start() {
    if (_carried.isEmpty) return;
    _timer ??= Timer.periodic(_checkEvery, (_) => check());
  }

  void _drop(String key) {
    if (_carried.remove(key) != null) onDropped?.call(key);
  }

  void clear() => _carried.keys.toList().forEach(_drop);

  /// Keeps [f], a DM or DM_ACK.
  void keep(Frame f) {
    // The same copy again doesn't make its day longer.
    if (_carried.containsKey(keyOf(f))) return;
    // A retry replaces the one before it.
    for (final c in _carried.values.toList()) {
      if (c.frame.type == f.type &&
          c.frame.src == f.src &&
          c.frame.msgId == f.msgId) {
        _drop(c.key);
      }
    }
    final theirs = _carried.values.where((c) => c.frame.src == f.src).toList();
    if (theirs.length >= maxPerSender) _drop(theirs.first.key);
    if (_carried.length >= maxFrames) _drop(_carried.keys.first);
    final fresh = Frame(
      type: f.type,
      flags: f.flags,
      ttl: _ttl,
      src: f.src,
      dst: f.dst,
      msgId: f.msgId,
      payload: f.payload,
    );
    final c = CarriedFrame(fresh, now());
    _carried[c.key] = c;
    onKept?.call(c);
    _start();
  }

  /// A receipt that passed by: its DM arrived, so nobody has to carry that any
  /// more. If we did, the sender may not hear of it, so we carry the receipt.
  /// We can't check whether it's real (only the two of them have the key), just
  /// whether it comes from where the DM went.
  void onAck(Frame f) {
    final DmAckPayload a;
    try {
      a = DmAckPayload.decode(f.payload);
    } on PayloadFormatException {
      return;
    }
    final sender = phoneIdOf(a.toUser);
    final done = _carried.values
        .where(
          (c) =>
              c.frame.type == FrameType.dm &&
              c.frame.msgId == a.ackedMsgId &&
              c.frame.src == sender &&
              c.frame.dst == f.src,
        )
        .toList();
    if (done.isEmpty) return;
    for (final c in done) {
      _drop(c.key);
    }
    if (!near().contains(a.toUser)) keep(f);
  }

  /// Hands over what it can. Called when phones link up, and now and then.
  void check() {
    final t = now();
    for (final c in _carried.values.toList()) {
      if (t.difference(c.since) >= keepFor) _drop(c.key);
    }
    if (_carried.isEmpty) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    for (final user in near()) {
      var given = 0;
      for (final c in _carried.values.toList()) {
        if (given >= _perVisit) break;
        // Not back to its sender (two people can share a phone id), and not
        // while it may still arrive by itself.
        final theirs = PhoneMeshLink.isFor(user, c.frame);
        if (!theirs && phoneIdOf(user) == c.frame.src ||
            t.difference(c.since) < waitFor ||
            c.gaveTo.contains(user) ||
            !c._giving.add(user)) {
          continue;
        }
        given++;
        unawaited(_give(user, c, theirs: theirs));
      }
    }
    for (final c in _carried.values) {
      final last = c.boardAt ?? c.since;
      final gap = c.boardAt == null ? waitFor : boardEvery;
      if (c.boardTries >= maxBoardTries || t.difference(last) < gap) continue;
      if (!_send(c, () => c.boardTries++)) break; // no board, or it is busy
    }
  }

  Future<void> _give(int user, CarriedFrame c, {required bool theirs}) async {
    final ok = await give(user, c.frame);
    c._giving.remove(user);
    if (!ok) return; // again at the next check
    c.gaveTo.add(user);
    // A receipt has done its job once the sender has it.
    if (theirs && c.frame.type == FrameType.dmAck) _drop(c.key);
  }

  /// Only a try that our board took counts. False if it can't take any.
  bool _send(CarriedFrame c, void Function() count) {
    if (c._onBoard) return true;
    final sent = toBoard(c.frame);
    if (sent == null) return false;
    c._onBoard = true;
    unawaited(
      sent.then((ok) {
        c._onBoard = false;
        if (!ok) return;
        count();
        c.boardAt = now();
        if (_carried[c.key] == c) onKept?.call(c);
      }),
    );
    return true;
  }

  /// [user] was just heard over LoRa: a good moment for what we have for them.
  void onHeard(int user) {
    final t = now();
    for (final c in _carried.values) {
      if (c.heardTries >= maxHeardTries ||
          t.difference(c.since) >= keepFor ||
          t.difference(c.boardAt ?? c.since) < waitFor ||
          !PhoneMeshLink.isFor(user, c.frame)) {
        continue;
      }
      if (!_send(c, () => c.heardTries++)) return;
    }
  }

  void dispose() => _timer?.cancel();
}
