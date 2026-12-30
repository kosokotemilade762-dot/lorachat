// What a phone does with junk while swapping missed messages
// (docs/design/missed-messages.md part C, PROTOCOL.md §7.8).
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
        for (var i = 0; i < 3; i++)
          KeptFrame(
            room: _room,
            msgId: i,
            heardAt: clock.now(),
            fromBoard: false,
            frame: Uint8List(20),
          ),
      ],
      send: (_, m) async {
        sent.add(m);
        return true;
      },
      onItem: (i, _, _) async {
        opened++;
        return null;
      },
      nonce: Uint8List.new,
    );
    x.onLinked(_them);
    fake.elapse(const Duration(seconds: 5));
  }
  late final HistoryExchange x;
  final key = Uint8List(32);
  final sent = <PhoneMessage>[];
  int opened = 0;

  /// Their side of the group, which only a member can say.
  void prove(FakeAsync fake) {
    final nonce = Uint8List.fromList(List.filled(8, 7));
    MeshCrypto.groupCode(key, sender: _them, receiver: _me, nonce: nonce).then(
      (code) => x.onMessage(_them, HistRooms(nonce, [code])),
    );
    fake.elapse(const Duration(seconds: 1));
  }

  HistHave get have => HistHave(
    room: sent.whereType<HistRooms>().first.codes.single,
    oldestS: 0,
    ids: const [],
  );
}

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
