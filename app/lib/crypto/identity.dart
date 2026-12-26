import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../storage/secret_store.dart';
import 'mesh_crypto.dart';

/// This user's X25519 identity (PROTOCOL.md §5.1).
class Identity {
  Identity(this.privateKey, this.publicKey)
    : userId = MeshCrypto.userId(publicKey),
      fingerprint = MeshCrypto.sha256(publicKey);

  final Uint8List privateKey;
  final Uint8List publicKey;
  final int userId;
  final Uint8List fingerprint;

  Uint8List? _signSeed;
  Uint8List? _signKey;

  /// Ed25519 public key for signatures (PROTOCOL.md §5.13).
  Future<Uint8List> signKey() async =>
      _signKey ??= await MeshCrypto.signKeyOf(await _seed());

  /// The same, or null if nobody asked for [signKey] yet.
  Uint8List? get loadedSignKey => _signKey;

  Future<Uint8List> sign(List<int> message) async =>
      MeshCrypto.sign(await _seed(), message);

  Future<Uint8List> _seed() async =>
      _signSeed ??= await MeshCrypto.signSeed(privateKey);

  /// "4c7f 6cfb 42f2 …" — first [groups] groups of 4 hex digits.
  String fingerprintText({int groups = 8}) =>
      fingerprintTextOf(publicKey, groups: groups);
}

/// Fingerprint of any public key as groups of 4 hex digits (PROTOCOL.md §5.1).
/// 16 groups = the whole SHA-256, used when comparing in person.
String fingerprintTextOf(Uint8List publicKey, {int groups = 16}) {
  final hex = MeshCrypto.sha256(publicKey)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return [
    for (var i = 0; i < groups * 4 && i < hex.length; i += 4)
      hex.substring(i, i + 4),
  ].join(' ');
}

/// Loads the identity from secure storage, creating it on first run.
class IdentityStore {
  IdentityStore(this._secrets);
  final SecretStore _secrets;

  static const _key = 'identity.x25519.private';

  Future<Identity> loadOrCreate({Random? random}) async {
    final stored = await _secrets.read(_key);
    if (stored != null) {
      final priv = base64Decode(stored);
      return _ready(Identity(priv, await MeshCrypto.publicKeyOf(priv)));
    }
    final rng = random ?? Random.secure();
    final seed = List<int>.generate(32, (_) => rng.nextInt(256));
    final (priv, pub) = await MeshCrypto.newIdentityFromSeed(seed);
    await _secrets.write(_key, base64Encode(priv));
    return _ready(Identity(priv, pub));
  }

  /// With its signing key worked out, so the QR code can show it.
  static Future<Identity> _ready(Identity id) async {
    await id.signKey();
    return id;
  }
}
