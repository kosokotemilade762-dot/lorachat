import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_sqlcipher/sqflite.dart' as cipher;
import 'package:sqflite_sqlcipher/sqlite_api.dart';

import '../chat/models.dart';
import '../link/couriers.dart';
import '../protocol/image_payloads.dart';
import 'chat_repository.dart';

/// SQLite chat history on the phone. On the phone the whole file is encrypted
/// with SQLCipher ([openEncrypted], DECISIONS #65); tests use plain SQLite
/// via sqflite_common_ffi ([open]).
class SqliteChatRepository implements ChatRepository {
  SqliteChatRepository._(this._db, {this.plaintextOnDisk = false});
  final Database _db;

  @override
  final bool plaintextOnDisk;

  static const _version = 12;

  /// The old, unencrypted file (before DECISIONS #65).
  static const plainFileName = 'lorachat.db';

  /// The SQLCipher-encrypted file.
  static const encryptedFileName = 'lorachat_secure.db';

  static OpenDatabaseOptions _options({String? password}) =>
      SqlCipherOpenDatabaseOptions(
        version: _version,
        onCreate: _create,
        onUpgrade: _upgrade,
        onConfigure: _configure,
        password: password,
      );

  /// Deleted rows are overwritten, not just unlinked (DECISIONS #89).
  /// rawQuery because this PRAGMA answers with a row.
  static Future<void> _configure(Database db) async {
    await db.rawQuery('PRAGMA secure_delete = ON');
  }

  /// A plain (unencrypted) database: tests, and the fallback in [openEncrypted].
  static Future<SqliteChatRepository> open({
    DatabaseFactory? factory,
    String? path,
  }) async {
    final f = factory ?? cipher.databaseFactory;
    final dbPath = path ?? p.join(await f.getDatabasesPath(), plainFileName);
    final db = await f.openDatabase(dbPath, options: _options());
    return SqliteChatRepository._(db, plaintextOnDisk: true);
  }

  /// The phone's database, encrypted with [password] (a random key kept in
  /// secure storage, see DatabaseKey). The first start after the update
  /// copies the old plaintext file into the encrypted one and deletes it.
  static Future<SqliteChatRepository> openEncrypted(String password) async {
    final f = cipher.databaseFactory;
    final dir = await f.getDatabasesPath();
    final plain = p.join(dir, plainFileName);
    final enc = p.join(dir, encryptedFileName);

    if (await f.databaseExists(plain)) {
      final tmp = '$enc.new';
      try {
        // Both files are only here if an earlier start was cut off: the copy
        // counts as done only if everything is in it.
        if (!await f.databaseExists(enc) ||
            !await isFullCopy(f, plain, enc, password)) {
          await f.deleteDatabase(tmp);
          await encryptCopy(f, plain, tmp, password);
          if (!await isFullCopy(f, plain, tmp, password)) {
            throw StateError('the encrypted copy is incomplete');
          }
          await f.deleteDatabase(enc);
          await File(tmp).rename(enc);
        }
        await f.deleteDatabase(plain);
      } catch (e) {
        // Couldn't convert: keep the history readable for now and try again
        // at the next start, rather than lose it.
        debugPrint('Database encryption failed, using the old file: $e');
        await f.deleteDatabase(tmp);
        return open(factory: f, path: plain);
      }
    }

    try {
      return SqliteChatRepository._(
        await f.openDatabase(enc, options: _options(password: password)),
      );
    } on DatabaseException catch (e) {
      if (!isWrongKey(e)) rethrow;
      // The key is gone (e.g. secure storage was wiped): the file can never
      // be read again. Start a fresh history instead of failing to start.
      debugPrint('Encrypted database unreadable, starting fresh: $e');
      await f.deleteDatabase(enc);
      return SqliteChatRepository._(
        await f.openDatabase(enc, options: _options(password: password)),
      );
    }
  }

  /// True if the encrypted database at [encPath] opens and has every table of
  /// the plaintext one, with the same version and number of rows.
  @visibleForTesting
  static Future<bool> isFullCopy(
    DatabaseFactory f,
    String plainPath,
    String encPath,
    String password,
  ) async {
    Future<Map<String, int>> count(String path, String? key) async {
      final db = await f.openDatabase(
        path,
        options: SqlCipherOpenDatabaseOptions(
          password: key,
          singleInstance: false,
        ),
      );
      try {
        final version = await db.rawQuery('PRAGMA user_version');
        final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata'",
        );
        final out = {'': version.first.values.first as int};
        for (final t in tables) {
          final name = t['name'] as String;
          final n = await db.rawQuery('SELECT COUNT(*) FROM "$name"');
          out[name] = n.first.values.first as int;
        }
        return out;
      } finally {
        await db.close();
      }
    }

    try {
      return mapEquals(
        await count(plainPath, ''),
        await count(encPath, password),
      );
    } on DatabaseException {
      return false; // unreadable: not a copy
    }
  }

  /// SQLCipher's "wrong key" error ("file is not a database", code 26).
  @visibleForTesting
  static bool isWrongKey(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('not a database') ||
        s.contains('password') ||
        s.contains('(code 26)');
  }

  /// Copies the plaintext database at [plainPath] into a new database at
  /// [encPath] encrypted with [password] (SQLCipher's `sqlcipher_export`),
  /// keeping the schema version.
  @visibleForTesting
  static Future<void> encryptCopy(
    DatabaseFactory f,
    String plainPath,
    String encPath,
    String password,
  ) async {
    // No version: opening must not run onCreate/onUpgrade on the old file.
    final db = await f.openDatabase(
      plainPath,
      options: SqlCipherOpenDatabaseOptions(password: ''),
    );
    try {
      final version =
          (await db.rawQuery('PRAGMA user_version')).first.values.first as int;
      // Literals, as in SQLCipher's documentation ('' escapes a quote).
      String lit(String v) => "'${v.replaceAll("'", "''")}'";
      await db.execute(
        'ATTACH DATABASE ${lit(encPath)} AS secure KEY ${lit(password)}',
      );
      await db.rawQuery("SELECT sqlcipher_export('secure')");
      await db.execute('PRAGMA secure.user_version = $version');
      await db.execute('DETACH DATABASE secure');
    } finally {
      await db.close();
    }
  }

  static Future<void> _create(Database db, int version) async {
    await db.execute('''
      CREATE TABLE conversations(
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL,
        room_tag INTEGER, peer_user_id INTEGER, unread INTEGER NOT NULL,
        joined INTEGER NOT NULL, protected_room INTEGER NOT NULL,
        extra TEXT)''');
    await db.execute('''
      CREATE TABLE messages(
        conversation_id TEXT NOT NULL, sender_user_id INTEGER NOT NULL, msg_id INTEGER NOT NULL,
        text TEXT NOT NULL, outgoing INTEGER NOT NULL, at_ms INTEGER NOT NULL,
        sender_name TEXT NOT NULL, status TEXT NOT NULL, rssi INTEGER,
        reply_to INTEGER, reactions TEXT, location TEXT,
        image_offer BLOB, image_bytes BLOB,
        sent_at_ms INTEGER, heard_by INTEGER NOT NULL DEFAULT 0,
        urgent INTEGER NOT NULL DEFAULT 0,
        extra TEXT,
        PRIMARY KEY(conversation_id, sender_user_id, msg_id))''');
    await db.execute(
      'CREATE INDEX messages_by_conv ON messages(conversation_id, at_ms)',
    );
    await db.execute('''
      CREATE TABLE peers(
        user_id INTEGER PRIMARY KEY, nickname TEXT NOT NULL, node_id INTEGER NOT NULL,
        public_key BLOB NOT NULL, last_seen_ms INTEGER NOT NULL, rssi INTEGER,
        verified INTEGER NOT NULL DEFAULT 0, key_changed_from INTEGER,
        extra TEXT)''');
    await db.execute(
      'CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    await _createV8Tables(db);
    await _createV9Tables(db);
    await _createV11Tables(db);
    await _createV12Tables(db);
  }

  static Future<void> _createV12Tables(Database db) async {
    const key =
        'conversation_id TEXT NOT NULL, sender_user_id INTEGER NOT NULL, msg_id INTEGER NOT NULL';
    await db.execute(
      'CREATE TABLE IF NOT EXISTS photos($key, info BLOB NOT NULL, state TEXT NOT NULL, told INTEGER NOT NULL, PRIMARY KEY(conversation_id, sender_user_id, msg_id))',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS photo_data($key, block INTEGER NOT NULL, data BLOB NOT NULL, PRIMARY KEY(conversation_id, sender_user_id, msg_id, block))',
    );
  }

  static Future<void> _createV11Tables(Database db) => db.execute(
    'CREATE TABLE IF NOT EXISTS recent(room TEXT NOT NULL, msg_id INTEGER NOT NULL, heard_ms INTEGER NOT NULL, from_board INTEGER NOT NULL, frame BLOB NOT NULL, PRIMARY KEY(room, msg_id))',
  );

  static Future<void> _createV9Tables(Database db) => db.execute(
    'CREATE TABLE IF NOT EXISTS carried(key TEXT PRIMARY KEY, frame BLOB NOT NULL, at_ms INTEGER NOT NULL, board_tries INTEGER NOT NULL, heard_tries INTEGER NOT NULL)',
  );

  static Future<void> _createV8Tables(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS deleted_messages(key TEXT PRIMARY KEY, at_ms INTEGER NOT NULL)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS blobs(key TEXT PRIMARY KEY, data BLOB NOT NULL)',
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
    if (from < 5) {
      // v5: thumbnails in DMs (DECISIONS #67): the offer plaintext, and the
      // image once it's complete.
      await db.execute('ALTER TABLE messages ADD COLUMN image_offer BLOB');
      await db.execute('ALTER TABLE messages ADD COLUMN image_bytes BLOB');
    }
    if (from < 6) {
      // v6 (fix 4, DECISIONS #76): the sender's send time, room ACK count.
      await db.execute('ALTER TABLE messages ADD COLUMN sent_at_ms INTEGER');
      await db.execute(
        'ALTER TABLE messages ADD COLUMN heard_by INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (from < 7) {
      // v7 (fix 10, DECISIONS #79): urgent messages.
      await db.execute(
        'ALTER TABLE messages ADD COLUMN urgent INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (from < 8) {
      // v8 (DECISIONS #89): newer fields live in one JSON column per table,
      // so adding one doesn't need another migration.
      for (final t in ['conversations', 'messages', 'peers']) {
        final cols = await db.rawQuery('PRAGMA table_info($t)');
        if (cols.any((c) => c['name'] == 'extra')) continue;
        await db.execute('ALTER TABLE $t ADD COLUMN extra TEXT');
      }
      await _createV8Tables(db);
    }
    if (from < 9) {
      // v9 (DECISIONS #118): sealed DMs carried for other people.
      await _createV9Tables(db);
    }
    if (from == 9) {
      // v10: test builds of v9 had no try counters. What was carried only
      // lasts a day, so start over.
      await db.execute('DROP TABLE IF EXISTS carried');
      await _createV9Tables(db);
    }
    if (from < 11) {
      // v11 (DECISIONS #129): sealed group messages of the last 6 hours.
      await _createV11Tables(db);
    }
    if (from < 12) {
      // v12 (DECISIONS #133): full photos.
      await _createV12Tables(db);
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
      c.applyExtra(r['extra'] as String?);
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
          )..applyExtra(r['extra'] as String?),
        )
        .toList();
    final settings = {
      for (final r in await _db.query('settings'))
        r['key'] as String: r['value'] as String,
    };
    final deleted = {
      for (final r in await _db.query('deleted_messages'))
        r['key'] as String: DateTime.fromMillisecondsSinceEpoch(
          r['at_ms'] as int,
        ),
    };
    final blobs = {
      for (final r in await _db.query('blobs'))
        r['key'] as String: Uint8List.fromList(r['data'] as List<int>),
    };
    final carried = [
      for (final r in await _db.query('carried', orderBy: 'at_ms ASC'))
        (
          frame: Uint8List.fromList(r['frame'] as List<int>),
          at: DateTime.fromMillisecondsSinceEpoch(r['at_ms'] as int),
          boardTries: r['board_tries'] as int,
          heardTries: r['heard_tries'] as int,
        ),
    ];
    final recent = [
      for (final r in await _db.query('recent', orderBy: 'heard_ms ASC'))
        KeptFrame(
          room: r['room'] as String,
          msgId: r['msg_id'] as int,
          heardAt: DateTime.fromMillisecondsSinceEpoch(r['heard_ms'] as int),
          fromBoard: r['from_board'] == 1,
          frame: Uint8List.fromList(r['frame'] as List<int>),
        ),
    ];
    final blocks = <(String, int, int), Set<int>>{};
    for (final r in await _db.query(
      'photo_data',
      columns: ['conversation_id', 'sender_user_id', 'msg_id', 'block'],
      where: 'block >= 0',
    )) {
      (blocks[_photoKey(r)] ??= {}).add(r['block'] as int);
    }
    final photos = [
      for (final r in await _db.query('photos'))
        SavedPhoto(
          conversationId: r['conversation_id'] as String,
          sender: r['sender_user_id'] as int,
          msgId: r['msg_id'] as int,
          info: Uint8List.fromList(r['info'] as List<int>),
          state: PhotoState.values.byName(r['state'] as String),
          told: r['told'] == 1,
          blocks: blocks[_photoKey(r)] ?? {},
        ),
    ];
    return StoredData(
      photos: photos,
      recent: recent,
      blobs: blobs,
      carried: carried,
      conversations: convs,
      peers: peers,
      settings: settings,
      deleted: deleted,
    );
  }

  static ChatMessage _message(Map<String, Object?> r) {
    final x = ChatMessage.decodeExtra(r['extra'] as String?);
    return ChatMessage(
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
    image: _decodeImage(r['image_offer'], r['image_bytes'], near: x.imageNear),
    sentAt: r['sent_at_ms'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(r['sent_at_ms'] as int),
    heardBy: (r['heard_by'] as int?) ?? 0,
    urgent: r['urgent'] == 1,
    effect: x.effect,
    effectSeen: x.effectSeen,
    timer: x.timer,
    readAt: x.readAt,
    poll: x.poll,
    notice: x.notice,
    otherBoard: x.otherBoard,
    missedFrom: x.missedFrom,
    copied: x.copied,
    carriedBy: x.carriedBy,
    onNet: x.onNet,
  );
  }

  /// A thumbnail from its stored offer (null when missing or unreadable).
  /// Without the bytes it comes back as "tap to load".
  static SharedImage? _decodeImage(
    Object? offer,
    Object? bytes, {
    required bool near,
  }) {
    if (offer is! List<int>) return null;
    try {
      final inner = ImageOfferInner.decode(Uint8List.fromList(offer));
      return SharedImage(
        offer: Uint8List.fromList(offer),
        width: inner.width,
        height: inner.height,
        size: inner.size,
        chunks: inner.chunks,
        bytes: bytes is List<int> ? Uint8List.fromList(bytes) : null,
        near: near,
      );
    } catch (_) {
      return null;
    }
  }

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
  Future<void> saveCarried(String key, SavedCarried c) =>
      _db.insert('carried', {
        'key': key,
        'frame': c.frame,
        'at_ms': c.at.millisecondsSinceEpoch,
        'board_tries': c.boardTries,
        'heard_tries': c.heardTries,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> removeCarried(String key) =>
      _db.delete('carried', where: 'key = ?', whereArgs: [key]);

  @override
  Future<void> forgetCarriedBefore(DateTime cutoff) => _db.delete(
    'carried',
    where: 'at_ms < ?',
    whereArgs: [cutoff.millisecondsSinceEpoch],
  );

  static (String, int, int) _photoKey(Map<String, Object?> r) => (
    r['conversation_id'] as String,
    r['sender_user_id'] as int,
    r['msg_id'] as int,
  );

  static const _oneMessage =
      'conversation_id = ? AND sender_user_id = ? AND msg_id = ?';

  @override
  Future<void> savePhoto(SavedPhoto p, {Uint8List? data}) =>
      _db.transaction((t) async {
        await t.insert('photos', {
          'conversation_id': p.conversationId,
          'sender_user_id': p.sender,
          'msg_id': p.msgId,
          'info': p.info,
          'state': p.state.name,
          'told': p.told ? 1 : 0,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (data == null) return;
        await t.delete(
          'photo_data',
          where: _oneMessage,
          whereArgs: [p.conversationId, p.sender, p.msgId],
        );
        if (data.isEmpty) return;
        await t.insert('photo_data', {
          'conversation_id': p.conversationId,
          'sender_user_id': p.sender,
          'msg_id': p.msgId,
          'block': -1,
          'data': data,
        });
      });

  @override
  Future<void> savePhotoBlock(
    String conversationId,
    int sender,
    int msgId,
    int block,
    Uint8List data,
  ) => _db.insert('photo_data', {
    'conversation_id': conversationId,
    'sender_user_id': sender,
    'msg_id': msgId,
    'block': block,
    'data': data,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<Uint8List?> loadPhoto(
    String conversationId,
    int sender,
    int msgId, {
    bool blocks = false,
  }) async {
    final rows = await _db.query(
      'photo_data',
      columns: ['data'],
      where: '$_oneMessage AND block ${blocks ? '>= 0' : '= -1'}',
      whereArgs: [conversationId, sender, msgId],
      orderBy: 'block ASC',
    );
    if (rows.isEmpty) return null;
    final out = BytesBuilder();
    for (final r in rows) {
      out.add(r['data'] as List<int>);
    }
    return out.toBytes();
  }

  @override
  Future<void> saveRecent(KeptFrame k) => _db.insert('recent', {
    'room': k.room,
    'msg_id': k.msgId,
    'heard_ms': k.heardAt.millisecondsSinceEpoch,
    'from_board': k.fromBoard ? 1 : 0,
    'frame': k.frame,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> forgetRecent(KeptFrame k) => _db.delete(
    'recent',
    where: 'room = ? AND msg_id = ?',
    whereArgs: [k.room, k.msgId],
  );

  @override
  Future<void> forgetRecentBefore(DateTime cutoff) => _db.delete(
    'recent',
    where: 'heard_ms < ?',
    whereArgs: [cutoff.millisecondsSinceEpoch],
  );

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
        'extra': c.encodeExtra(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> deleteConversation(String id) => _db.transaction((t) async {
    await t.delete('recent', where: 'room = ?', whereArgs: [id]);
    for (final table in ['messages', 'photos', 'photo_data']) {
      await t.delete(table, where: 'conversation_id = ?', whereArgs: [id]);
    }
    await t.delete('conversations', where: 'id = ?', whereArgs: [id]);
  });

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
        'image_offer': m.image?.offer,
        'image_bytes': m.image?.state == ImageState.complete
            ? m.image!.bytes
            : null,
        'sent_at_ms': m.sentAt?.millisecondsSinceEpoch,
        'heard_by': m.heardBy,
        'urgent': m.urgent ? 1 : 0,
        'extra': m.encodeExtra(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> deleteMessage(String conversationId, ChatMessage m) =>
      _db.transaction((t) async {
        for (final table in ['messages', 'photos', 'photo_data']) {
          await t.delete(
            table,
            where: _oneMessage,
            whereArgs: [conversationId, m.senderUserId, m.msgId],
          );
        }
      });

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
    'extra': peer.encodeExtra(),
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> deletePeer(int userId) =>
      _db.delete('peers', where: 'user_id = ?', whereArgs: [userId]);

  @override
  Future<void> setSetting(String key, String value) => _db.insert('settings', {
    'key': key,
    'value': value,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> addDeleted(String key, DateTime at) =>
      _db.insert('deleted_messages', {
        'key': key,
        'at_ms': at.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> forgetDeletedBefore(DateTime cutoff) => _db.delete(
    'deleted_messages',
    where: 'at_ms < ?',
    whereArgs: [cutoff.millisecondsSinceEpoch],
  );

  @override
  Future<void> setBlob(String key, Uint8List? data) => data == null
      ? _db.delete('blobs', where: 'key = ?', whereArgs: [key])
      : _db.insert('blobs', {
          'key': key,
          'data': data,
        }, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> close() => _db.close();
}
