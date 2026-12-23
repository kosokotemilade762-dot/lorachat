// Edge cases beyond the shared vectors.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';

void main() {
  Frame frame({int ttl = 3, int type = 2, int len = 0}) => Frame(
    type: type,
    ttl: ttl,
    src: 1,
    dst: broadcastId,
    msgId: 0xFFFFFFFF,
    payload: Uint8List(len),
  );

  test('encode refuses out-of-range fields', () {
    expect(() => frame(ttl: 8).encode(), throwsArgumentError);
    expect(() => frame(type: 16).encode(), throwsArgumentError);
    expect(() => frame(len: 188).encode(), throwsArgumentError);
    expect(frame(len: 187).encode().length, 200);
  });

  test('relay: decrement ttl keeps the frame valid', () {
    final f = Frame.decode(frame().encode());
    final relayed = Frame(
      type: f.type,
      ttl: f.ttl - 1,
      flags: f.flags,
      src: f.src,
      dst: f.dst,
      msgId: f.msgId,
      payload: f.payload,
    );
    final g = Frame.decode(relayed.encode());
    expect(g.ttl, 2);
    expect(g.msgId, 0xFFFFFFFF);
  });

  test('associated data ignores ttl (relays must not break the MAC)', () {
    final a = frame(ttl: 3).associatedData();
    final b = frame(ttl: 0).associatedData();
    expect(a, b);
    expect(a.length, 10);
  });

  test('ble encode refuses out-of-range fields', () {
    expect(() => const BleSetTtl(0).encode(), throwsArgumentError);
    expect(
      () => const BleNodeInfo(
        nodeId: 1,
        protoVer: 1,
        defaultTtl: 3,
        queueDepth: 0,
        batteryMv: 0,
        fwVersion: 'é',
      ).encode(),
      throwsArgumentError,
    );
  });

  test('text limit is 140 UTF-8 bytes, not characters', () {
    // 47 three-byte characters = 141 bytes.
    expect(
      () => InnerPlaintext(sender: 1, sentAt: 0, text: '€' * 47).encode(),
      throwsA(isA<PayloadFormatException>()),
    );
    expect(
      InnerPlaintext(sender: 1, sentAt: 0, text: '€' * 46).encode().length,
      8 + 138,
    );
  });

  test('worst-case room message fits in one LoRa frame', () {
    final inner = InnerPlaintext(
      sender: 1,
      sentAt: 0,
      text: 'x' * maxTextBytes,
    ).encode();
    final payload = RoomMsgPayload(
      roomTag: 1,
      nonce: Uint8List(nonceLength),
      ciphertext: Uint8List(inner.length + macTagLength),
    ).encode();
    expect(
      frame(len: payload.length).encode().length,
      lessThanOrEqualTo(maxFrame),
    );
  });

  test('worst-case reply still fits in one LoRa frame', () {
    final inner = InnerPlaintext(
      sender: 1,
      sentAt: 0,
      text: 'x' * maxTextBytes,
      replyTo: 0xFFFFFFFF,
    ).encode();
    expect(inner.length, 153);
    // DM is the bigger payload: to_user (4) + nonce + ciphertext + tag.
    final dm = DmPayload(
      toUser: 1,
      nonce: Uint8List(nonceLength),
      ciphertext: Uint8List(inner.length + macTagLength),
    ).encode();
    expect(dm.length, lessThanOrEqualTo(187));
  });
}
