import 'dart:convert';
import 'dart:typed_data';

import 'package:bip340/bip340.dart' as bip340;

import '../crypto/mesh_crypto.dart';

/// LoRaChat's own kind of note (PROTOCOL.md §8.2).
const int netKind = 4117;

/// Base64 of the nonce and the sealed text.
const int netContentLength = 312;

/// One note on a Nostr relay.
class NostrEvent {
  const NostrEvent({
    required this.id,
    required this.box,
    required this.content,
    required this.json,
  });

  final String id;

  /// The mailbox it is in, 64 hex characters.
  final String box;
  final String content;
  final Map<String, Object?> json;

  static final _hex64 = RegExp(r'^[0-9a-f]{64}$');

  static String _hex(List<int> b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  /// Signs a note with [secret], which must be new and is never used again.
  static NostrEvent make({
    required Uint8List box,
    required String content,
    required int at,
    required int keepS,
    required Uint8List secret,
    required Uint8List aux,
  }) {
    final key = _hex(secret);
    final pubkey = bip340.getPublicKey(key);
    final boxHex = _hex(box);
    final tags = [
      ['t', boxHex],
      ['expiration', '${at + keepS}'],
    ];
    final id = _hex(
      MeshCrypto.sha256(
        utf8.encode(jsonEncode([0, pubkey, at, netKind, tags, content])),
      ),
    );
    return NostrEvent(
      id: id,
      box: boxHex,
      content: content,
      json: {
        'id': id,
        'pubkey': pubkey,
        'created_at': at,
        'kind': netKind,
        'tags': tags,
        'content': content,
        'sig': bip340.sign(key, id, _hex(aux)),
      },
    );
  }

  /// What a relay sent, or null if it isn't a note of ours. The signature
  /// isn't checked: only the seal says who can have written it.
  static NostrEvent? read(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final {'id': id, 'kind': kind, 'content': content, 'tags': tags} = {
      'id': json['id'],
      'kind': json['kind'],
      'content': json['content'],
      'tags': json['tags'],
    };
    if (id is! String ||
        !_hex64.hasMatch(id) ||
        kind != netKind ||
        content is! String ||
        content.length != netContentLength ||
        tags is! List) {
      return null;
    }
    for (final t in tags) {
      if (t case ['t', final String box] when _hex64.hasMatch(box)) {
        return NostrEvent(id: id, box: box, content: content, json: json);
      }
    }
    return null;
  }
}
