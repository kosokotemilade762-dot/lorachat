import 'dart:convert';
import 'dart:typed_data';

/// The text inside a verification QR code (PROTOCOL.md §5.7):
/// `lorachat:v1:` + base64url(X25519 public key), no padding.
abstract final class VerifyCode {
  static const _prefix = 'lorachat:v1:';

  /// With a profile code (PROTOCOL.md §3.6.3): what apps show now.
  static const _prefix2 = 'lorachat:v2:';

  /// With the signing key as well (PROTOCOL.md §5.13).
  static const _prefix3 = 'lorachat:v3:';

  /// The scanner ignores the same code for this long (cameras report it
  /// ~10x/s), then lets it be scanned again.
  static const repeatScanAfter = Duration(seconds: 3);

  static String encode(
    Uint8List publicKey, {
    Uint8List? signKey,
    Uint8List? profileCode,
  }) {
    String b64(Uint8List b) => base64Url.encode(b).replaceAll('=', '');
    if (profileCode == null) return _prefix + b64(publicKey);
    return signKey == null
        ? '$_prefix2${b64(publicKey)}:${b64(profileCode)}'
        : '$_prefix3${b64(publicKey)}:${b64(signKey)}:${b64(profileCode)}';
  }

  /// The keys and profile code (null in an older code that lacks them), or
  /// null if [text] isn't a LoRaChat code.
  static ({Uint8List publicKey, Uint8List? signKey, Uint8List? profileCode})?
  read(String text) {
    final t = text.trim();
    final v3 = t.startsWith(_prefix3);
    if (!v3 && !t.startsWith(_prefix2)) {
      final key = _key(t, _prefix);
      return key == null
          ? null
          : (publicKey: key, signKey: null, profileCode: null);
    }
    final parts = t.substring(_prefix2.length).split(':');
    if (parts.length != (v3 ? 3 : 2) || parts.last.length != 11) return null;
    final key = _key(parts.first, '');
    final signKey = v3 ? _key(parts[1], '') : null;
    if (key == null || (v3 && signKey == null)) return null;
    try {
      final code = base64Url.decode('${parts.last}=');
      return code.length == 8
          ? (
              publicKey: key,
              signKey: signKey,
              profileCode: Uint8List.fromList(code),
            )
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
