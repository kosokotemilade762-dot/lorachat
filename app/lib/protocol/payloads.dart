import 'dart:convert';
import 'dart:typed_data';

import 'crc16.dart';

/// Payload layouts, built and parsed by the app only. Spec: protocol/PROTOCOL.md §3.
/// These are byte layouts only — encryption lives elsewhere (Phase 5/6).
const int publicKeyLength = 32;
const int maxNicknameBytes = 16;
const int nonceLength = 12;
const int macTagLength = 16;
const int ackMacLength = 8;
const int maxTextBytes = 140;

class PayloadFormatException implements Exception {
  const PayloadFormatException(this.message);
  final String message;
  @override
  String toString() => 'PayloadFormatException($message)';
}

Never _bad(String why) => throw PayloadFormatException(why);

String _utf8Strict(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    _bad('invalid UTF-8');
  }
}

class AnnouncePayload {
  AnnouncePayload({required this.publicKey, required this.nickname});
  final Uint8List publicKey;
  final String nickname;

  static AnnouncePayload decode(Uint8List b) {
    if (b.length < publicKeyLength + 1 ||
        b.length > publicKeyLength + maxNicknameBytes) {
      _bad('announce length ${b.length}');
    }
    return AnnouncePayload(
      publicKey: Uint8List.fromList(b.sublist(0, publicKeyLength)),
      nickname: _utf8Strict(b.sublist(publicKeyLength)),
    );
  }

  Uint8List encode() {
    final nick = utf8.encode(nickname);
    if (publicKey.length != publicKeyLength) {
      _bad('public key must be 32 bytes');
    }
    if (nick.isEmpty || nick.length > maxNicknameBytes) {
      _bad('nickname must be 1-16 bytes');
    }
    return Uint8List.fromList([...publicKey, ...nick]);
  }
}

class RoomMsgPayload {
  RoomMsgPayload({
    required this.roomTag,
    required this.nonce,
    required this.ciphertext,
  });
  final int roomTag;
  final Uint8List nonce;
  final Uint8List ciphertext; // ciphertext || 16-byte tag

  static RoomMsgPayload decode(Uint8List b) {
    if (b.length < 2 + nonceLength + macTagLength) {
      _bad('room msg length ${b.length}');
    }
    return RoomMsgPayload(
      roomTag: readU16(b, 0),
      nonce: Uint8List.fromList(b.sublist(2, 14)),
      ciphertext: Uint8List.fromList(b.sublist(14)),
    );
  }

  Uint8List encode() {
    if (roomTag < 0 || roomTag > 0xFFFF) _bad('room tag out of range');
    if (nonce.length != nonceLength) _bad('nonce must be 12 bytes');
    if (ciphertext.length < macTagLength) _bad('ciphertext shorter than tag');
    final out = BytesBuilder(copy: false);
    writeU16(out, roomTag);
    out
      ..add(nonce)
      ..add(ciphertext);
    return out.toBytes();
  }
}

class DmPayload {
  DmPayload({
    required this.toUser,
    required this.nonce,
    required this.ciphertext,
  });
  final int toUser;
  final Uint8List nonce;
  final Uint8List ciphertext;

  static DmPayload decode(Uint8List b) {
    if (b.length < 4 + nonceLength + macTagLength) {
      _bad('dm length ${b.length}');
    }
    return DmPayload(
      toUser: readU32(b, 0),
      nonce: Uint8List.fromList(b.sublist(4, 16)),
      ciphertext: Uint8List.fromList(b.sublist(16)),
    );
  }

  Uint8List encode() {
    if (toUser < 0 || toUser > 0xFFFFFFFF) _bad('toUser out of range');
    if (nonce.length != nonceLength) _bad('nonce must be 12 bytes');
    if (ciphertext.length < macTagLength) _bad('ciphertext shorter than tag');
    final out = BytesBuilder(copy: false);
    writeU32(out, toUser);
    out
      ..add(nonce)
      ..add(ciphertext);
    return out.toBytes();
  }
}

class DmAckPayload {
  DmAckPayload({
    required this.toUser,
    required this.ackedMsgId,
    required this.mac,
  });
  final int toUser;
  final int ackedMsgId;
  final Uint8List mac;

  static DmAckPayload decode(Uint8List b) {
    if (b.length != 8 + ackMacLength) _bad('dm ack length ${b.length}');
    return DmAckPayload(
      toUser: readU32(b, 0),
      ackedMsgId: readU32(b, 4),
      mac: Uint8List.fromList(b.sublist(8)),
    );
  }

  Uint8List encode() {
    if (mac.length != ackMacLength) _bad('mac must be 8 bytes');
    final out = BytesBuilder(copy: false);
    writeU32(out, toUser);
    writeU32(out, ackedMsgId);
    out.add(mac);
    return out.toBytes();
  }
}

class PingPayload {
  const PingPayload({this.replyTo});
  final int? replyTo; // null = request

  static PingPayload decode(Uint8List b) {
    if (b.isEmpty) return const PingPayload();
    if (b.length == 4) return PingPayload(replyTo: readU32(b, 0));
    _bad('ping length ${b.length}');
  }

  Uint8List encode() {
    if (replyTo == null) return Uint8List(0);
    final out = BytesBuilder(copy: false);
    writeU32(out, replyTo!);
    return out.toBytes();
  }
}

/// Typed-body markers in the inner plaintext (PROTOCOL.md §3.6.1).
/// 0xF8–0xFF never start valid UTF-8, so plain text can't be mistaken for them.
const int innerKindReply = 0xF8;
const int innerKindReaction = 0xF9;

/// Reactions 1–6 (PROTOCOL.md §3.6.1); 0 removes your reaction.
const int maxReaction = 6;

/// Plaintext inside ROOM_MSG / DM ciphertext (PROTOCOL.md §3.6).
/// Exactly one of: plain text, a reply ([replyTo] + text), or a reaction
/// ([reactsTo] + [reaction], empty text).
class InnerPlaintext {
  InnerPlaintext({
    required this.sender,
    required this.sentAt,
    this.text = '',
    this.replyTo,
  }) : reactsTo = null,
       reaction = null;

  InnerPlaintext.reaction({
    required this.sender,
    required this.sentAt,
    required int this.reactsTo,
    required int this.reaction,
  }) : text = '',
       replyTo = null;

  final int sender; // user_id
  final int sentAt; // unix seconds
  final String text;

  /// msg_id of the quoted message (REPLY).
  final int? replyTo;

  /// msg_id of the message reacted to, and the reaction 0–6 (REACTION).
  final int? reactsTo;
  final int? reaction;

  bool get isReaction => reactsTo != null;

  static InnerPlaintext decode(Uint8List b) {
    if (b.length < 8) _bad('inner length ${b.length}');
    final sender = readU32(b, 0);
    final sentAt = readU32(b, 4);
    final kind = b.length > 8 ? b[8] : 0;
    if (kind == innerKindReaction) {
      if (b.length != 14) _bad('reaction length ${b.length}');
      if (b[13] > maxReaction) _bad('reaction ${b[13]}');
      return InnerPlaintext.reaction(
        sender: sender,
        sentAt: sentAt,
        reactsTo: readU32(b, 9),
        reaction: b[13],
      );
    }
    int? replyTo;
    var textStart = 8;
    if (kind == innerKindReply) {
      if (b.length < 13) _bad('reply length ${b.length}');
      replyTo = readU32(b, 9);
      textStart = 13;
    } else if (kind >= 0xF8) {
      _bad('reserved body kind $kind');
    }
    if (b.length - textStart > maxTextBytes) {
      _bad('text longer than $maxTextBytes bytes');
    }
    return InnerPlaintext(
      sender: sender,
      sentAt: sentAt,
      text: _utf8Strict(b.sublist(textStart)),
      replyTo: replyTo,
    );
  }

  Uint8List encode() {
    final out = BytesBuilder(copy: false);
    writeU32(out, sender);
    writeU32(out, sentAt);
    if (isReaction) {
      if (reaction! < 0 || reaction! > maxReaction) _bad('reaction $reaction');
      out.addByte(innerKindReaction);
      writeU32(out, reactsTo!);
      out.addByte(reaction!);
      return out.toBytes();
    }
    final t = utf8.encode(text);
    if (t.length > maxTextBytes) _bad('text longer than $maxTextBytes bytes');
    if (replyTo != null) {
      out.addByte(innerKindReply);
      writeU32(out, replyTo!);
    }
    out.add(t);
    return out.toBytes();
  }
}
