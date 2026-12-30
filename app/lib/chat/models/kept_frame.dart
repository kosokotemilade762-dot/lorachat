import 'dart:typed_data';

import '../../protocol/payloads.dart' show historyFor, messageCode;

/// A group message as it was first heard, still sealed, for a member who
/// missed it (docs/design/missed-messages.md part C).
class KeptFrame {
  const KeptFrame({
    required this.room,
    required this.msgId,
    required this.heardAt,
    required this.fromBoard,
    required this.frame,
  });
  final String room;
  final int msgId;
  final DateTime heardAt;

  /// The frame's `src` is a board, not a phone.
  final bool fromBoard;

  /// Empty: we know it, but don't pass it on (deleted, or from someone you
  /// blocked).
  final Uint8List frame;

  /// Kept per group. The oldest goes first.
  static const maxPerRoom = 60;

  int get code => messageCode(msgId);
  bool get canPassOn => frame.isNotEmpty;
  bool isOld(DateTime now) => heardAt.isBefore(now.subtract(historyFor));

  KeptFrame withoutFrame() => KeptFrame(
    room: room,
    msgId: msgId,
    heardAt: heardAt,
    fromBoard: fromBoard,
    frame: Uint8List(0),
  );
}
