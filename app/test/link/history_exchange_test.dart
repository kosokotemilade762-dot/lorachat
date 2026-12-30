// What a phone does with junk while swapping missed messages
// (docs/design/missed-messages.md part C, PROTOCOL.md §7.8).
import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/link/history_exchange.dart';
import 'package:lorachat/protocol/phone_message.dart';

const _me = 1, _them = 2, _room = 'room:#crew';

/// One phone; the test plays the other end of the link.
class _Side {
  _Side(FakeAsync fake) {
    final clock = fake.getClock(DateTime(2026, 12, 30, 20));
    x = HistoryExchange(
      userId: _me,
      now: clock.now,
      rooms: () => {_room: key},
      recent: (_) => [
        for (var i = 0; i < count; i++)
          KeptFrame(
            room: _room,
            msgId: i,
            heardAt: heardAt ?? clock.now(),
            fromBoard: false,
            frame: Uint8List(gone.contains(i) ? 0 : 20),
          ),
      ],
      send: (user, m, {skip}) async {
        if (m is HistRooms) said[user] = m;
        await idle;
        if (failing || (skip?.call() ?? false)) return false;
        sent.add(m);
        return true;
      },
      onItem: (i, _, _) async {
        opened++;
        return incoming;
      },
      nonce: (n) => Uint8List(n)..[0] = ++nonces,
    );
    link(fake);
  }
  late final HistoryExchange x;
  final key = Uint8List(32);
  final sent = <PhoneMessage>[];
  final said = <int, HistRooms>{}; // the last one, by user
  int nonces = 0;

  /// A new link. They say their nonce, so we say our groups.
  void link(FakeAsync fake) {
    x.onLinked(_them);
    fake.elapse(const Duration(seconds: 5));
    x.onMessage(_them, HistRooms(_theirs(7), const []));
    fake.elapse(const Duration(seconds: 1));
  }
  HistRooms? proof;
  int opened = 0, count = 3;
  DateTime? heardAt;
  final gone = <int>{}; // deleted here
  bool failing = false;
  Future<void>? idle;
  KeptFrame? incoming;

  /// Their side of the group, which only a member can say.
  void prove(FakeAsync fake, {int from = _them, int turn = 7}) {
    MeshCrypto.groupCode(
      key,
      sender: from,
      receiver: _me,
      senderNonce: _theirs(turn),
      receiverNonce: said[from]!.nonce,
    ).then((code) {
      proof = HistRooms(_theirs(turn), [code]);
      x.onMessage(from, proof!);
    });
    fake.elapse(const Duration(seconds: 1));
  }

  HistHave get have => HistHave(
    room: said[_them]!.codes.single,
    oldestS: 0,
    ids: const [],
  );
}

Uint8List _theirs(int turn) => Uint8List.fromList(List.filled(8, turn));

final _item = HistItem(fromBoard: false, ageS: 0, frame: Uint8List(20));

void main() {
  test('nothing is opened before we asked, and an hour has a limit', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      s.x.onMessage(_them, _item);
      fake.elapse(const Duration(seconds: 1));
      expect(s.opened, 0);
      s.prove(fake);
      for (var i = 0; i < 500; i++) {
        s.x.onMessage(_them, _item);
        fake.elapse(const Duration(milliseconds: 10));
      }
      expect(s.opened, HistHave.maxIds);
      fake.elapse(const Duration(hours: 1));
      s.x.onMessage(_them, _item);
      fake.elapse(const Duration(seconds: 1));
      expect(s.opened, HistHave.maxIds + 1);
      s.x.dispose();
    });
  });

  test('asking again and again brings the messages once', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      s.x.onMessage(_them, s.have); // before they proved anything
      fake.elapse(const Duration(seconds: 1));
      expect(s.sent.whereType<HistItem>(), isEmpty);
      s.prove(fake);
      for (var i = 0; i < 20; i++) {
        s.x.onMessage(_them, s.have);
        s.prove(fake);
      }
      expect(s.sent.whereType<HistItem>(), hasLength(3));
      expect(s.sent.whereType<HistHave>(), hasLength(1));
      s.x.dispose();
    });
  });

  test('they left and came back on the same link: they get it again', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      s.prove(fake);
      s.x.onMessage(_them, s.have);
      fake.elapse(const Duration(seconds: 1));
      expect(s.sent.whereType<HistItem>(), hasLength(3));
      s.count = 5;
      s.prove(fake, turn: 8); // after joining, with a new nonce
      expect(s.sent.whereType<HistHave>(), hasLength(2));
      s.x.onMessage(_them, s.have);
      fake.elapse(const Duration(seconds: 1));
      expect(s.sent.whereType<HistItem>(), hasLength(3 + 5));
      s.x.dispose();
    });
  });

  test('and what they had before they left is not taken for what they have', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      s.prove(fake);
      s.x.onMessage(
        _them,
        HistHave(room: s.have.room, oldestS: 0, ids: const [0, 1, 2]),
      );
      fake.elapse(const Duration(seconds: 1));
      expect(s.sent.whereType<HistItem>(), isEmpty);
      s.prove(fake, turn: 8);
      s.x.onMessage(_them, s.have); // nothing left of it
      fake.elapse(const Duration(seconds: 1));
      expect(s.sent.whereType<HistItem>(), hasLength(3));
      s.x.dispose();
    });
  });

  test('deleted while it waited for a free moment: not sent', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      s.prove(fake);
      final busy = Completer<void>();
      s.idle = busy.future;
      s.x.onMessage(_them, s.have);
      fake.elapse(const Duration(seconds: 1));
      s.gone.add(0);
      busy.complete();
      fake.elapse(const Duration(seconds: 1));
      expect(s.sent.whereType<HistItem>(), hasLength(2));
      s.x.dispose();
    });
  });

  test('news reaches them however long ago their list was; also if a try fails', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      final now = fake.getClock(DateTime(2026, 12, 30, 20)).now;
      s.x.onLinked(3);
      fake.elapse(const Duration(seconds: 5));
      s.count = 0;
      s.prove(fake);
      s.prove(fake, from: 3);
      // Their list is full, and goes back 15 minutes.
      s.x.onMessage(
        _them,
        HistHave(room: s.have.room, oldestS: 900, ids: const []),
      );
      final heard = s.heardAt = now().subtract(const Duration(minutes: 5));
      fake.elapse(const Duration(minutes: 20));
      s
        ..count = 1
        ..failing = true
        ..incoming = KeptFrame(
          room: _room,
          msgId: 0,
          heardAt: heard,
          fromBoard: false,
          frame: Uint8List(20),
        );
      s.x.onMessage(3, _item);
      fake.elapse(const Duration(seconds: 30));
      expect(s.sent.whereType<HistItem>(), isEmpty);
      s.failing = false;
      fake.elapse(const Duration(minutes: 2));
      expect(s.sent.whereType<HistItem>(), hasLength(1));
      s.x.dispose();
    });
  });

  test('a proof that was recorded is worth nothing on the next link', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      s.prove(fake);
      expect(s.sent.whereType<HistHave>(), hasLength(1));
      final (recorded, asked) = (s.proof!, s.have);
      s.sent.clear();
      s.link(fake);
      s.x.onMessage(_them, recorded);
      s.x.onMessage(_them, asked);
      s.x.onMessage(_them, s.have);
      fake.elapse(const Duration(minutes: 2));
      expect(s.sent.whereType<HistRooms>(), isNotEmpty);
      expect(s.sent.where((m) => m is! HistRooms), isEmpty);
      s.x.dispose();
    });
  });

  test('says nothing about our groups before they said anything', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      s.x.onLinked(3);
      fake.elapse(const Duration(seconds: 5));
      expect(s.said[3]!.codes, isEmpty);
      s.x.dispose();
    });
  });

  test('a closed link sends and opens nothing more', () {
    fakeAsync((fake) {
      final s = _Side(fake);
      final before = s.sent.length;
      s.x.onClosed(_them);
      s.prove(fake);
      s.x.onMessage(_them, _item);
      fake.elapse(const Duration(minutes: 2));
      expect([s.sent.length, s.opened], [before, 0]);
    });
  });
}
