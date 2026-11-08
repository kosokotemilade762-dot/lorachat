import 'dart:typed_data';

/// Seam where real encryption plugs in (PLAN.md §7, Phase 5/6).
/// [keyId] names a conversation key the cipher looks up itself (room or peer);
/// key material never leaves the cipher.
abstract class PayloadCipher {
  /// True only for [InsecureDemoCipher].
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

  /// 8-byte DM_ACK MAC (PROTOCOL.md §3.4).
  Future<Uint8List> ackMac(String keyId, int ackedMsgId);
}

/// DEMO ONLY: no encryption at all (plaintext + zero "tag").
/// Used only with FakeNodeLink, never with a real board (CLAUDE.md security rule;
/// DECISIONS #19). Replaced by the real cipher in Phase 5.
class InsecureDemoCipher implements PayloadCipher {
  const InsecureDemoCipher();

  static const _tagLength = 16;

  @override
  bool get isDemo => true;

  @override
  Future<Uint8List> seal(
    String keyId,
    Uint8List plaintext, {
    required Uint8List nonce,
    required Uint8List ad,
  }) async => Uint8List.fromList([...plaintext, ...List.filled(_tagLength, 0)]);

  @override
  Future<Uint8List?> open(
    String keyId,
    Uint8List ciphertext, {
    required Uint8List nonce,
    required Uint8List ad,
  }) async {
    if (ciphertext.length < _tagLength) return null;
    final split = ciphertext.length - _tagLength;
    if (ciphertext.sublist(split).any((b) => b != 0)) return null;
    return Uint8List.fromList(ciphertext.sublist(0, split));
  }

  @override
  Future<Uint8List> ackMac(String keyId, int ackedMsgId) async => Uint8List(8);
}
