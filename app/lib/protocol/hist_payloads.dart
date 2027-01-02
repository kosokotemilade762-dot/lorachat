part of 'payloads.dart';

// Missed group messages over LoRa (PROTOCOL.md §3.6.6, DECISIONS #127).

/// How far back missed messages go, in every way of getting them.
const Duration historyFor = Duration(hours: 6);
const int maxHistReqCodes = 20;
const int maxHistTextBytes = 130;

/// A message code: the lowest 3 bytes of a msg_id.
int messageCode(int msgId) => msgId & 0xFFFFFF;

void writeU24(BytesBuilder out, int v) => out.add([
  (v >> 16) & 0xFF,
  (v >> 8) & 0xFF,
  v & 0xFF,
]);

int readU24(Uint8List b, int at) =>
    b[at] << 16 | b[at + 1] << 8 | b[at + 2];

/// "What did I miss?": [codes] of the newest messages the sender has.
class HistReqBody extends ExtBody {
  const HistReqBody(this.codes, {this.oldestS = 0});

  /// Age of the oldest one listed; 0 if the list is complete.
  final int oldestS;
  final List<int> codes;
  @override
  int get sub => 15;

  static HistReqBody _decode(Uint8List b) {
    if (b.length < 2 || (b.length - 2) % 3 != 0) {
      _bad('history request length ${b.length}');
    }
    final r = HistReqBody([
      for (var i = 2; i < b.length; i += 3) readU24(b, i),
    ], oldestS: readU16(b, 0));
    r._check();
    return r;
  }

  void _check() {
    if (codes.length > maxHistReqCodes) _bad('${codes.length} message codes');
    if (oldestS < 0 || oldestS > historyFor.inSeconds) _bad('age $oldestS');
  }

  @override
  void _write(BytesBuilder out) {
    _check();
    writeU16(out, oldestS);
    for (final c in codes) {
      writeU24(out, c);
    }
  }

  @override
  String toString() => 'HistReq($oldestS, $codes)';
}

/// Somebody's message, passed on by the sender of this one.
class HistMsgBody extends ExtBody {
  const HistMsgBody({
    required this.fromUser,
    required this.msgId,
    required this.sentAt,
    required this.text,
  });
  final int fromUser;
  final int msgId;
  final int sentAt;
  final String text;
  @override
  int get sub => 16;

  static HistMsgBody _decode(Uint8List b) {
    if (b.length < 13 || b.length > 12 + maxHistTextBytes) {
      _bad('history message length ${b.length}');
    }
    return HistMsgBody(
      fromUser: readU32(b, 0),
      msgId: readU32(b, 4),
      sentAt: readU32(b, 8),
      text: _utf8Strict(b.sublist(12)),
    );
  }

  @override
  void _write(BytesBuilder out) {
    final t = utf8.encode(text);
    if (t.isEmpty || t.length > maxHistTextBytes) {
      _bad('history text ${t.length} bytes');
    }
    writeU32(out, fromUser);
    writeU32(out, msgId);
    writeU32(out, sentAt);
    out.add(t);
  }

  @override
  String toString() => 'HistMsg($fromUser, $msgId, $sentAt, $text)';
}
