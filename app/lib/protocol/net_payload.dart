import 'dart:typed_data';

import 'frame.dart';
import 'payloads.dart';

/// The sealed text of a note on an internet relay (PROTOCOL.md §8.2): always
/// the same length, so a relay can't tell a long message from a short one.
const int netPlainLength = 1 + 4 + maxFrame; // 205

/// How long a note counts, and how far ahead a clock may be.
const int netKeepDmS = 24 * 3600;
const int netKeepRoomS = 6 * 3600;

/// An ANNOUNCE in a group: another one follows every 5 minutes.
const int netKeepHelloS = 15 * 60;
const int netAheadS = 5 * 60;

class NetPayload {
  const NetPayload({
    required this.at,
    required this.frame,
    this.fromBoard = false,
  });

  /// When the phone that wrote the note sent or heard the frame (unix time).
  final int at;
  final Frame frame;

  /// The frame's `src` is a board's id, not a phone's.
  final bool fromBoard;

  /// Pictures don't go over the internet, and receipts for a group can't get
  /// back to who sent it.
  static bool canCarry(int type) => switch (type) {
    FrameType.announce ||
    FrameType.roomMsg ||
    FrameType.dm ||
    FrameType.dmAck => true,
    _ => false,
  };

  Uint8List encode() {
    if (!canCarry(frame.type)) {
      throw PayloadFormatException('type ${frame.type} on the internet');
    }
    final out = Uint8List(netPlainLength)..[0] = fromBoard ? 1 : 0;
    ByteData.sublistView(out).setUint32(1, at);
    out.setAll(5, frame.encode());
    return out;
  }

  /// Throws [PayloadFormatException].
  static NetPayload decode(Uint8List b) {
    if (b.length != netPlainLength || b[0] > 1) {
      throw PayloadFormatException('note of ${b.length} bytes');
    }
    final end = 5 + frameOverhead + b[5 + 10];
    if (end > b.length || b.skip(end).any((x) => x != 0)) {
      throw const PayloadFormatException('note with a broken frame');
    }
    final Frame frame;
    try {
      frame = Frame.decode(Uint8List.fromList(b.sublist(5, end)));
    } on FrameFormatException {
      throw const PayloadFormatException('note with a broken frame');
    }
    if (!canCarry(frame.type)) {
      throw PayloadFormatException('type ${frame.type} on the internet');
    }
    return NetPayload(
      at: ByteData.sublistView(b).getUint32(1),
      frame: frame,
      fromBoard: b[0] == 1,
    );
  }
}
