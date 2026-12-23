import 'dart:convert';
import 'dart:typed_data';

import '../crypto/mesh_crypto.dart';

/// A room invite QR code (PROTOCOL.md §5.12): room name + room key, so a
/// friend joins with one scan (fix 1).
class RoomInvite {
  const RoomInvite({
    required this.name,
    required this.key,
    required this.protectedRoom,
  });

  /// "#crew" (normalized, with '#').
  final String name;
  final Uint8List key;
  final bool protectedRoom;

  static const _prefix = 'lorachat:room1:';

  String encode() {
    final bare = name.startsWith('#') ? name.substring(1) : name;
    final k = base64Url.encode(key).replaceAll('=', '');
    return '$_prefix$bare:$k:${protectedRoom ? 1 : 0}';
  }

  /// Null when [text] isn't a valid room invite.
  static RoomInvite? decode(String text) {
    final t = text.trim();
    if (!t.startsWith(_prefix)) return null;
    final parts = t.substring(_prefix.length).split(':');
    if (parts.length != 3) return null;
    final name = MeshCrypto.normalizeRoomName(parts[0]);
    if (name == null || name != '#${parts[0]}') return null;
    if (parts[2] != '0' && parts[2] != '1') return null;
    final Uint8List key;
    try {
      if (parts[1].length != 43) return null;
      key = base64Url.decode('${parts[1]}=');
    } on FormatException {
      return null;
    }
    if (key.length != 32) return null;
    return RoomInvite(name: name, key: key, protectedRoom: parts[2] == '1');
  }
}
