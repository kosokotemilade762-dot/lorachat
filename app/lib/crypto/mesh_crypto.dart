import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'user_id.dart';
import '../protocol/image_payloads.dart';

/// Crypto primitives for LoRaChat. Spec: protocol/PROTOCOL.md §5.
/// Uses the Dart implementations from package:cryptography explicitly so results
/// are identical on Android, iOS, web and in tests. No home-made primitives.
abstract final class MeshCrypto {
  static const _sha256 = DartSha256();
  static final _x25519 = const DartX25519();
  static const _aead = DartChacha20.poly1305Aead();
  static final _hmac = const DartHmac(_sha256);
  static final _hkdf = DartHkdf(hmac: _hmac, outputLength: 32);

  /// Argon2id parameters (PROTOCOL.md §5.2). Part of the protocol: never change casually.
  static const argon2MemoryKib = 19456;
  static const argon2Iterations = 2;
  static const argon2Parallelism = 1;
  static const _argon2 = DartArgon2id(
    parallelism: argon2Parallelism,
    memory: argon2MemoryKib,
    iterations: argon2Iterations,
    hashLength: 32,
  );

  static const meshRoomName = '#mesh';
  static final _roomNameRe = RegExp(r'^#[a-z0-9][a-z0-9_-]{0,23}$');

  static Uint8List sha256(List<int> data) =>
      Uint8List.fromList(_sha256.hashSync(data).bytes);

  // ---- rooms (§5.2) ----

  /// Normalized room name, or null if invalid.
  static String? normalizeRoomName(String input) {
    var n = input.trim().toLowerCase();
    if (!n.startsWith('#')) n = '#$n';
    return _roomNameRe.hasMatch(n) ? n : null;
  }

  static Uint8List roomSalt(String normalizedName) =>
      sha256(utf8.encode('lorachat-room-v1:$normalizedName'));

  static final Map<String, Uint8List> _roomKeyMemo = {};

  /// Argon2id room key (slow on purpose, ~1 s). Memoized per process.
  static Future<Uint8List> roomKey(
    String normalizedName,
    String password,
  ) async {
    final memoKey = '$normalizedName\u0000$password';
    final cached = _roomKeyMemo[memoKey];
    if (cached != null) return cached;
    final k = await _argon2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: roomSalt(normalizedName),
    );
    final bytes = Uint8List.fromList(await k.extractBytes());
    _roomKeyMemo[memoKey] = bytes;
    return bytes;
  }

  static int roomTag(List<int> roomKey) {
    final h = sha256(roomKey);
    return (h[0] << 8) | h[1];
  }

  // ---- identity (§5.1) ----

  /// Returns (privateKey, publicKey), 32 bytes each.
  static Future<(Uint8List, Uint8List)> newIdentityFromSeed(
    List<int> seed32,
  ) async {
    final kp = await _x25519.newKeyPairFromSeed(seed32);
    final priv = Uint8List.fromList(await kp.extractPrivateKeyBytes());
    final pub = Uint8List.fromList((await kp.extractPublicKey()).bytes);
    return (priv, pub);
  }

  static Future<Uint8List> publicKeyOf(List<int> privateKey) async =>
      (await newIdentityFromSeed(privateKey)).$2;

  static int userId(List<int> publicKey) => userIdFromPublicKey(publicKey);

  // ---- signatures (§5.13) ----

  static final _ed25519 = DartEd25519();

  /// The Ed25519 seed that belongs to an X25519 private key, so there is
  /// still only one secret to keep.
  static Future<Uint8List> signSeed(List<int> privateKey) async {
    final k = await _hkdf.deriveKey(
      secretKey: SecretKey(privateKey),
      nonce: utf8.encode('lorachat-sign-v1'),
    );
    return Uint8List.fromList(await k.extractBytes());
  }

  static Future<Uint8List> signKeyOf(List<int> seed) async {
    final pair = await _ed25519.newKeyPairFromSeed(seed);
    return Uint8List.fromList((await pair.extractPublicKey()).bytes);
  }

  static Future<Uint8List> sign(List<int> seed, List<int> message) async {
    final pair = await _ed25519.newKeyPairFromSeed(seed);
    return Uint8List.fromList(
      (await _ed25519.sign(message, keyPair: pair)).bytes,
    );
  }

  static Future<bool> verify(
    List<int> signKey,
    List<int> message,
    List<int> signature,
  ) async {
    try {
      return await _ed25519.verify(
        message,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(signKey, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false; // not a valid key or signature
    }
  }

  // ---- DMs (§5.3) ----

  static Future<Uint8List> x25519Shared(
    List<int> myPrivate,
    List<int> theirPublic,
  ) async {
    final kp = await _x25519.newKeyPairFromSeed(myPrivate);
    final s = await _x25519.sharedSecretKey(
      keyPair: kp,
      remotePublicKey: SimplePublicKey(theirPublic, type: KeyPairType.x25519),
    );
    final bytes = Uint8List.fromList(await s.extractBytes());
    if (bytes.every((b) => b == 0)) {
      throw ArgumentError('X25519 shared secret is all zeros (bad public key)');
    }
    return bytes;
  }

  static Future<Uint8List> dmKey(
    List<int> myPrivate,
    List<int> theirPublic,
    int myUserId,
    int theirUserId,
  ) async {
    final shared = await x25519Shared(myPrivate, theirPublic);
    final lo = myUserId < theirUserId ? myUserId : theirUserId;
    final hi = myUserId < theirUserId ? theirUserId : myUserId;
    final info = ByteData(8)
      ..setUint32(0, lo)
      ..setUint32(4, hi);
    final k = await _hkdf.deriveKey(
      secretKey: SecretKey(shared),
      nonce: utf8.encode('lorachat-dm-v1'),
      info: info.buffer.asUint8List(),
    );
    return Uint8List.fromList(await k.extractBytes());
  }

  // ---- AEAD (§5.4) ----

  static Future<Uint8List> seal(
    List<int> key,
    List<int> nonce,
    List<int> plaintext,
    List<int> ad,
  ) async {
    final box = await _aead.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: ad,
    );
    return Uint8List.fromList([...box.cipherText, ...box.mac.bytes]);
  }

  /// Null if the tag doesn't verify (wrong key, tampered, or not for us).
  static Future<Uint8List?> open(
    List<int> key,
    List<int> nonce,
    List<int> sealed,
    List<int> ad,
  ) async {
    if (sealed.length < 16) return null;
    final split = sealed.length - 16;
    try {
      final clear = await _aead.decrypt(
        SecretBox(
          sealed.sublist(0, split),
          nonce: nonce,
          mac: Mac(sealed.sublist(split)),
        ),
        secretKey: SecretKey(key),
        aad: ad,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      return null;
    }
  }

  // ---- Images (§3.8, §5.9) ----

  /// Per-image key: HKDF-SHA256(dm_key, salt = key_salt, info = "lorachat-img-v1").
  static Future<Uint8List> imageKey(List<int> dmKey, List<int> keySalt) async {
    final k = await _hkdf.deriveKey(
      secretKey: SecretKey(dmKey),
      nonce: keySalt,
      info: utf8.encode('lorachat-img-v1'),
    );
    return Uint8List.fromList(await k.extractBytes());
  }

  /// Encrypts chunk [idx] (1…18) of image [imgId] with the image key.
  static Future<Uint8List> sealImageChunk(
    List<int> imageKey,
    int imgId,
    int idx,
    List<int> data,
  ) => seal(imageKey, imageChunkNonce(idx), data, imageChunkAd(imgId, idx));

  /// Null if the tag doesn't verify.
  static Future<Uint8List?> openImageChunk(
    List<int> imageKey,
    int imgId,
    int idx,
    List<int> sealed,
  ) => open(imageKey, imageChunkNonce(idx), sealed, imageChunkAd(imgId, idx));

  /// IMG_REQ mac: first 8 bytes of HMAC-SHA256(dm_key, "req" ‖ img_id ‖ bitmap).
  static Future<Uint8List> imageReqMac(
    List<int> dmKey,
    int imgId,
    List<int> bitmap,
  ) async {
    final mac = await _hmac.calculateMac([
      ...utf8.encode('req'),
      (imgId >> 8) & 0xFF,
      imgId & 0xFF,
      ...bitmap,
    ], secretKey: SecretKey(dmKey));
    return Uint8List.fromList(mac.bytes.sublist(0, 8));
  }

  // ---- Missed messages and full photos (§5.15) ----

  /// What [sender] calls a group on this link with [receiver]. Both nonces
  /// are of this link, so a recorded code is worth nothing on another.
  static Future<int> groupCode(
    List<int> roomKey, {
    required int sender,
    required int receiver,
    required List<int> senderNonce,
    required List<int> receiverNonce,
  }) async {
    final ids = ByteData(8)
      ..setUint32(0, sender)
      ..setUint32(4, receiver);
    final mac = await _hmac.calculateMac([
      ...utf8.encode('hist'),
      ...ids.buffer.asUint8List(),
      ...senderNonce,
      ...receiverNonce,
    ], secretKey: SecretKey(roomKey));
    return ByteData.sublistView(Uint8List.fromList(mac.bytes)).getUint32(0);
  }

  static Future<Uint8List> photoKey(List<int> dmKey, List<int> keySalt) async {
    final k = await _hkdf.deriveKey(
      secretKey: SecretKey(dmKey),
      nonce: keySalt,
      info: utf8.encode('lorachat-photo-v1'),
    );
    return Uint8List.fromList(await k.extractBytes());
  }

  static List<int> _photoNonce(int index) => [
    ...Uint8List(10),
    (index >> 8) & 0xFF,
    index & 0xFF,
  ];

  static Uint8List _photoAd(int offerMsgId, int index) =>
      (ByteData(7)
            ..setUint8(0, 0x08)
            ..setUint32(1, offerMsgId)
            ..setUint16(5, index))
          .buffer
          .asUint8List();

  static Future<Uint8List> sealPhotoPiece(
    List<int> photoKey,
    int offerMsgId,
    int index,
    List<int> data,
  ) => seal(photoKey, _photoNonce(index), data, _photoAd(offerMsgId, index));

  /// Null if the tag doesn't verify.
  static Future<Uint8List?> openPhotoPiece(
    List<int> photoKey,
    int offerMsgId,
    int index,
    List<int> sealed,
  ) => open(photoKey, _photoNonce(index), sealed, _photoAd(offerMsgId, index));

  /// PHOTO_GET's mac, over its [body] (offer_msg_id, first, bits).
  static Future<Uint8List> photoGetMac(
    List<int> photoKey,
    List<int> body,
  ) async {
    final mac = await _hmac.calculateMac([
      ...utf8.encode('photo-get'),
      ...body,
    ], secretKey: SecretKey(photoKey));
    return Uint8List.fromList(mac.bytes.sublist(0, 8));
  }

  // ---- Internet relays (§8.1) ----

  /// What [key] (a room's or two people's) gives for notes on the internet.
  static Future<({Uint8List box, Uint8List seal})> netKeys(
    List<int> key,
  ) async {
    Future<Uint8List> derive(String info) async {
      final k = await _hkdf.deriveKey(
        secretKey: SecretKey(key),
        nonce: utf8.encode('lorachat-net-v1'),
        info: utf8.encode(info),
      );
      return Uint8List.fromList(await k.extractBytes());
    }

    return (box: await derive('box'), seal: await derive('seal'));
  }

  /// The mailbox of [to] (0: the whole room) on [day].
  static Future<Uint8List> netBox(List<int> boxKey, int to, int day) async {
    final b = ByteData(8)
      ..setUint32(0, to)
      ..setUint32(4, day);
    final mac = await _hmac.calculateMac(
      b.buffer.asUint8List(),
      secretKey: SecretKey(boxKey),
    );
    return Uint8List.fromList(mac.bytes);
  }

  // ---- DM_ACK (§5.5) ----

  /// ROOM_ACK MAC (PROTOCOL.md §5.10). [ackerSrc] is the node sending it.
  static Future<Uint8List> roomAckMac(
    List<int> roomKey,
    int ackerSrc,
    int ackedSrc,
    int ackedMsgId,
  ) async {
    final b = ByteData(8)
      ..setUint16(0, ackerSrc)
      ..setUint16(2, ackedSrc)
      ..setUint32(4, ackedMsgId);
    final mac = await _hmac.calculateMac([
      ...utf8.encode('room-ack'),
      ...b.buffer.asUint8List(),
    ], secretKey: SecretKey(roomKey));
    return Uint8List.fromList(mac.bytes.sublist(0, 8));
  }

  static Future<Uint8List> ackMac(List<int> dmKey, int ackedMsgId) async {
    final id = ByteData(4)..setUint32(0, ackedMsgId);
    final mac = await _hmac.calculateMac([
      ...utf8.encode('ack'),
      ...id.buffer.asUint8List(),
    ], secretKey: SecretKey(dmKey));
    return Uint8List.fromList(mac.bytes.sublist(0, 8));
  }
}
