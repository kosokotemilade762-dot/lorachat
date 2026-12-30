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
  /// get there, or [skip] said at the last moment that it needn't.
  final Future<bool> Function(int user, PhoneMessage m, {bool Function()? skip})
  send;

  /// Opens a message for one of these groups. Gives it back if it is new here
  /// and may be passed on.
  final Future<KeptFrame?> Function(HistItem i, int fromUser, Set<String> groups)
  onItem;
  final Uint8List Function(int length) nonce;
  final Random _rng;

  /// News from one phone goes on to the others after this, and not more often
  /// than every [newsEvery].
  static const newsAfter = Duration(seconds: 5);
  static const newsEvery = Duration(minutes: 1);

  /// More than this from one phone is dropped: it isn't a phone of ours.
  static const maxLists = 8, maxWaiting = 200;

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

  void onClosed(int user) {
    final v = _visits.remove(user);
    v?.start?.cancel();
    v?.newsTimer?.cancel();
  }

  void onMessage(int user, PhoneMessage m) {
    final v = _visits[user];
    if (v == null) return;
    switch (m) {
      case HistRooms():
        if (++v.lists > 2 * maxLists) return;
        _inOrder(user, v, () async {
          if (!listEquals(v.theirs?.nonce, m.nonce)) {
            // The first one, or they joined a group: they may have been away
            // from it and lost what they had, so all of it starts over.
            if (v.round >= maxLists) return;
            v.round++;
            v.asked.clear();
            v.theirs = m;
            // Now we can make codes for them.
            if (v.mine != null) await _sayRooms(user, v);
          }
          v.theirs = m;
          await _match(user, v);
        });
      case HistHave():
        _inOrder(user, v, () async {
          final room = v.ours[m.room];
          // Not a code of ours, or answered already.
          if (room == null || v.served[room] == v.round) return;
          v.haves[room] = (
            m,
            // It is about the moment they sent it. A second for the rounding.
            m.oldestS == 0
                ? null
                : now().subtract(Duration(seconds: m.oldestS + 1)),
          );
          v.heardIn[room] = v.round;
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
        // They answer with codes for the new nonce.
        v.mine = null;
        await _sayRooms(user, v);
      });
    }
  }

  void dispose() => _visits.keys.toList().forEach(onClosed);

  bool _open(int user, _Visit v) => identical(_visits[user], v);

  void _inOrder(int user, _Visit v, Future<void> Function() f) {
    if (v.waiting >= maxWaiting) return;
    v.waiting++;
    v.work = v.work
        .then((_) => _open(user, v) ? f() : null)
        .whenComplete(() => v.waiting--)
        .catchError((Object e) => debugPrint('HistoryExchange: $e'));
  }

  /// Our nonce for this link, and our groups in code once we have theirs.
  Future<void> _sayRooms(int user, _Visit v) async {
    final groups = rooms();
    if (groups.isEmpty) return;
    final mine = v.mine ??= nonce(HistRooms.codeNonceLength);
    final theirs = v.theirs?.nonce;
    final codes = <int>[];
    if (theirs != null) {
      for (final e in groups.entries.take(HistRooms.maxCodes)) {
        final code = await MeshCrypto.groupCode(
          e.value,
          sender: userId,
          receiver: user,
          senderNonce: mine,
          receiverNonce: theirs,
        );
        v.ours[code] = e.key;
        codes.add(code);
      }
    }
    unawaited(send(user, HistRooms(mine, codes)));
  }

  /// Answers the groups we share that we haven't answered yet.
  Future<void> _match(int user, _Visit v) async {
    final (list, mine) = (v.theirs, v.mine);
    if (list == null || mine == null) return;
    for (final e in rooms().entries) {
      if (v.asked.contains(e.key)) continue;
      final code = await MeshCrypto.groupCode(
        e.value,
        sender: user,
        receiver: userId,
        senderNonce: list.nonce,
        receiverNonce: mine,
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
    }
  }

  int _age(KeptFrame k) => max(0, now().difference(k.heardAt).inSeconds);

  /// Sends what they miss, once we know they are a member and what they have.
  void _serve(int user, _Visit v, String room) {
    final have = v.haves[room];
    // Not by a list from before they joined again.
    if (have == null || v.heardIn[room] != v.round) return;
    if (!v.asked.contains(room) || v.served[room] == v.round) return;
    v.served[room] = v.round;
    unawaited(
      _sendAll(user, v, [
        for (final k in recent(room))
          if (k.canPassOn && _lacks(have, k)) k,
      ]),
    );
  }

  bool _lacks((HistHave, DateTime?) have, KeptFrame k) =>
      !have.$1.ids.contains(k.code) &&
      !(have.$2?.isAfter(k.heardAt) ?? false);

  /// [k] is new here, from [from]'s phone. The others linked right now that
  /// had their turn already get it too (a live message is passed on by itself).
  void _passOn(KeptFrame k, int from) {
    for (final MapEntry(key: user, value: v) in _visits.entries) {
      final have = v.haves[k.room];
      if (user == from || !v.served.containsKey(k.room) || have == null) continue;
      if (!_lacks(have, k)) continue;
      v.news.add(k);
      _newsSoon(user, v);
    }
  }

  void _newsSoon(int user, _Visit v) {
    if (v.newsTimer?.isActive ?? false) return;
    final last = v.newsAt;
    final gap = last == null
        ? Duration.zero
        : newsEvery - now().difference(last);
    v.newsTimer = Timer(gap > newsAfter ? gap : newsAfter, () {
      v.newsAt = now();
      final news = v.news.toList();
      v.news.clear();
      unawaited(_sendAll(user, v, news));
    });
  }

  Future<void> _sendAll(int user, _Visit v, List<KeptFrame> missing) async {
    for (final k in missing) {
      // Too old, deleted meanwhile, or the group was left.
      bool over() =>
          !_open(user, v) ||
          k.isOld(now()) ||
          !recent(k.room).any((x) => x.msgId == k.msgId && x.canPassOn);
      if (over()) continue;
      final sent = await send(
        user,
        HistItem(fromBoard: k.fromBoard, ageS: _age(k), frame: k.frame),
        skip: over,
      );
      if (sent || over()) continue;
      v.news.add(k); // later again, if they are still linked
      _newsSoon(user, v);
    }
  }

  Future<void> _take(int user, _Visit v, HistItem i) async {
    // Not before our own list went out, and an hour's worth at most.
    final since = v.itemsSince ??= now();
    if (now().difference(since) >= const Duration(hours: 1)) {
      v.itemsSince = now();
      v.items = 0;
    }
    if (v.items >= v.asked.length * HistHave.maxIds) return;
    v.items++;
    final k = await onItem(i, user, {...v.asked});
    if (k != null) _passOn(k, user);
  }
}

/// One link with one person, from HELLO to goodbye.
class _Visit {
  Timer? start;
  Future<void> work = Future.value();

  /// Our codes on this link -> room.
  final Map<int, String> ours = {};

  /// Our nonce, once we said it.
  Uint8List? mine;

  /// Their newest HIST_ROOMS, how many came, and how many nonces.
  HistRooms? theirs;
  int lists = 0, round = 0;

  /// Rooms we share, that our list went out for.
  final Set<String> asked = {};

  /// What they have, and from when on it counts (null: all of it).
  final Map<String, (HistHave, DateTime?)> haves = {};

  /// Room -> the round that list came in.
  final Map<String, int> heardIn = {};

  /// Room -> the round it was answered in.
  final Map<String, int> served = {};
  int items = 0;
  DateTime? itemsSince;

  /// Work not done yet.
  int waiting = 0;

  /// Came in from others since, for this phone.
  final List<KeptFrame> news = [];
  Timer? newsTimer;
  DateTime? newsAt;
}
