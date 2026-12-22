import 'dart:convert';
import 'dart:typed_data';

/// The text inside a verification QR code (PROTOCOL.md §5.7):
/// `lorachat:v1:` + base64url(X25519 public key), no padding.
abstract final class VerifyCode {
  static const _prefix = 'lorachat:v1:';

  /// The scanner ignores the same code for this long (cameras report it
  /// ~10x/s), then lets it be scanned again.
  static const repeatScanAfter = Duration(seconds: 3);

  static String encode(Uint8List publicKey) =>
      _prefix + base64Url.encode(publicKey).replaceAll('=', '');

  /// Returns the 32-byte public key, or null if [text] isn't a LoRaChat code.
  static Uint8List? decode(String text) {
    final t = text.trim();
    if (!t.startsWith(_prefix)) return null;
    final body = t.substring(_prefix.length);
    if (body.length != 43) return null; // 32 bytes -> 43 base64 chars
    try {
      final key = base64Url.decode('$body=');
      return key.length == 32 ? Uint8List.fromList(key) : null;
    } on FormatException {
      return null;
    }
  }
}
