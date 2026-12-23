import 'dart:convert';

String? encodeExtraJson(Map<String, Object?> j) => j.isEmpty ? null : jsonEncode(j);

Map<String, Object?> decodeExtraJson(String? s) {
  if (s == null || s.isEmpty) return const {};
  try {
    return (jsonDecode(s) as Map).cast<String, Object?>();
  } catch (_) {
    return const {}; // unreadable: treat as not set
  }
}
