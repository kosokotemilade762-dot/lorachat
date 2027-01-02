import 'dart:convert';
import 'dart:typed_data';

import '../storage/secret_store.dart';
import 'identity.dart';

/// In-memory key material for the session, backed by [SecretStore].
/// Room keys by normalized room name; DM keys cached per peer public key.
class KeyRing {
  KeyRing(this.identity, this._secrets);
  final Identity identity;
  final SecretStore _secrets;

  final Map<String, Uint8List> _rooms = {};
  final Map<String, Uint8List> dmKeyCache = {}; // "userId:base64(pub)" -> key

  static String _roomSecret(String name) => 'room.$name';

  Uint8List? room(String name) => _rooms[name];
  bool hasRoom(String name) => _rooms.containsKey(name);

  Future<void> addRoom(String name, Uint8List key) async {
    // Stored first: if that fails, the old key keeps working.
    await _secrets.write(_roomSecret(name), base64Encode(key));
    _rooms[name] = key;
  }

  Future<void> removeRoom(String name) async {
    await _secrets.delete(_roomSecret(name));
    _rooms.remove(name);
  }

  /// Loads stored keys for [names]; returns the names that had no stored key.
  Future<List<String>> loadRooms(Iterable<String> names) async {
    final missing = <String>[];
    for (final n in names) {
      final v = await _secrets.read(_roomSecret(n));
      if (v == null) {
        missing.add(n);
      } else {
        _rooms[n] = base64Decode(v);
      }
    }
    return missing;
  }
}
