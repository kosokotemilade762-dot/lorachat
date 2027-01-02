import 'dart:typed_data';

import 'crc16.dart';

/// LoRa frame codec. Spec: protocol/PROTOCOL.md §2.
const int protocolVersion = 1;
const int frameOverhead = 13;
const int maxFrame = 200;
const int maxPayload = maxFrame - frameOverhead; // 187
const int maxTtl = 7;

/// Boards relay at most this many hops whatever a frame asks (DECISIONS #72).
const int ttlCap = 4;
const int broadcastId = 0xFFFF;

/// Stored for a person whose board we never heard (Bluetooth mode only).
const int noBoardId = -1;

abstract final class FrameType {
  static const int announce = 1;
  static const int roomMsg = 2;
  static const int dm = 3;
  static const int dmAck = 4;
  static const int ping = 5;
  // Images (PROTOCOL.md §3.8); see image_payloads.dart.
  static const int imgOffer = 6;
  static const int imgChunk = 7;
  static const int imgReq = 8;
  // Room delivery receipt (PROTOCOL.md §3.9).
  static const int roomAck = 9;
  // Between the two networks (PROTOCOL.md §3.10, §3.11). Boards don't know
  // these; they pass them on like any other frame.
  static const int bridged = 10;
  static const int locList = 11;
}

/// Names match the `error` strings in protocol/vectors.json.
enum FrameError {
  tooShort,
  tooLong,
  lengthMismatch,
  badCrc,
  badVersion,
  badTtl,
}

extension FrameErrorCode on FrameError {
  String get code => switch (this) {
    FrameError.tooShort => 'TOO_SHORT',
    FrameError.tooLong => 'TOO_LONG',
    FrameError.lengthMismatch => 'LENGTH_MISMATCH',
    FrameError.badCrc => 'BAD_CRC',
    FrameError.badVersion => 'BAD_VERSION',
    FrameError.badTtl => 'BAD_TTL',
  };
}

class FrameFormatException implements Exception {
  const FrameFormatException(this.error);
  final FrameError error;
  @override
  String toString() => 'FrameFormatException(${error.code})';
}

/// Bits of `flags`. Outside the encryption, and relays keep them.
abstract final class FrameFlags {
  /// Between phones: the sender has no working board, so a phone that has one
  /// should send this on over LoRa (PROTOCOL.md §7.7).
  static const int needsLora = 1;
}

class Frame {
  Frame({
    required this.type,
    required this.ttl,
    this.flags = 0,
    required this.src,
    required this.dst,
    required this.msgId,
    required this.payload,
  });

  final int type; // 0-15; not validated on decode (unknown types are relayed)
  final int ttl; // 0-7
  final int flags; // see FrameFlags; preserved
  final int src;
  final int dst;
  final int msgId;
  final Uint8List payload;

  /// Decodes frame bytes (RSSI byte already stripped). Throws [FrameFormatException].
  static Frame decode(Uint8List b) {
    final n = b.length;
    if (n < frameOverhead) {
      throw const FrameFormatException(FrameError.tooShort);
    }
    if (n > maxFrame) throw const FrameFormatException(FrameError.tooLong);
    final len = b[10];
    if (frameOverhead + len != n) {
      throw const FrameFormatException(FrameError.lengthMismatch);
    }
    if (crc16(Uint8List.sublistView(b, 0, n - 2)) != readU16(b, n - 2)) {
      throw const FrameFormatException(FrameError.badCrc);
    }
    if (b[0] >> 4 != protocolVersion) {
      throw const FrameFormatException(FrameError.badVersion);
    }
    if (b[1] >> 4 > maxTtl) throw const FrameFormatException(FrameError.badTtl);
    return Frame(
      type: b[0] & 0x0F,
      ttl: b[1] >> 4,
      flags: b[1] & 0x0F,
      src: readU16(b, 2),
      dst: readU16(b, 4),
      msgId: readU32(b, 6),
      payload: Uint8List.fromList(b.sublist(11, 11 + len)),
    );
  }

  /// Throws [ArgumentError] if a field is out of range.
  Uint8List encode() {
    _check(type, 0, 15, 'type');
    _check(ttl, 0, maxTtl, 'ttl');
    _check(flags, 0, 15, 'flags');
    _check(src, 0, 0xFFFF, 'src');
    _check(dst, 0, 0xFFFF, 'dst');
    _check(msgId, 0, 0xFFFFFFFF, 'msgId');
    _check(payload.length, 0, maxPayload, 'payload length');
    final out = BytesBuilder(copy: false)
      ..addByte((protocolVersion << 4) | type)
      ..addByte((ttl << 4) | flags);
    writeU16(out, src);
    writeU16(out, dst);
    writeU32(out, msgId);
    out
      ..addByte(payload.length)
      ..add(payload);
    final body = out.toBytes();
    final crc = crc16(body);
    return Uint8List.fromList([...body, crc >> 8, crc & 0xFF]);
  }

  /// Associated data for payload encryption (PROTOCOL.md §3.7): byte 0 + bytes 2-10.
  Uint8List associatedData() {
    final e = encode();
    return Uint8List.fromList([e[0], ...e.sublist(2, 11)]);
  }
}

void _check(int v, int min, int max, String name) {
  if (v < min || v > max) {
    throw ArgumentError.value(v, name, 'must be $min..$max');
  }
}
