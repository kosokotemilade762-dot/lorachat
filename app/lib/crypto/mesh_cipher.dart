import 'dart:convert';
import 'dart:typed_data';

import 'payload_cipher.dart';
import 'key_ring.dart';
import 'mesh_crypto.dart';

/// Real encryption (PROTOCOL.md §5). keyId is `room:#name` or `dm:userId`.
class MeshCipher implements PayloadCipher {
  MeshCipher(this.keys, {required this.peerPublicKey});

  final KeyRing keys;

  /// Looks up a peer's X25519 public key by user_id (from their ANNOUNCE).
  final Uint8List? Function(int userId) peerPublicKey;

  @override
  bool get isDemo => false;

  Future<Uint8List?> _key(String keyId) async {
    if (keyId.startsWith('room:')) return keys.room(keyId.substring(5));
    if (keyId.startsWith('dm:')) {
      final uid = int.parse(keyId.substring(3));
      final pub = peerPublicKey(uid);
      if (pub == null) return null;
      final cacheKey = '$uid:${base64Encode(pub)}';
      final cached = keys.dmKeyCache[cacheKey];
      if (cached != null) return cached;
      final k = await MeshCrypto.dmKey(
        keys.identity.privateKey,
        pub,
        keys.identity.userId,
        uid,
      );
      keys.dmKeyCache[cacheKey] = k;
      return k;
    }
    return null;
  }

  @override
  Future<Uint8List> seal(
    String keyId,
    Uint8List plaintext, {
    required Uint8List nonce,
    required Uint8List ad,
  }) async {
    final k = await _key(keyId);
    if (k == null) throw StateError('No key for $keyId');
    return MeshCrypto.seal(k, nonce, plaintext, ad);
  }

  @override
  Future<Uint8List?> open(
    String keyId,
    Uint8List ciphertext, {
    required Uint8List nonce,
    required Uint8List ad,
  }) async {
    final k = await _key(keyId);
    if (k == null) return null;
    return MeshCrypto.open(k, nonce, ciphertext, ad);
  }

  @override
  Future<Uint8List?> ackMac(String keyId, int ackedMsgId) async {
    final k = await _key(keyId);
    if (k == null) {
      return null; // no key: the ACK can't be verified, so it's rejected
    }
    return MeshCrypto.ackMac(k, ackedMsgId);
  }

  @override
  Future<Uint8List?> roomAckMac(
    String keyId,
    int ackerSrc,
    int ackedSrc,
    int ackedMsgId,
  ) async {
    final k = await _key(keyId);
    return k == null
        ? null
        : MeshCrypto.roomAckMac(k, ackerSrc, ackedSrc, ackedMsgId);
  }

  @override
  Future<Uint8List?> imageKey(String keyId, Uint8List keySalt) async {
    final k = await _key(keyId);
    return k == null ? null : MeshCrypto.imageKey(k, keySalt);
  }

  @override
  Future<Uint8List?> photoKey(String keyId, Uint8List keySalt) async {
    final k = await _key(keyId);
    return k == null ? null : MeshCrypto.photoKey(k, keySalt);
  }

  @override
  Future<({Uint8List box, Uint8List seal})?> netKeys(String keyId) async {
    final k = await _key(keyId);
    return k == null ? null : MeshCrypto.netKeys(k);
  }

  @override
  Future<Uint8List?> imageReqMac(
    String keyId,
    int imgId,
    Uint8List bitmap,
  ) async {
    final k = await _key(keyId);
    return k == null ? null : MeshCrypto.imageReqMac(k, imgId, bitmap);
  }
}
