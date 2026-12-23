import 'dart:convert';
import 'dart:math';

import 'secret_store.dart';

/// The random key that encrypts the chat database (SQLCipher, DECISIONS #65).
/// Made once, kept in secure storage (Android Keystore / iOS Keychain) next
/// to the identity key, never in the database itself.
abstract final class DatabaseKey {
  static const storageKey = 'db_key_v1';

  /// Returns the key, creating and saving a new one the first time.
  static Future<String> loadOrCreate(
    SecretStore secrets, {
    Random? random,
  }) async {
    final existing = await secrets.read(storageKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final rng = random ?? Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    // base64url: no quotes or backslashes, safe in SQL literals.
    final key = base64Url.encode(bytes).replaceAll('=', '');
    await secrets.write(storageKey, key);
    return key;
  }
}
