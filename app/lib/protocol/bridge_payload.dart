import 'dart:typed_data';

import 'crc16.dart';
import 'frame.dart';
import 'payloads.dart';

/// Bytes the envelope adds in front of the inner payload.
const int bridgeOverhead = 5;

/// The longest payload that can cross between the networks.
const int maxBridgedPayload = maxPayload - bridgeOverhead; // 182

/// A frame from one network carried over the other (PROTOCOL.md §3.10).
class BridgedPayload {
  const BridgedPayload({
    required this.type,
    required this.src,
    required this.dst,
    required this.fromBoard,
    required this.payload,
  });

  final int type;
  final int src;
  final int dst;

  /// [src] is a board's node ID, not a phone ID.
  final bool fromBoard;
  final Uint8List payload;

  static bool canCarry(int type) => switch (type) {
    FrameType.announce ||
    FrameType.roomMsg ||
    FrameType.dm ||
    FrameType.dmAck ||
    FrameType.locList => true,
    _ => false,
  };

  /// Null if [inner] is of a kind that doesn't cross, or too long.
  static BridgedPayload? wrap(Frame inner, {required bool fromBoard}) =>
      canCarry(inner.type) && inner.payload.length <= maxBridgedPayload
      ? BridgedPayload(
          type: inner.type,
          src: inner.src,
          dst: inner.dst,
          fromBoard: fromBoard,
          payload: inner.payload,
        )
      : null;

  static BridgedPayload decode(Uint8List b) {
    if (b.length < bridgeOverhead) {
      throw PayloadFormatException('envelope length ${b.length}');
    }
    final type = b[0] & 0x0F;
    if (b[0] & 0x70 != 0 || !canCarry(type)) {
      throw PayloadFormatException('envelope for ${b[0]}');
    }
    return BridgedPayload(
      type: type,
      src: readU16(b, 1),
      dst: readU16(b, 3),
      fromBoard: b[0] & 0x80 != 0,
      payload: Uint8List.fromList(b.sublist(bridgeOverhead)),
    );
  }

  Uint8List encode() {
    if (!canCarry(type) || payload.length > maxBridgedPayload) {
      throw PayloadFormatException('type $type, ${payload.length} bytes');
    }
    final out = BytesBuilder(copy: false)
      ..addByte((fromBoard ? 0x80 : 0) | type);
    writeU16(out, src);
    writeU16(out, dst);
    out.add(payload);
    return out.toBytes();
  }

  /// The frame as it was on its own network, with [outer]'s msg_id. The TTL is
  /// the outer one: it isn't part of what the encryption covers.
  Frame unwrap(Frame outer) => Frame(
    type: type,
    ttl: outer.ttl,
    src: src,
    dst: dst,
    msgId: outer.msgId,
    payload: payload,
  );
}
