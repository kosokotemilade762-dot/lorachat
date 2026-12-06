import 'dart:convert';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../chat/models.dart';
import 'chat_repository.dart';

/// SQLite chat history on the phone (sqflite). Tests use sqflite_common_ffi.
class SqliteChatRepository implements ChatRepository {
  SqliteChatRepository._(this._db);
  final Database _db;

  static const _version = 4;

  static Future<SqliteChatRepository> open({
    DatabaseFactory? factory,
    String? path,
  }) async {
    final f = factory ?? databaseFactory;
    final dbPath = path ?? p.join(await f.getDatabasesPath(), 'lorachat.db');
    final db = await f.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: _version,
        onCreate: _create,
        onUpgrade: _upgrade,
      ),
    );
    return SqliteChatRepository._(db);
  }

  static Future<void> _create(Database db, int version) async {
    await db.execute('''
      CREATE TABLE conversations(
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL,
        room_tag INTEGER, peer_user_id INTEGER, unread INTEGER NOT NULL,
        joined INTEGER NOT NULL, protected_room INTEGER NOT NULL)''');
    await db.execute('''
      CREATE TABLE messages(
        conversation_id TEXT NOT NULL, sender_user_id INTEGER NOT NULL, msg_id INTEGER NOT NULL,
        text TEXT NOT NULL, outgoing INTEGER NOT NULL, at_ms INTEGER NOT NULL,
        sender_name TEXT NOT NULL, status TEXT NOT NULL, rssi INTEGER,
        reply_to INTEGER, reactions TEXT, location TEXT,
        PRIMARY KEY(conversation_id, sender_user_id, msg_id))''');
    await db.execute(
      'CREATE INDEX messages_by_conv ON messages(conversation_id, at_ms)',
    );
    await db.execute('''
      CREATE TABLE peers(
        user_id INTEGER PRIMARY KEY, nickname TEXT NOT NULL, node_id INTEGER NOT NULL,
        public_key BLOB NOT NULL, last_seen_ms INTEGER NOT NULL, rssi INTEGER,
        verified INTEGER NOT NULL DEFAULT 0, key_changed_from INTEGER)''');
    await db.execute(
      'CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
  }

  /// v1 (Phase 5) -> v2 (Phase 6): contact verification + key-change warning.
  static Future<void> _upgrade(Database db, int from, int to) async {
    if (from < 2) {
      await db.execute(
        'ALTER TABLE peers ADD COLUMN verified INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute('ALTER TABLE peers ADD COLUMN key_changed_from INTEGER');
    }
    if (from < 3) {
      // v3 (Phase 6b): replies and reactions.
      await db.execute('ALTER TABLE messages ADD COLUMN reply_to INTEGER');
      await db.execute('ALTER TABLE messages ADD COLUMN reactions TEXT');
    }
    if (from < 4) {
      // v4 (Phase 6c): shared locations and SOS, as JSON.
      await db.execute('ALTER TABLE messages ADD COLUMN location TEXT');
    }
  }

  /// Reactions as "userId:reaction,userId:reaction" (null when none).
  static String? _encodeReactions(Map<int, int> r) =>
      r.isEmpty ? null : r.entries.map((e) => '${e.key}:${e.value}').join(',');

  static Map<int, int> _decodeReactions(String? s) {
    final out = <int, int>{};
    if (s == null || s.isEmpty) return out;
    for (final part in s.split(',')) {
      final kv = part.split(':');
      final k = kv.length == 2 ? int.tryParse(kv[0]) : null;
      final v = kv.length == 2 ? int.tryParse(kv[1]) : null;
      if (k != null && v != null) out[k] = v;
    }
    return out;
  }

  @override
  Future<StoredData> load() async {
    final convs = <Conversation>[];
    for (final r in await _db.query('conversations')) {
      final c = r['kind'] == 'room'
          ? Conversation.room(
              id: r['id'] as String,
              title: r['title'] as String,
              roomTag: r['room_tag'] as int,
              joined: r['joined'] == 1,
              protectedRoom: r['protected_room'] == 1,
            )
          : Conversation.direct(
              id: r['id'] as String,
              title: r['title'] as String,
              peerUserId: r['peer_user_id'] as int,
            );
      c.unread = r['unread'] as int;
      final rows = await _db.query(
        'messages',
        where: 'conversation_id = ?',
        whereArgs: [c.id],
        orderBy: 'at_ms ASC',
      );
      c.messages.addAll(rows.map(_message));
      convs.add(c);
    }
    final peers = (await _db.query('peers'))
        .map(
          (r) => Peer(
            userId: r['user_id'] as int,
            nickname: r['nickname'] as String,
            nodeId: r['node_id'] as int,
            publicKey: Uint8List.fromList(r['public_key'] as List<int>),
            lastSeen: DateTime.fromMillisecondsSinceEpoch(
              r['last_seen_ms'] as int,
            ),
            rssi: r['rssi'] as int?,
            verified: r['verified'] == 1,
            keyChangedFrom: r['key_changed_from'] as int?,
          ),
        )
        .toList();
    final settings = {
      for (final r in await _db.query('settings'))
        r['key'] as String: r['value'] as String,
    };
    return StoredData(conversations: convs, peers: peers, settings: settings);
  }

  static ChatMessage _message(Map<String, Object?> r) => ChatMessage(
    msgId: r['msg_id'] as int,
    text: r['text'] as String,
    outgoing: r['outgoing'] == 1,
    at: DateTime.fromMillisecondsSinceEpoch(r['at_ms'] as int),
    senderUserId: r['sender_user_id'] as int,
    senderName: r['sender_name'] as String,
    status: DeliveryStatus.values.byName(r['status'] as String),
    rssi: r['rssi'] as int?,
    replyTo: r['reply_to'] as int?,
    reactions: _decodeReactions(r['reactions'] as String?),
    location: _decodeLocation(r['location'] as String?),
  );

  static SharedLocation? _decodeLocation(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      return SharedLocation.fromJson(
        (jsonDecode(s) as Map).cast<String, Object?>(),
      );
    } catch (_) {
      return null; // unreadable: show the message without its location
    }
  }

  @override
  Future<void> upsertConversation(Conversation c) =>
      _db.insert('conversations', {
        'id': c.id,
        'kind': c.kind.name == 'room' ? 'room' : 'direct',
        'title': c.title,
        'room_tag': c.roomTag,
        'peer_user_id': c.peerUserId,
        'unread': c.unread,
        'joined': c.joined ? 1 : 0,
        'protected_room': c.protectedRoom ? 1 : 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> deleteConversation(String id) async {
    await _db.delete('messages', where: 'conversation_id = ?', whereArgs: [id]);
    await _db.delete('conversations', where: 'id = ?', whereArgs: [id]);
  }

  @override
  Future<void> upsertMessage(String conversationId, ChatMessage m) =>
      _db.insert('messages', {
        'conversation_id': conversationId,
        'sender_user_id': m.senderUserId,
        'msg_id': m.msgId,
        'text': m.text,
        'outgoing': m.outgoing ? 1 : 0,
        'at_ms': m.at.millisecondsSinceEpoch,
        'sender_name': m.senderName,
        'status': m.status.name,
        'rssi': m.rssi,
        'reply_to': m.replyTo,
        'reactions': _encodeReactions(m.reactions),
        'location': m.location == null
            ? null
            : jsonEncode(m.location!.toJson()),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> deleteMessage(String conversationId, ChatMessage m) =>
      _db.delete(
        'messages',
        where: 'conversation_id = ? AND sender_user_id = ? AND msg_id = ?',
        whereArgs: [conversationId, m.senderUserId, m.msgId],
      );

  @override
  Future<void> upsertPeer(Peer peer) => _db.insert('peers', {
    'user_id': peer.userId,
    'nickname': peer.nickname,
    'node_id': peer.nodeId,
    'public_key': peer.publicKey,
    'last_seen_ms': peer.lastSeen.millisecondsSinceEpoch,
    'rssi': peer.rssi,
    'verified': peer.verified ? 1 : 0,
    'key_changed_from': peer.keyChangedFrom,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> setSetting(String key, String value) => _db.insert('settings', {
    'key': key,
    'value': value,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> close() => _db.close();
}
