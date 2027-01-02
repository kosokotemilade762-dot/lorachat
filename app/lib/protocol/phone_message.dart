import 'dart:typed_data';

import 'crc16.dart';
import 'frame.dart';
import 'payloads.dart';

/// Phone <-> phone Bluetooth messages (PROTOCOL.md §7).

/// The 2-byte address a phone uses in frames when it has no board: the first
/// two bytes of its user_id, kept clear of 0 and broadcast (§7.2).
int phoneIdOf(int userId) => (userId ~/ 0x10000).clamp(1, broadcastId - 1);

sealed class PhoneMessage {
  const PhoneMessage();
  Uint8List encode();

  /// Null for anything malformed, or a kind this version doesn't know.
  static PhoneMessage? decode(Uint8List b) {
    if (b.isEmpty) return null;
    switch (b[0]) {
      case PhoneHello.kind when b.length == 6 && b[1] == PhoneHello.version:
        return PhoneHello(readU32(b, 2));
      case PhoneFrame.kind
          when b.length > frameOverhead && b.length <= maxFrame + 1:
        return PhoneFrame(Uint8List.fromList(b.sublist(1)));
      case PhoneBye.kind when b.length == 1:
        return const PhoneBye();
      case HistRooms.kind:
        return HistRooms._decode(b);
      case HistHave.kind:
        return HistHave._decode(b);
      case HistItem.kind:
        return HistItem._decode(b);
      case PhotoGet.kind when b.length == 19:
        return PhotoGet(
          offerMsgId: readU32(b, 1),
          first: readU16(b, 5),
          bits: readU32(b, 7),
          mac: Uint8List.fromList(b.sublist(11)),
        );
      case PhotoPiece.kind
          when b.length > 7 + macTagLength &&
              b.length <= 7 + macTagLength + photoPieceBytes:
        return PhotoPiece(
          offerMsgId: readU32(b, 1),
          index: readU16(b, 5),
          sealed: Uint8List.fromList(b.sublist(7)),
        );
      default:
        return null;
    }
  }
}

/// Who is on this link. Each side sends one before anything else.
class PhoneHello extends PhoneMessage {
  const PhoneHello(this.userId);
  static const kind = 0x01;
  static const version = 1;
  final int userId;

  @override
  Uint8List encode() {
    final out = BytesBuilder()..add(const [kind, version]);
    writeU32(out, userId);
    return out.toBytes();
  }
}

/// One LoRa-format frame (§2), CRC included.
class PhoneFrame extends PhoneMessage {
  const PhoneFrame(this.raw);
  static const kind = 0x02;
  final Uint8List raw;

  @override
  Uint8List encode() => Uint8List.fromList([kind, ...raw]);
}

/// "I'm leaving": only the phone that connected can close a link, so the other
/// one asks it to.
class PhoneBye extends PhoneMessage {
  const PhoneBye();
  static const kind = 0x03;

  @override
  Uint8List encode() => Uint8List.fromList(const [kind]);
}

// ------------------------------ missed group messages (§7.8, DECISIONS #127)

/// The groups this phone is in, in codes only their members can read.
class HistRooms extends PhoneMessage {
  const HistRooms(this.nonce, this.codes);
  static const kind = 0x04;
  static const codeNonceLength = 8;
  static const maxCodes = 20;
  final Uint8List nonce;
  final List<int> codes;

  static HistRooms? _decode(Uint8List b) {
    const start = 1 + codeNonceLength;
    if (b.length < start ||
        (b.length - start) % 4 != 0 ||
        b.length > start + 4 * maxCodes) {
      return null;
    }
    return HistRooms(Uint8List.fromList(b.sublist(1, start)), [
      for (var i = start; i < b.length; i += 4) readU32(b, i),
    ]);
  }

  @override
  Uint8List encode() {
    final out = BytesBuilder()
      ..addByte(kind)
      ..add(nonce);
    codes.take(maxCodes).forEach((c) => writeU32(out, c));
    return out.toBytes();
  }
}

/// What this phone has of one group.
class HistHave extends PhoneMessage {
  const HistHave({required this.room, required this.oldestS, required this.ids});
  static const kind = 0x05;
  static const maxIds = 60;

  /// The group's code, as the other phone sent it.
  final int room;

  /// Age of the oldest one listed; 0 if the list is complete.
  final int oldestS;

  /// Message codes ([messageCode]).
  final List<int> ids;

  static HistHave? _decode(Uint8List b) {
    if (b.length < 7 || (b.length - 7) % 3 != 0 || b.length > 7 + 3 * maxIds) {
      return null;
    }
    final oldest = readU16(b, 5);
    if (oldest > historyFor.inSeconds) return null;
    return HistHave(
      room: readU32(b, 1),
      oldestS: oldest,
      ids: [for (var i = 7; i < b.length; i += 3) readU24(b, i)],
    );
  }

  @override
  Uint8List encode() {
    final out = BytesBuilder()..addByte(kind);
    writeU32(out, room);
    writeU16(out, oldestS);
    ids.take(maxIds).forEach((i) => writeU24(out, i));
    return out.toBytes();
  }
}

/// One group message as it was first heard, still sealed.
class HistItem extends PhoneMessage {
  const HistItem({
    required this.fromBoard,
    required this.ageS,
    required this.frame,
  });
  static const kind = 0x06;

  /// First heard from a board, not from a phone.
  final bool fromBoard;
  final int ageS;
  final Uint8List frame;

  static HistItem? _decode(Uint8List b) {
    if (b.length < 4 + frameOverhead || b.length > 4 + maxFrame || b[1] > 1) {
      return null;
    }
    final age = readU16(b, 2);
    if (age > historyFor.inSeconds) return null;
    return HistItem(
      fromBoard: b[1] == 1,
      ageS: age,
      frame: Uint8List.fromList(b.sublist(4)),
    );
  }

  @override
  Uint8List encode() {
    final out = BytesBuilder()..add([kind, if (fromBoard) 1 else 0]);
    writeU16(out, ageS);
    out.add(frame);
    return out.toBytes();
  }
}

// ----------------------------------------- full photos (§7.9, DECISIONS #128)

/// "Send me these pieces." No [bits]: "I have it all, or don't want it."
class PhotoGet extends PhoneMessage {
  const PhotoGet({
    required this.offerMsgId,
    required this.first,
    required this.bits,
    required this.mac,
  });
  static const kind = 0x07;
  static const maxPieces = 32;
  final int offerMsgId;
  final int first;

  /// The highest bit is piece [first].
  final int bits;
  final Uint8List mac;

  /// The pieces asked for.
  List<int> get wanted => [
    for (var i = 0; i < maxPieces; i++)
      if (bits & (0x80000000 >> i) != 0) first + i,
  ];

  /// What the MAC covers.
  static Uint8List signedPart(int offerMsgId, int first, int bits) {
    final out = BytesBuilder();
    writeU32(out, offerMsgId);
    writeU16(out, first);
    writeU32(out, bits);
    return out.toBytes();
  }

  @override
  Uint8List encode() => Uint8List.fromList([
    kind,
    ...signedPart(offerMsgId, first, bits),
    ...mac,
  ]);
}

class PhotoPiece extends PhoneMessage {
  const PhotoPiece({
    required this.offerMsgId,
    required this.index,
    required this.sealed,
  });
  static const kind = 0x08;
  final int offerMsgId;
  final int index;
  final Uint8List sealed;

  @override
  Uint8List encode() {
    final out = BytesBuilder()..addByte(kind);
    writeU32(out, offerMsgId);
    writeU16(out, index);
    out.add(sealed);
    return out.toBytes();
  }
}

const _first = 0x80;
const _last = 0x40;

/// Cuts messages into pieces that fit one Bluetooth write (§7.4).
class PhoneSplitter {
  int _seq = 0;

  List<Uint8List> split(Uint8List message, int maxChunk) {
    final room = maxChunk - 1;
    if (room < 1) throw ArgumentError.value(maxChunk, 'maxChunk');
    final out = <Uint8List>[];
    for (var at = 0; at < message.length; at += room) {
      final end = (at + room).clamp(0, message.length);
      out.add(
        Uint8List.fromList([
          (at == 0 ? _first : 0) | (end == message.length ? _last : 0) | _seq,
          ...message.sublist(at, end),
        ]),
      );
      _seq = (_seq + 1) & 0x3F;
    }
    return out;
  }
}

/// Puts the pieces back together; a message with a missing piece is dropped.
class PhoneJoiner {
  static const maxMessage = maxFrame + 4; // a HistItem
  BytesBuilder? _parts;
  int _next = 0;

  /// The whole message once its last piece is in.
  Uint8List? add(Uint8List chunk) {
    if (chunk.length < 2) return null;
    final head = chunk[0];
    final seq = head & 0x3F;
    if (head & _first != 0) {
      _parts = BytesBuilder();
    } else if (_parts == null || seq != _next) {
      _parts = null;
      return null;
    }
    _next = (seq + 1) & 0x3F;
    final parts = _parts!..add(chunk.sublist(1));
    if (parts.length > maxMessage) {
      _parts = null;
      return null;
    }
    if (head & _last == 0) return null;
    _parts = null;
    return parts.toBytes();
  }
}
