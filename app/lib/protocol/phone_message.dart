import 'dart:typed_data';

import 'crc16.dart';
import 'frame.dart';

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
  static const maxMessage = maxFrame + 1;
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
