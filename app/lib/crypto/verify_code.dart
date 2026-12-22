import 'dart:convert';
import 'dart:typed_data';

/// The text inside a verification QR code (PROTOCOL.md §5.7):
/// `lorachat:v1:` + base64url(X25519 public key), no padding.
abstract final class VerifyCode {
  static const _prefix = 'lorachat:v1:';

  /// With a profile code (PROTOCOL.md §3.6.3): what apps show now.
  static const _prefix2 = 'lorachat:v2:';

  /// The scanner ignores the same code for this long (cameras report it
  /// ~10x/s), then lets it be scanned again.
  static const repeatScanAfter = Duration(seconds: 3);

  static String encode(Uint8List publicKey, {Uint8List? profileCode}) {
    String b64(Uint8List b) => base64Url.encode(b).replaceAll('=', '');
    return profileCode == null
        ? _prefix + b64(publicKey)
        : '$_prefix2${b64(publicKey)}:${b64(profileCode)}';
  }

  /// Key and profile code (null in a version 1 code), or null if [text]
  /// isn't a LoRaChat code.
  static ({Uint8List publicKey, Uint8List? profileCode})? read(String text) {
    final t = text.trim();
    if (!t.startsWith(_prefix2)) {
      final key = _key(t, _prefix);
      return key == null ? null : (publicKey: key, profileCode: null);
    }
    final parts = t.substring(_prefix2.length).split(':');
    if (parts.length != 2 || parts[1].length != 11) return null;
    final key = _key(_prefix2 + parts[0], _prefix2);
    if (key == null) return null;
    try {
      final code = base64Url.decode('${parts[1]}=');
      return code.length == 8
          ? (publicKey: key, profileCode: Uint8List.fromList(code))
          : null;
    } on FormatException {
      return null;
    }
  }

  /// Returns the 32-byte public key, or null if [text] isn't a LoRaChat code.
  static Uint8List? decode(String text) => read(text)?.publicKey;

  static Uint8List? _key(String t, String prefix) {
    if (!t.startsWith(prefix)) return null;
    final body = t.substring(prefix.length);
    if (body.length != 43) return null; // 32 bytes -> 43 base64 chars
    try {
      final key = base64Url.decode('$body=');
      return key.length == 32 ? Uint8List.fromList(key) : null;
    } on FormatException {
      return null;
    }
  }
}
