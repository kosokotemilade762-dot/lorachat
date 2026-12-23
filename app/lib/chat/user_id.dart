import 'dart:typed_data';

import 'package:cryptography/dart.dart';

/// user_id = first 4 bytes of SHA-256(X25519 public key), big-endian (PROTOCOL.md §3).
int userIdFromPublicKey(List<int> publicKey) {
  final h = const DartSha256().hashSync(publicKey).bytes;
  return ByteData.sublistView(Uint8List.fromList(h)).getUint32(0);
}
