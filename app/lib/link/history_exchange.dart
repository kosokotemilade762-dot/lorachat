import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../chat/models/kept_frame.dart';
import '../crypto/mesh_crypto.dart';
import '../protocol/phone_message.dart';

/// Missed group messages between linked phones (PROTOCOL.md §7.8): who has
/// what, per link. Contents are up to [onItem].
///
/// Both sides do the same: say in code which groups they are in, answer the
/// groups they share with a list of what they have, and send what is not in
/// the other's list.
class HistoryExchange {
  HistoryExchange({
    required this.userId,
    required this.now,
    required this.rooms,
    required this.recent,
    required this.send,
    required this.onItem,
    required this.nonce,
    Random? random,
  }) : _rng = random ?? Random();

  final int userId;
  final DateTime Function() now;

  /// Our groups and their keys.
  final Map<String, Uint8List> Function() rooms;

  /// What we have of a group, oldest first.
  final List<KeptFrame> Function(String room) recent;

  /// To a linked phone, once nothing else is waiting. False if it didn't
  /// get there.
  final Future<bool> Function(int user, PhoneMessage m) send;

  /// Opens a message for one of these groups. True if it belonged there.
  final Future<bool> Function(HistItem i, int fromUser, Set<String> groups)
  onItem;
  final Uint8List Function(int length) nonce;
  final Random _rng;

  final Map<int, _Visit> _visits = {}; // by user id

  void onLinked(int user) {
    onClosed(user);
    final v = _visits[user] = _Visit();
    // Live messages and introductions go first.
    v.start = Timer(
      Duration(milliseconds: 1000 + _rng.nextInt(2000)),
      () => _inOrder(user, v, () => _sayRooms(user, v)),
    );
  }

  void onClosed(int user) => _visits.remove(user)?.start?.cancel();

  void onMessage(int user, PhoneMessage m) {
    final v = _visits[user];
    if (v == null) return;
    switch (m) {
      case HistRooms():
        _inOrder(user, v, () async {
          v.theirs.add(m);
          if (v.theirs.length > _Visit.maxLists) v.theirs.removeAt(0);
          await _match(user, v);
        });
      case HistHave():
        _inOrder(user, v, () async {
          final room = v.ours[m.room];
          if (room == null) return; // not a code of ours
          v.haves[room] = m;
          _serve(user, v, room);
        });
      case HistItem():
        _inOrder(user, v, () => _take(user, v, m));
      default:
        break;
    }
  }

  /// We joined [room]: the phones around may have its last hours.
  void joined(String room) {
    for (final MapEntry(key: user, value: v) in _visits.entries.toList()) {
      if (v.start?.isActive ?? true) continue; // hasn't said anything yet
      _inOrder(user, v, () async {
        // It may replace one of the same name.
        v.asked.remove(room);
        v.haves.remove(room);
        v.served.remove(room);
        await _sayRooms(user, v);
        await _match(user, v);
      });
    }
  }

  void dispose() => _visits.keys.toList().forEach(onClosed);

  bool _open(int user, _Visit v) => identical(_visits[user], v);

  void _inOrder(int user, _Visit v, Future<void> Function() f) {
    v.work = v.work
        .then((_) => _open(user, v) ? f() : null)
        .catchError((Object e) => debugPrint('HistoryExchange: $e'));
  }

  Future<void> _sayRooms(int user, _Visit v) async {
    final mine = nonce(HistRooms.codeNonceLength);
    final codes = <int>[];
    for (final e in rooms().entries.take(HistRooms.maxCodes)) {
      final code = await MeshCrypto.groupCode(
        e.value,
        sender: userId,
        receiver: user,
        nonce: mine,
      );
      v.ours[code] = e.key;
      codes.add(code);
    }
    if (codes.isEmpty) return;
    unawaited(send(user, HistRooms(mine, codes)));
  }

  /// Answers the groups we share that we haven't answered yet.
  Future<void> _match(int user, _Visit v) async {
    for (final e in rooms().entries) {
      if (v.asked.contains(e.key)) continue;
      for (final list in v.theirs) {
        final code = await MeshCrypto.groupCode(
          e.value,
          sender: user,
          receiver: userId,
          nonce: list.nonce,
        );
        if (!list.codes.contains(code)) continue;
        // Only a member can make that code.
        final have = recent(e.key);
        v.asked.add(e.key);
        final full = have.length >= HistHave.maxIds;
        unawaited(
          send(
            user,
            HistHave(
              room: code,
              oldestS: full ? _age(have.first) : 0,
              ids: [for (final k in have) k.code],
            ),
          ),
        );
        _serve(user, v, e.key);
        break;
      }
    }
  }

  int _age(KeptFrame k) => max(0, now().difference(k.heardAt).inSeconds);

  /// Sends what they miss, once we know they are a member and what they have.
  void _serve(int user, _Visit v, String room) {
    final have = v.haves[room];
    if (have == null || !v.asked.contains(room) || !v.served.add(room)) return;
    final ids = have.ids.toSet();
    final missing = [
      for (final k in recent(room))
        if (k.canPassOn &&
            !ids.contains(k.code) &&
            (have.oldestS == 0 || _age(k) <= have.oldestS))
          k,
    ];
    unawaited(_sendAll(user, v, missing));
  }

  Future<void> _sendAll(int user, _Visit v, List<KeptFrame> missing) async {
    for (final k in missing) {
      if (!_open(user, v) || k.isOld(now())) continue;
      // Deleted meanwhile, or the group was left.
      final still = recent(k.room).any((x) => x.msgId == k.msgId && x.canPassOn);
      if (!still) continue;
      await send(
        user,
        HistItem(fromBoard: k.fromBoard, ageS: _age(k), frame: k.frame),
      );
    }
  }

  Future<void> _take(int user, _Visit v, HistItem i) async {
    // Not before our own list went out, and never more than was asked for.
    if (v.items >= v.asked.length * HistHave.maxIds) return;
    v.items++;
    await onItem(i, user, {...v.asked});
  }
}

/// One link with one person, from HELLO to goodbye.
class _Visit {
  /// Their HIST_ROOMS worth remembering: a second one comes after joining.
  static const maxLists = 4;

  Timer? start;
  Future<void> work = Future.value();

  /// Our codes on this link -> room.
  final Map<int, String> ours = {};
  final List<HistRooms> theirs = [];

  /// Rooms we share, that our list went out for.
  final Set<String> asked = {};
  final Map<String, HistHave> haves = {};
  final Set<String> served = {};
  int items = 0;
}
