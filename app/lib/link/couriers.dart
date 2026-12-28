import 'dart:async';
import 'dart:typed_data';

import '../protocol/crc16.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';
import '../protocol/phone_message.dart';
import 'phone_mesh_link.dart';

/// A sealed DM (or its receipt) this phone carries for somebody else.
class CarriedFrame {
  CarriedFrame(this.frame, this.since);
  final Frame frame;
  final DateTime since;

  /// Phones that were given it, by user id.
  final Set<int> gaveTo = {};

  /// Handed to our own board this often, last at [boardAt].
  int boardTries = 0;
  DateTime? boardAt;

  /// And this often because its recipient was heard over LoRa.
  int heardTries = 0;

  String get key => Couriers.keyOf(frame);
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

  /// Hands a frame to one linked phone.
  final void Function(int userId, Frame f) give;

  /// Puts a frame on LoRa; false if that can't be done now.
  final bool Function(Frame f) toBoard;

  /// Saving, set at start-up.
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

  /// A copy starts its way over Bluetooth from here.
  static const _ttl = PhoneMeshLink.phoneTtl;

  final Map<String, CarriedFrame> _carried = {};
  Timer? _timer;

  int get length => _carried.length;

  static String keyOf(Frame f) => '${f.src}:${f.msgId}:${crc16(f.payload)}';

  /// What was saved before a restart.
  void restore(Iterable<(Uint8List, DateTime)> saved) {
    for (final (raw, at) in saved) {
      try {
        final c = CarriedFrame(Frame.decode(raw), at);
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
              c.frame.src == sender,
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
        // Not back to its sender, and not while it may still arrive by itself.
        if (phoneIdOf(user) == c.frame.src ||
            t.difference(c.since) < waitFor ||
            !c.gaveTo.add(user)) {
          continue;
        }
        give(user, c.frame);
        given++;
        // A receipt has done its job once the sender has it.
        if (c.frame.type == FrameType.dmAck && PhoneMeshLink.isFor(user, c.frame)) {
          _drop(c.key);
        }
      }
    }
    for (final c in _carried.values) {
      final last = c.boardAt ?? c.since;
      final gap = c.boardAt == null ? waitFor : boardEvery;
      if (c.boardTries >= maxBoardTries || t.difference(last) < gap) continue;
      if (!toBoard(c.frame)) break; // no board, or it is busy
      c
        ..boardTries += 1
        ..boardAt = t;
    }
  }

  /// [user] was just heard over LoRa: a good moment for what we have for them.
  void onHeard(int user) {
    final t = now();
    for (final c in _carried.values) {
      if (c.heardTries >= maxHeardTries ||
          t.difference(c.boardAt ?? c.since) < waitFor ||
          !PhoneMeshLink.isFor(user, c.frame)) {
        continue;
      }
      if (!toBoard(c.frame)) return;
      c
        ..heardTries += 1
        ..boardAt = t;
    }
  }

  void dispose() => _timer?.cancel();
}
