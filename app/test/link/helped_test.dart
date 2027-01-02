import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/helped.dart';
import 'package:lorachat/protocol/frame.dart';

Frame _frame(int msgId, {int type = FrameType.dm, int src = 7}) => Frame(
  type: type,
  ttl: 3,
  src: src,
  dst: 9,
  msgId: msgId,
  payload: Uint8List(4),
);

void main() {
  test('each message once, and only messages', () {
    final h = Helped(now: () => DateTime(2027, 1, 2, 20));
    h
      ..count(_frame(1))
      ..count(_frame(1))
      ..count(_frame(1, src: 8))
      ..count(_frame(2, type: FrameType.roomMsg))
      ..count(_frame(3, type: FrameType.dmAck))
      ..count(_frame(4, type: FrameType.announce));
    expect(h.today, 3);
  });

  test('starts over at midnight, and survives a restart', () {
    var now = DateTime(2027, 1, 2, 23, 59);
    String? saved;
    final h = Helped(now: () => now)
      ..onChanged = ((s) => saved = s)
      ..count(_frame(1))
      ..count(_frame(2));
    final again = Helped(now: () => now)..restore(saved);
    expect(again.today, 2);
    now = DateTime(2027, 1, 3);
    expect(h.today, 0);
    expect(again.today, 0);
    h.count(_frame(3));
    expect(h.today, 1);
    // Nothing but the day and the number.
    expect(saved, '2027-1-3:1');
  });

  test('a broken setting counts as none', () {
    for (final s in [null, '', 'x', '2027-1-2:x', '2027-1-2:-4']) {
      final h = Helped(now: () => DateTime(2027, 1, 2))..restore(s);
      expect(h.today, 0, reason: '$s');
    }
  });
}
