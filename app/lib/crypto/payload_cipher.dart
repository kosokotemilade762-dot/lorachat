import 'dart:typed_data';

/// Seam where real encryption plugs in (PLAN.md §7, Phase 5/6).
/// [keyId] names a conversation key the cipher looks up itself (room or peer);
/// key material never leaves the cipher.
abstract class PayloadCipher {
  /// Kept for tests/fakes; the app only uses MeshCipher (real encryption).
  bool get isDemo;

  /// Returns ciphertext || 16-byte tag.
  Future<Uint8List> seal(
    String keyId,
    Uint8List plaintext, {
    required Uint8List nonce,
    required Uint8List ad,
  });

  /// Returns the plaintext, or null if authentication fails.
  Future<Uint8List?> open(
    String keyId,
    Uint8List ciphertext, {
    required Uint8List nonce,
    required Uint8List ad,
  });

  /// 8-byte DM_ACK MAC (PROTOCOL.md §3.4), or null if there's no key for [keyId].
  Future<Uint8List?> ackMac(String keyId, int ackedMsgId);

  /// 8-byte ROOM_ACK MAC (PROTOCOL.md §5.10) with the room key [keyId], or
  /// null if there's no key.
  Future<Uint8List?> roomAckMac(
    String keyId,
    int ackerSrc,
    int ackedSrc,
    int ackedMsgId,
  );

  /// The key for one DM image (PROTOCOL.md §3.8.1), derived from the DM key
  /// [keyId] and the offer's [keySalt]. Null if there's no key for [keyId].
  Future<Uint8List?> imageKey(String keyId, Uint8List keySalt);

  /// The same for a full photo (PROTOCOL.md §5.15).
  Future<Uint8List?> photoKey(String keyId, Uint8List keySalt);

  /// The keys for notes on internet relays (PROTOCOL.md §8.1).
  Future<({Uint8List box, Uint8List seal})?> netKeys(String keyId);

  /// 8-byte IMG_REQ MAC (PROTOCOL.md §3.8.4), or null if there's no key.
  Future<Uint8List?> imageReqMac(String keyId, int imgId, Uint8List bitmap);
}
