import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/link/couriers.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/protocol/image_payloads.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/database_key.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/storage/sqlite_chat_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

ChatMessage msg(
  int id, {
  bool outgoing = true,
  DeliveryStatus s = DeliveryStatus.queued,
}) => ChatMessage(
  msgId: id,
  text: 'msg $id ✓',
  outgoing: outgoing,
  at: DateTime.fromMillisecondsSinceEpoch(1762560000000 + id * 1000),
  senderUserId: outgoing ? 1 : 2,
  senderName: outgoing ? 'You' : 'Ada',
  status: s,
  rssi: outgoing ? null : -90,
);

Future<void> roundTrip(ChatRepository repo) async {
  final store = ChatStore(
    me: const LocalUser(userId: 1, nickname: 'You'),
    repo: repo,
  );
  store.ensureRoom(
    'room:#crew',
    '#crew',
    2027,
    joined: true,
    protectedRoom: true,
  );
  store.addMessage('room:#crew', msg(1, s: DeliveryStatus.transmitted));
  store.addMessage(
    'room:#crew',
    msg(2, outgoing: false, s: DeliveryStatus.delivered),
  );
  store.upsertPeer(
    Peer(
      userId: 2,
      nickname: 'Ada',
      nodeId: 0x2E11,
      publicKey: Uint8List.fromList(List.filled(32, 7)),
      lastSeen: DateTime.fromMillisecondsSinceEpoch(1762560000000),
    ),
  );
  store.upsertPeer(
    Peer(
      userId: 5,
      nickname: 'Ada',
      nodeId: 0x2E11,
      publicKey: Uint8List.fromList(List.filled(32, 8)),
      lastSeen: DateTime.fromMillisecondsSinceEpoch(1762560000000),
      keyChangedFrom: 2,
    ),
  );
  store.setVerified(2, true);
  final dm = store.ensureDirect(store.peer(2)!);
  store.addMessage(dm.id, msg(3)); // still queued when the "app closes"
  store.addMessage(
    dm.id,
    msg(4, s: DeliveryStatus.transmitted),
  ); // waiting for ACK
  store.setStatus(1, DeliveryStatus.transmitted);
  await repo.setSetting('nickname', 'You');
  await store.flush();

  final data = await repo.load();
  final again = ChatStore(
    me: const LocalUser(userId: 1, nickname: 'You'),
    repo: repo,
  )..hydrate(data);
  final crew = again.conversation('room:#crew')!;
  expect(crew.protectedRoom, isTrue);
  expect(crew.joined, isTrue);
  expect(crew.roomTag, 2027);
  expect(crew.unread, 1);
  expect(crew.messages.map((m) => m.text), ['msg 1 ✓', 'msg 2 ✓']);
  expect(crew.messages.last.rssi, -90);
  expect(again.peer(2)!.nickname, 'Ada');
  expect(again.peer(2)!.publicKey, List.filled(32, 7));
  expect(again.peer(2)!.verified, isTrue);
  expect(again.peer(2)!.keyChangedFrom, isNull);
  expect(again.peer(5)!.verified, isFalse);
  expect(again.peer(5)!.keyChangedFrom, 2);
  final dmAgain = again.conversation(dm.id)!.messages;
  expect(dmAgain.map((m) => m.status), [
    DeliveryStatus.failed,
    DeliveryStatus.failed,
  ]);
  expect(
    crew.messages.first.status,
    DeliveryStatus.transmitted,
  ); // rooms keep "sent"
  expect(data.settings['nickname'], 'You');

  final noon = DateTime(2026, 12, 27, 12);
  for (var i = 0; i < 3; i++) {
    await repo.saveCarried('c$i', sealed(20, noon.add(Duration(hours: i))));
  }
  await repo.saveCarried('c1', sealed(21, noon.add(const Duration(hours: 1))));
  await repo.removeCarried('c2');
  await repo.forgetCarriedBefore(noon.add(const Duration(minutes: 1)));
  final c = (await repo.load()).carried.single;
  expect(c.frame, hasLength(21));
  expect(c.at, noon.add(const Duration(hours: 1)));
  expect((c.boardTries, c.heardTries), (2, 4));

  final kept = [
    for (var i = 0; i < 3; i++)
      KeptFrame(
        room: i == 2 ? 'room:#other' : 'room:#crew',
        msgId: 0xFFFFFFF0 + i,
        heardAt: noon.add(Duration(hours: i)),
        fromBoard: i == 1,
        frame: Uint8List.fromList([i, 2, 3]),
      ),
  ];
  for (final k in kept) {
    await repo.saveRecent(k);
  }
  await repo.saveRecent(kept[1].withoutFrame());
  await repo.forgetRecentBefore(noon.add(const Duration(minutes: 1)));
  final [mine, other] = (await repo.load()).recent;
  expect([mine.room, mine.msgId], ['room:#crew', 0xFFFFFFF1]);
  expect([mine.heardAt, mine.fromBoard], [kept[1].heardAt, true]);
  expect([mine.canPassOn, other.frame], [false, kept[2].frame]);

  const dmId = 'dm:2';
  SavedPhoto photo(PhotoState s) => SavedPhoto(
    conversationId: dmId,
    sender: 1,
    msgId: 3,
    info: Uint8List(35),
    state: s,
    told: true,
  );
  await repo.savePhoto(photo(PhotoState.waiting));
  await repo.savePhotoBlock(dmId, 1, 3, 1, Uint8List.fromList([3, 4]));
  await repo.savePhotoBlock(dmId, 1, 3, 0, Uint8List.fromList([1, 2]));
  final saved = (await repo.load()).photos.single;
  expect([saved.state, saved.told, saved.sender], [PhotoState.waiting, true, 1]);
  expect(saved.blocks, {0, 1});
  expect(await repo.loadPhoto(dmId, 1, 3), isNull);
  expect(await repo.loadPhoto(dmId, 1, 3, blocks: true), [1, 2, 3, 4]);
  await repo.savePhoto(photo(PhotoState.complete), data: Uint8List(9));
  expect((await repo.load()).photos.single.blocks, isEmpty);
  expect(await repo.loadPhoto(dmId, 1, 3), hasLength(9));
  expect(await repo.loadPhoto(dmId, 1, 3, blocks: true), isNull);
  await repo.deleteMessage(dmId, msg(3));
  expect((await repo.load()).photos, isEmpty);
  expect(await repo.loadPhoto(dmId, 1, 3), isNull);

  again.removeConversation('room:#crew');
  await again.flush();
  expect((await repo.load()).recent.single.room, 'room:#other');
  expect(
    (await repo.load()).conversations.map((c) => c.id),
    isNot(contains('room:#crew')),
  );
}

SavedCarried sealed(int bytes, DateTime at) =>
    (frame: Uint8List(bytes), at: at, boardTries: 2, heardTries: 4);

/// What each version of the app added, exactly as it was released.
const _added = <int, List<String>>{
  1: [
    '''CREATE TABLE conversations(
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL,
        room_tag INTEGER, peer_user_id INTEGER, unread INTEGER NOT NULL,
        joined INTEGER NOT NULL, protected_room INTEGER NOT NULL)''',
    '''CREATE TABLE messages(
        conversation_id TEXT NOT NULL, sender_user_id INTEGER NOT NULL, msg_id INTEGER NOT NULL,
        text TEXT NOT NULL, outgoing INTEGER NOT NULL, at_ms INTEGER NOT NULL,
        sender_name TEXT NOT NULL, status TEXT NOT NULL, rssi INTEGER,
        PRIMARY KEY(conversation_id, sender_user_id, msg_id))''',
    'CREATE INDEX messages_by_conv ON messages(conversation_id, at_ms)',
    '''CREATE TABLE peers(
        user_id INTEGER PRIMARY KEY, nickname TEXT NOT NULL, node_id INTEGER NOT NULL,
        public_key BLOB NOT NULL, last_seen_ms INTEGER NOT NULL, rssi INTEGER)''',
    'CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
  ],
  2: [
    'ALTER TABLE peers ADD COLUMN verified INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE peers ADD COLUMN key_changed_from INTEGER',
  ],
  3: [
    'ALTER TABLE messages ADD COLUMN reply_to INTEGER',
    'ALTER TABLE messages ADD COLUMN reactions TEXT',
  ],
  4: ['ALTER TABLE messages ADD COLUMN location TEXT'],
  5: [
    'ALTER TABLE messages ADD COLUMN image_offer BLOB',
    'ALTER TABLE messages ADD COLUMN image_bytes BLOB',
  ],
  6: [
    'ALTER TABLE messages ADD COLUMN sent_at_ms INTEGER',
    'ALTER TABLE messages ADD COLUMN heard_by INTEGER NOT NULL DEFAULT 0',
  ],
  7: ['ALTER TABLE messages ADD COLUMN urgent INTEGER NOT NULL DEFAULT 0'],
  8: [
    'ALTER TABLE messages ADD COLUMN extra TEXT',
    'ALTER TABLE conversations ADD COLUMN extra TEXT',
    'ALTER TABLE peers ADD COLUMN extra TEXT',
    'CREATE TABLE deleted_messages(key TEXT PRIMARY KEY, at_ms INTEGER NOT NULL)',
    'CREATE TABLE blobs(key TEXT PRIMARY KEY, data BLOB NOT NULL)',
  ],
  // Only in test builds.
  9: [
    'CREATE TABLE carried(key TEXT PRIMARY KEY, frame BLOB NOT NULL, at_ms INTEGER NOT NULL)',
    "INSERT INTO carried VALUES('old', x'00', 1)",
  ],
  10: [
    'DROP TABLE carried',
    'CREATE TABLE carried(key TEXT PRIMARY KEY, frame BLOB NOT NULL, at_ms INTEGER NOT NULL, board_tries INTEGER NOT NULL, heard_tries INTEGER NOT NULL)',
  ],
  // Only in test builds.
  11: [
    'CREATE TABLE recent(room TEXT NOT NULL, msg_id INTEGER NOT NULL, heard_ms INTEGER NOT NULL, from_board INTEGER NOT NULL, frame BLOB NOT NULL, PRIMARY KEY(room, msg_id))',
  ],
};

void main() {
  for (var version = 1; version <= 11; version++) {
    test('a real v$version database keeps its chats when it upgrades', () async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('lorachat_old');
      final path = '${dir.path}/lorachat.db';
      final db = await databaseFactoryFfi.openDatabase(path);
      for (var v = 1; v <= version; v++) {
        for (final sql in _added[v]!) {
          await db.execute(sql);
        }
      }
      await db.insert('conversations', {
        'id': 'room:#crew',
        'kind': 'room',
        'title': '#crew',
        'room_tag': 2027,
        'unread': 2,
        'joined': 1,
        'protected_room': 1,
      });
      for (var i = 1; i <= 3; i++) {
        await db.insert('messages', {
          'conversation_id': 'room:#crew',
          'sender_user_id': 2,
          'msg_id': i,
          'text': 'old $i',
          'outgoing': 0,
          'at_ms': 1762560000000 + i,
          'sender_name': 'Ada',
          'status': 'delivered',
          'rssi': -90,
          if (version >= 3) 'reactions': '9:1',
          if (version >= 7) 'urgent': 1,
        });
      }
      await db.insert('peers', {
        'user_id': 2,
        'nickname': 'Ada',
        'node_id': 0x2E11,
        'public_key': Uint8List.fromList(List.filled(32, 7)),
        'last_seen_ms': 1762560000000,
        if (version >= 2) 'verified': 1,
      });
      await db.insert('settings', {'key': 'nickname', 'value': 'Zoë'});
      await db.setVersion(version);
      await db.close();

      // Twice: the upgrade itself, and a normal start after it.
      for (var start = 0; start < 2; start++) {
        final repo = await SqliteChatRepository.open(
          factory: databaseFactoryFfi,
          path: path,
        );
        final data = await repo.load();
        final c = data.conversations.single;
        expect([c.title, c.roomTag, c.unread], ['#crew', 2027, 2]);
        expect(c.messages.map((m) => m.text), ['old 1', 'old 2', 'old 3']);
        expect(c.messages.first.reactions, version >= 3 ? {9: 1} : isEmpty);
        expect(c.messages.first.urgent, version >= 7);
        expect(data.peers.single.publicKey, List.filled(32, 7));
        expect(data.peers.single.verified, version >= 2);
        expect(data.settings['nickname'], 'Zoë');
        expect(data.deleted, isEmpty);
        expect(data.carried, hasLength(start));
        expect(data.recent, hasLength(start));
        expect(data.photos, isEmpty);
        await repo.setBlob('pic:me', Uint8List(3));
        await repo.saveRecent(
          KeptFrame(
            room: 'room:#crew',
            msgId: 1,
            heardAt: DateTime(2026, 12, 30),
            fromBoard: true,
            frame: Uint8List(20),
          ),
        );
        await repo.saveCarried('k', sealed(20, DateTime(2026, 12, 27)));
        await repo.close();
      }
      await dir.delete(recursive: true);
    });
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  test('memory repository round trip', () => roundTrip(MemoryChatRepository()));

  test('database key: made once, then reused (DECISIONS #65)', () async {
    final secrets = MemorySecretStore();
    final a = await DatabaseKey.loadOrCreate(secrets);
    final b = await DatabaseKey.loadOrCreate(secrets);
    expect(a, b);
    expect(a.length, greaterThanOrEqualTo(43)); // 32 random bytes
    expect(a, matches(RegExp(r'^[A-Za-z0-9_-]+$')), reason: 'SQL-safe');
    final other = await DatabaseKey.loadOrCreate(MemorySecretStore());
    expect(other, isNot(a));
  });

  test('SQLCipher wrong-key errors are recognised, others are not', () {
    expect(
      SqliteChatRepository.isWrongKey(
        Exception('DatabaseException(file is not a database (code 26))'),
      ),
      isTrue,
    );
    expect(
      SqliteChatRepository.isWrongKey(
        Exception('DatabaseException(disk I/O error (code 10))'),
      ),
      isFalse,
    );
  });

  test(
    'location extras survive the database (signal, approximate, deleted)',
    () {
      final l = SharedLocation(
        kind: LocationKind.live,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1765000000000),
        rssi: -113,
        approximate: true,
        removed: true,
      );
      final back = SharedLocation.fromJson(l.toJson())!;
      expect(back.rssi, -113);
      expect(back.approximate, isTrue);
      expect(back.removed, isTrue);
      expect(back.point, isNull);
      final plain = SharedLocation.fromJson(
        SharedLocation(kind: LocationKind.pin, updatedAt: l.updatedAt).toJson(),
      )!;
      expect(plain.rssi, isNull);
      expect(plain.approximate, isFalse);
      expect(plain.removed, isFalse);
    },
  );

  test('SQLite repository round trip (same schema as on the phone)', () async {
    sqfliteFfiInit();
    final repo = await SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    await roundTrip(repo);
    await repo.close();
  });

  test('SQLite: a Phase 5 (v1) database upgrades and keeps its peers', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('lorachat_db');
    final path = '${dir.path}/lorachat.db';
    final v1 = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          // The exact Phase 5 schema.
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
              PRIMARY KEY(conversation_id, sender_user_id, msg_id))''');
          await db.execute(
            'CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
          );
          await db.execute(
            '''
            CREATE TABLE peers(
              user_id INTEGER PRIMARY KEY, nickname TEXT NOT NULL, node_id INTEGER NOT NULL,
              public_key BLOB NOT NULL, last_seen_ms INTEGER NOT NULL, rssi INTEGER)''',
          );
          await db.insert('peers', {
            'user_id': 2,
            'nickname': 'Ada',
            'node_id': 0x2E11,
            'public_key': Uint8List(32),
            'last_seen_ms': 0,
          });
        },
      ),
    );
    await v1.close();

    final repo = await SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: path,
    );
    final peers = (await repo.load()).peers;
    expect(peers.single.nickname, 'Ada');
    expect(peers.single.verified, isFalse);
    expect(peers.single.keyChangedFrom, isNull);
    await repo.close();
    await dir.delete(recursive: true);
  });

  test(
    'restart keeps identity, nickname, joined rooms and their keys',
    () async {
      final repo = MemoryChatRepository();
      final secrets = MemorySecretStore();
      final first = await createServices(
        notifications: NoNotifications(),
        repo: repo,
        secrets: secrets,
      );
      expect(first.settings.hasNickname, isFalse);
      await first.settings.setNickname('Zoë');
      final (id, err) = await first.service.joinRoom('crew', 'backstage');
      expect(err, isNull);
      final userId = first.store.me.userId;
      await first.store.flush();
      first.dispose();

      final second = await createServices(
        notifications: NoNotifications(),
        repo: repo,
        secrets: secrets,
      );
      expect(second.store.me.userId, userId);
      expect(second.settings.nickname, 'Zoë');
      expect(second.keys.hasRoom('#crew'), isTrue);
      expect(second.store.conversation(id!)!.protectedRoom, isTrue);
      expect(second.store.conversation(ChatService.meshRoomId), isNotNull);
      second.dispose();
    },
  );

  test('SQLite: replies and reactions survive a restart (v3)', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('lorachat_db3');
    final path = '${dir.path}/lorachat.db';
    var repo = await SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: path,
    );
    final store = ChatStore(
      me: const LocalUser(userId: 1, nickname: 'You'),
      repo: repo,
    );
    store.ensureRoom('room:#crew', '#crew', 2027, joined: true);
    store.addMessage('room:#crew', msg(1, outgoing: false));
    store.addMessage(
      'room:#crew',
      ChatMessage(
        msgId: 2,
        text: 'yes',
        outgoing: true,
        at: DateTime.fromMillisecondsSinceEpoch(1762560009000),
        senderUserId: 1,
        senderName: 'You',
        replyTo: 1,
      ),
    );
    store.setReaction('room:#crew', 1, 1, 2);
    store.setReaction('room:#crew', 1, 9, 1);
    store.setReaction('room:#crew', 2, 9, 4);
    store.setReaction('room:#crew', 2, 9, 0); // removed again
    await store.flush();
    await repo.close();

    repo = await SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: path,
    );
    final msgs = (await repo.load()).conversations.single.messages;
    expect(msgs[0].reactions, {1: 2, 9: 1});
    expect(msgs[1].replyTo, 1);
    expect(msgs[1].reactions, isEmpty);
    await repo.close();
  });

  test(
    'SQLite: locations survive a restart, and v3 databases upgrade (v4)',
    () async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('lorachat_db4');
      final path = '${dir.path}/lorachat.db';
      // A v3 database with one ordinary message.
      var repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      await repo.close();
      final db = await databaseFactoryFfi.openDatabase(path);
      await db.execute('ALTER TABLE messages DROP COLUMN location');
      await db.execute('ALTER TABLE messages DROP COLUMN image_offer');
      await db.execute('ALTER TABLE messages DROP COLUMN image_bytes');
      await db.execute('ALTER TABLE messages DROP COLUMN sent_at_ms');
      await db.execute('ALTER TABLE messages DROP COLUMN heard_by');
      await db.execute('ALTER TABLE messages DROP COLUMN urgent');
      await db.setVersion(3);
      await db.close();

      repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      final store = ChatStore(
        me: const LocalUser(userId: 1, nickname: 'You'),
        repo: repo,
      );
      store.ensureRoom(ChatService.meshRoomId, '#mesh', 47894);
      final at = DateTime.fromMillisecondsSinceEpoch(1762560000000);
      store.addMessage(
        ChatService.meshRoomId,
        ChatMessage(
          msgId: 7,
          text: SharedLocation.previewText(LocationKind.sos),
          outgoing: false,
          at: at,
          senderUserId: 9,
          senderName: 'Mia',
          status: DeliveryStatus.delivered,
          location: SharedLocation(
            kind: LocationKind.sos,
            updatedAt: at,
            point: const GeoPoint(51.5, -0.12),
            accuracyM: 12,
            note: 'ankle',
          ),
        ),
      );
      store.addMessage(
        ChatService.meshRoomId,
        ChatMessage(
          msgId: 8,
          text: SharedLocation.previewText(LocationKind.live),
          outgoing: true,
          at: at,
          senderUserId: 1,
          senderName: 'You',
          location: SharedLocation(
            kind: LocationKind.live,
            updatedAt: at,
            point: const GeoPoint(-33.86, 151.21),
            liveUntil: at.add(const Duration(hours: 1)),
            ended: true,
          ),
        ),
      );
      await store.flush();
      await repo.close();

      repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      final msgs = (await repo.load()).conversations.single.messages;
      final sos = msgs[0].location!;
      expect(sos.kind, LocationKind.sos);
      expect(sos.point, const GeoPoint(51.5, -0.12));
      expect([sos.accuracyM, sos.note, sos.ended], [12, 'ankle', false]);
      final live = msgs[1].location!;
      expect(live.liveUntil, at.add(const Duration(hours: 1)));
      expect(live.ended, isTrue);
      await repo.close();
      await dir.delete(recursive: true);
    },
  );

  test(
    'SQLite: thumbnails survive a restart, and v4 databases upgrade (v5)',
    () async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('lorachat_db5');
      final path = '${dir.path}/lorachat.db';
      var repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      await repo.close();
      final db = await databaseFactoryFfi.openDatabase(path);
      await db.execute('ALTER TABLE messages DROP COLUMN image_offer');
      await db.execute('ALTER TABLE messages DROP COLUMN image_bytes');
      await db.execute('ALTER TABLE messages DROP COLUMN sent_at_ms');
      await db.execute('ALTER TABLE messages DROP COLUMN heard_by');
      await db.execute('ALTER TABLE messages DROP COLUMN urgent');
      await db.setVersion(4);
      await db.close();

      repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      final store = ChatStore(
        me: const LocalUser(userId: 1, nickname: 'You'),
        repo: repo,
      );
      final ada = Peer(
        userId: 9,
        nickname: 'Ada',
        nodeId: 0x2E11,
        publicKey: Uint8List(32),
        lastSeen: DateTime(2026),
      );
      store.upsertPeer(ada);
      final conv = store.ensureDirect(ada).id;
      final at = DateTime.fromMillisecondsSinceEpoch(1762560000000);
      SharedImage image(int size, {Uint8List? bytes}) {
        final offer = ImageOfferInner(
          sender: 9,
          sentAt: 1762560000,
          imgId: 0x1234,
          keySalt: Uint8List(8),
          size: size,
          hash8: Uint8List(8),
          width: 64,
          height: 48,
          chunk0: Uint8List(size < 123 ? size : 123),
        );
        return SharedImage(
          offer: offer.encode(),
          width: 64,
          height: 48,
          size: size,
          chunks: offer.chunks,
          bytes: bytes,
        );
      }

      ChatMessage m(int id, SharedImage img, {required bool outgoing}) =>
          ChatMessage(
            msgId: id,
            text: SharedImage.previewText,
            outgoing: outgoing,
            at: at,
            senderUserId: outgoing ? 1 : 9,
            senderName: outgoing ? 'You' : 'Ada',
            status: DeliveryStatus.delivered,
            image: img,
          );
      // Theirs, still loading (progress isn't saved); yours, complete.
      final loading = image(700)
        ..state = ImageState.loading
        ..received = 3;
      store.addMessage(conv, m(7, loading, outgoing: false));
      store.addMessage(
        conv,
        m(8, image(300, bytes: Uint8List(300)..[0] = 0x52), outgoing: true),
      );
      await store.flush();
      await repo.close();

      repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      final msgs = (await repo.load()).conversations.single.messages;
      final theirs = msgs.firstWhere((x) => x.msgId == 7).image!;
      expect(theirs.state, ImageState.offered); // tap to load again
      expect([theirs.size, theirs.chunks, theirs.received], [700, 5, 1]);
      expect(theirs.bytes, isNull);
      expect(ImageOfferInner.decode(theirs.offer).imgId, 0x1234);
      final mine = msgs.firstWhere((x) => x.msgId == 8).image!;
      expect(mine.state, ImageState.complete);
      expect(mine.bytes!.length, 300);
      expect(mine.bytes![0], 0x52);
      expect([mine.width, mine.height], [64, 48]);
      await repo.close();
      await dir.delete(recursive: true);
    },
  );

  test(
    'SQLite: send times and "heard by" survive a restart; v5 upgrades (v6)',
    () async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('lorachat_db6');
      final path = '${dir.path}/lorachat.db';
      var repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      await repo.close();
      final db = await databaseFactoryFfi.openDatabase(path);
      await db.execute('ALTER TABLE messages DROP COLUMN sent_at_ms');
      await db.execute('ALTER TABLE messages DROP COLUMN heard_by');
      await db.execute('ALTER TABLE messages DROP COLUMN urgent');
      await db.setVersion(5);
      await db.close();

      repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      final store = ChatStore(
        me: const LocalUser(userId: 1, nickname: 'You'),
        repo: repo,
      );
      store.ensureRoom('room:#mesh', '#mesh', 0x1234);
      final sent = DateTime.fromMillisecondsSinceEpoch(1797457260000);
      store.addMessage(
        'room:#mesh',
        ChatMessage(
          msgId: 1,
          text: 'late',
          outgoing: false,
          at: sent.add(const Duration(minutes: 11)),
          senderUserId: 9,
          senderName: 'Ada',
          status: DeliveryStatus.delivered,
          sentAt: sent,
        ),
      );
      store.addMessage(
        'room:#mesh',
        ChatMessage(
          msgId: 2,
          text: 'mine',
          outgoing: true,
          at: sent,
          senderUserId: 1,
          senderName: 'You',
          status: DeliveryStatus.delivered,
          heardBy: 3,
        ),
      );
      await store.flush();
      await repo.close();

      repo = await SqliteChatRepository.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      final msgs = (await repo.load()).conversations.single.messages;
      final theirs = msgs.firstWhere((x) => x.msgId == 1);
      expect(theirs.sentAt, sent);
      expect(theirs.delayed, isTrue);
      expect(msgs.firstWhere((x) => x.msgId == 2).heardBy, 3);
      await repo.close();
      await dir.delete(recursive: true);
    },
  );
}
