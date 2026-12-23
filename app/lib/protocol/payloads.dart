import 'dart:convert';
import 'dart:typed_data';

import 'crc16.dart';

part 'ext_payloads.dart';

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

/// PROTOCOL.md §3.9: a room member got the message (`ackedSrc`, `ackedMsgId`).
class RoomAckPayload {
  RoomAckPayload({
    required this.roomTag,
    required this.ackedSrc,
    required this.ackedMsgId,
    required this.mac,
  });
  final int roomTag;
  final int ackedSrc;
  final int ackedMsgId;
  final Uint8List mac;

  static RoomAckPayload decode(Uint8List b) {
    if (b.length != 8 + ackMacLength) _bad('room ack length ${b.length}');
    return RoomAckPayload(
      roomTag: readU16(b, 0),
      ackedSrc: readU16(b, 2),
      ackedMsgId: readU32(b, 4),
      mac: Uint8List.fromList(b.sublist(8)),
    );
  }

  Uint8List encode() {
    if (mac.length != ackMacLength) _bad('mac must be 8 bytes');
    if (roomTag < 0 || roomTag > 0xFFFF) _bad('room tag $roomTag');
    if (ackedSrc < 0 || ackedSrc > 0xFFFF) _bad('acked src $ackedSrc');
    final out = BytesBuilder(copy: false);
    writeU16(out, roomTag);
    writeU16(out, ackedSrc);
    writeU32(out, ackedMsgId);
    out.add(mac);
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

const int innerKindLocation = 0xFA;
const int innerKindSos = 0xFB;
const int innerKindUrgent = 0xFC;
const int innerKindExt = 0xFD;

/// Reactions 1–6 (PROTOCOL.md §3.6.1); 0 removes your reaction.
const int maxReaction = 6;

/// Position limits in 1e-7 degrees, and the SOS "position unknown" marker
/// (PROTOCOL.md §3.6.2).
const int maxLatE7 = 900000000;
const int maxLonE7 = 1800000000;
const int positionUnknownE7 = 0x7FFFFFFF;
const int maxSosNoteBytes = 100;
const int locationBodyLength = 20;
const int sosHeaderLength = 19;

/// LOCATION `mode` byte.
enum LocationMode { pin, live, liveEnd }

/// A LOCATION body (PROTOCOL.md §3.6.2).
class LocationBody {
  const LocationBody({
    required this.latE7,
    required this.lonE7,
    this.accuracy = 0,
    this.mode = LocationMode.pin,
    this.minutesLeft = 0,
  });
  final int latE7;
  final int lonE7;

  /// Metres, 1–254; 255 = 255 m or worse; 0 = unknown.
  final int accuracy;
  final LocationMode mode;

  /// LIVE: minutes until the share ends (1–254), or [untilStoppedMinutes].
  /// Otherwise 0.
  final int minutesLeft;

  /// `minutes_left` = 255: the share runs until the sender stops it
  /// (PROTOCOL.md §3.6.2, DECISIONS #83).
  static const untilStoppedMinutes = 255;
  bool get untilStopped =>
      mode == LocationMode.live && minutesLeft == untilStoppedMinutes;

  void _check() {
    _checkPosition(latE7, lonE7);
    if (accuracy < 0 || accuracy > 255) _bad('accuracy $accuracy');
    final live = mode == LocationMode.live;
    if (minutesLeft < 0 || minutesLeft > 255) _bad('minutes $minutesLeft');
    if (live && minutesLeft == 0) _bad('live share with 0 minutes left');
    if (!live && minutesLeft != 0) _bad('minutes on a non-live location');
  }
}

/// An SOS body (PROTOCOL.md §3.6.2). The note travels as [InnerPlaintext.text].
class SosBody {
  const SosBody({
    this.latE7,
    this.lonE7,
    this.accuracy = 0,
    this.active = true,
  });

  /// Null when the sender's position is unknown (no GPS fix yet).
  final int? latE7;
  final int? lonE7;
  final int accuracy;

  /// True = needs help; false = cancelled ("I'm safe").
  final bool active;

  bool get hasPosition => latE7 != null;
}

void _checkPosition(int latE7, int lonE7) {
  if (latE7 < -maxLatE7 || latE7 > maxLatE7) _bad('latitude $latE7');
  if (lonE7 < -maxLonE7 || lonE7 > maxLonE7) _bad('longitude $lonE7');
}

int _readI32(Uint8List b, int o) => readU32(b, o).toSigned(32);
void _writeI32(BytesBuilder out, int v) => writeU32(out, v & 0xFFFFFFFF);

/// Plaintext inside ROOM_MSG / DM ciphertext (PROTOCOL.md §3.6).
/// Exactly one of: plain text, a reply ([replyTo] + text), a reaction
/// ([reactsTo] + [reaction], empty text), a [location] (empty text), or an
/// [sos] (its note in [text]).
class InnerPlaintext {
  InnerPlaintext({
    required this.sender,
    required this.sentAt,
    this.text = '',
    this.replyTo,
    this.urgent = false,
    this.effect = 0,
    this.timer = 0,
  }) : reactsTo = null,
       reaction = null,
       location = null,
       sos = null,
       ext = null;

  /// An EXTENDED body other than rich text (PROTOCOL.md §3.6.3).
  InnerPlaintext.extended({
    required this.sender,
    required this.sentAt,
    required ExtBody this.ext,
  }) : text = '',
       replyTo = null,
       urgent = false,
       effect = 0,
       timer = 0,
       reactsTo = null,
       reaction = null,
       location = null,
       sos = null;

  InnerPlaintext.reaction({
    required this.sender,
    required this.sentAt,
    required int this.reactsTo,
    required int this.reaction,
  }) : text = '',
       replyTo = null,
       urgent = false,
       effect = 0,
       timer = 0,
       ext = null,
       location = null,
       sos = null;

  InnerPlaintext.location({
    required this.sender,
    required this.sentAt,
    required LocationBody this.location,
  }) : text = '',
       replyTo = null,
       urgent = false,
       effect = 0,
       timer = 0,
       ext = null,
       reactsTo = null,
       reaction = null,
       sos = null;

  /// [note] is optional free text (0–100 bytes).
  InnerPlaintext.sos({
    required this.sender,
    required this.sentAt,
    required SosBody this.sos,
    String note = '',
  }) : text = note,
       replyTo = null,
       urgent = false,
       effect = 0,
       timer = 0,
       ext = null,
       reactsTo = null,
       reaction = null,
       location = null;

  /// LOCATION body (PROTOCOL.md §3.6.2).
  final LocationBody? location;

  /// SOS body; the note is [text].
  final SosBody? sos;

  final int sender; // user_id
  final int sentAt; // unix seconds
  final String text;

  /// msg_id of the quoted message (REPLY).
  final int? replyTo;

  /// URGENT (PROTOCOL.md §3.6.1, fix 10): alert loudly until opened.
  final bool urgent;

  /// How it's shown (PROTOCOL.md §3.6.3): 0 none, 1–7 an effect. Urgent is
  /// [urgent], not an effect here.
  final int effect;

  /// Disappearing timer code, 0 = off ([DisappearTimer]).
  final int timer;

  /// Pins, polls, group SOS, profiles... or null.
  final ExtBody? ext;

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
    if (kind == innerKindLocation) {
      if (b.length != locationBodyLength) _bad('location length ${b.length}');
      if (b[18] > LocationMode.values.length - 1) _bad('mode ${b[18]}');
      final body = LocationBody(
        latE7: _readI32(b, 9),
        lonE7: _readI32(b, 13),
        accuracy: b[17],
        mode: LocationMode.values[b[18]],
        minutesLeft: b[19],
      ).._check();
      return InnerPlaintext.location(
        sender: sender,
        sentAt: sentAt,
        location: body,
      );
    }
    if (kind == innerKindSos) {
      if (b.length < sosHeaderLength) _bad('sos length ${b.length}');
      if (b.length - sosHeaderLength > maxSosNoteBytes) _bad('sos note');
      if (b[18] > 1) _bad('sos state ${b[18]}');
      final lat = _readI32(b, 9);
      final lon = _readI32(b, 13);
      final unknown = lat == positionUnknownE7;
      if (unknown != (lon == positionUnknownE7)) _bad('half-unknown position');
      if (!unknown) _checkPosition(lat, lon);
      return InnerPlaintext.sos(
        sender: sender,
        sentAt: sentAt,
        sos: SosBody(
          latE7: unknown ? null : lat,
          lonE7: unknown ? null : lon,
          accuracy: b[17],
          active: b[18] == 1,
        ),
        note: _utf8Strict(b.sublist(sosHeaderLength)),
      );
    }
    if (kind == innerKindExt) return _decodeExt(b, sender, sentAt);
    int? replyTo;
    var textStart = 8;
    final urgent = kind == innerKindUrgent;
    if (kind == innerKindReply) {
      if (b.length < 13) _bad('reply length ${b.length}');
      replyTo = readU32(b, 9);
      textStart = 13;
    } else if (urgent) {
      if (b.length < 10) _bad('urgent without text');
      textStart = 9;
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
      urgent: urgent,
    );
  }

  /// RICH_TEXT / RICH_REPLY: only when there's an effect or a timer.
  void _writeRich(BytesBuilder out, List<int> t) {
    if (t.isEmpty) _bad('rich message without text');
    if (timer < 0 || timer > DisappearTimer.maxCode) _bad('timer $timer');
    if (effect < 0 || effect > 15) _bad('effect $effect');
    if (urgent && replyTo != null) _bad('an urgent message is not a reply');
    final e = urgent ? MessageEffect.urgentCode : effect;
    out
      ..addByte(innerKindExt)
      ..addByte(replyTo == null ? 1 : 2)
      ..addByte((e << 4) | timer);
    if (replyTo != null) writeU32(out, replyTo!);
    out.add(t);
  }

  static InnerPlaintext _decodeExt(Uint8List b, int sender, int sentAt) {
    if (b.length < 10) _bad('extended body without sub-type');
    final sub = b[9];
    final body = Uint8List.sublistView(b, 10);
    if (sub != 1 && sub != 2) {
      return InnerPlaintext.extended(
        sender: sender,
        sentAt: sentAt,
        ext: ExtBody._decode(sub, body),
      );
    }
    final head = sub == 1 ? 1 : 5;
    if (body.length <= head) _bad('rich message without text');
    if (body.length - head > maxTextBytes) _bad('rich text too long');
    final e = body[0] >> 4;
    final timer = body[0] & 0x0F;
    if (body[0] == 0) _bad('style 0: use the plain format');
    if (timer > DisappearTimer.maxCode) _bad('timer $timer');
    return InnerPlaintext(
      sender: sender,
      sentAt: sentAt,
      text: _utf8Strict(body.sublist(head)),
      replyTo: sub == 2 ? readU32(body, 1) : null,
      urgent: e == MessageEffect.urgentCode,
      effect: e == MessageEffect.urgentCode ? 0 : e,
      timer: timer,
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
    final loc = location;
    if (loc != null) {
      loc._check();
      out.addByte(innerKindLocation);
      _writeI32(out, loc.latE7);
      _writeI32(out, loc.lonE7);
      out
        ..addByte(loc.accuracy)
        ..addByte(loc.mode.index)
        ..addByte(loc.minutesLeft);
      return out.toBytes();
    }
    final sosBody = sos;
    if (sosBody != null) {
      if ((sosBody.latE7 == null) != (sosBody.lonE7 == null)) {
        _bad('half-unknown position');
      }
      if (sosBody.hasPosition) _checkPosition(sosBody.latE7!, sosBody.lonE7!);
      if (sosBody.accuracy < 0 || sosBody.accuracy > 255) _bad('accuracy');
      final note = utf8.encode(text);
      if (note.length > maxSosNoteBytes) _bad('sos note too long');
      out.addByte(innerKindSos);
      _writeI32(out, sosBody.latE7 ?? positionUnknownE7);
      _writeI32(out, sosBody.lonE7 ?? positionUnknownE7);
      out
        ..addByte(sosBody.accuracy)
        ..addByte(sosBody.active ? 1 : 0)
        ..add(note);
      return out.toBytes();
    }
    final extBody = ext;
    if (extBody != null) {
      out
        ..addByte(innerKindExt)
        ..addByte(extBody.sub);
      extBody._write(out);
      return out.toBytes();
    }
    final t = utf8.encode(text);
    if (t.length > maxTextBytes) _bad('text longer than $maxTextBytes bytes');
    if (effect != 0 || timer != 0) {
      _writeRich(out, t);
      return out.toBytes();
    }
    if (urgent && replyTo != null) _bad('an urgent message is not a reply');
    if (urgent && t.isEmpty) _bad('urgent without text');
    if (replyTo != null) {
      out.addByte(innerKindReply);
      writeU32(out, replyTo!);
    }
    if (urgent) out.addByte(innerKindUrgent);
    out.add(t);
    return out.toBytes();
  }
}
