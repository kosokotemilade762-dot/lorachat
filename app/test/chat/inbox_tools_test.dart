import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_search.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/notify/message_notifier.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/storage/sqlite_chat_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'chat_service_test.dart' show Harness;
import 'replies_reactions_test.dart' show FakeSink, meshFrame;

Peer peer(int id, String name) => Peer(
  userId: id,
  nickname: name,
  nodeId: 0x1000 + id,
  publicKey: Uint8List(32)..fillRange(0, 32, id),
  lastSeen: DateTime(2026, 12, 22, 20),
);

ChatMessage text(int id, String s, {int from = 2, String name = 'Ada'}) =>
    ChatMessage(
      msgId: id,
      text: s,
      outgoing: from == 1,
      at: DateTime(2026, 12, 22, 20).add(Duration(seconds: id)),
      senderUserId: from,
      senderName: name,
      status: DeliveryStatus.delivered,
    );

ChatStore newStore([ChatRepository? repo]) => ChatStore(
  me: const LocalUser(userId: 1, nickname: 'You'),
  repo: repo,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 22, 21);

  group('pinned chats', () {
    test('at most 9, in your order, kept when empty', () {
      final s = newStore();
      for (var i = 0; i < 10; i++) {
        s.ensureRoom('room:#r$i', '#r$i', i, joined: true);
      }
      for (var i = 0; i < 9; i++) {
        expect(s.setPinned('room:#r$i', true), isTrue);
      }
      expect(s.setPinned('room:#r9', true), isFalse);
      s.movePin('room:#r8', 'room:#r0');
      expect(s.pinnedConversations.map((c) => c.title).take(3), [
        '#r8',
        '#r0',
        '#r1',
      ]);
      s.setPinned('room:#r8', false);
      expect(s.pinnedConversations, hasLength(8));
      expect(s.setPinned('room:#r9', true), isTrue);
      expect(s.pinnedConversations.last.title, '#r9');
    });
  });

  group('search', () {
    late ChatStore s;
    setUp(() {
      s = newStore();
      s.upsertPeer(peer(2, 'Ada'));
      s.upsertPeer(peer(3, 'Kofi'));
      s.ensureRoom('room:#crew', '#crew', 7, joined: true);
      s.addMessage('room:#crew', text(1, 'Meet at Gate C'));
      s.addMessage('room:#crew', text(2, 'gate is shut', from: 3, name: 'Kofi'));
      s.addMessage(s.ensureDirect(s.peer(2)!).id, text(3, 'hello'));
    });

    test('messages, people and rooms; case ignored; newest first', () {
      final r = ChatSearch.run(s, 'GATE');
      expect(r.messages.map((m) => m.$2.msgId), [2, 1]);
      expect(ChatSearch.run(s, 'crew').rooms.single.title, '#crew');
      expect(ChatSearch.run(s, 'ada').people.single.userId, 2);
      expect(ChatSearch.run(s, '   ').isEmpty, isTrue);
    });

    test('finds people by your name for them and by their own', () {
      s.setAlias(2, 'Drummer');
      expect(ChatSearch.run(s, 'drum').people.single.userId, 2);
      expect(ChatSearch.run(s, 'ada').people.single.userId, 2);
    });

    test('never shows deleted or blocked content', () {
      s.setBlocked(3, true);
      expect(ChatSearch.run(s, 'gate').messages.single.$2.msgId, 1);
      expect(ChatSearch.run(s, 'kofi').people, isEmpty);
      final c = s.conversation('room:#crew')!;
      s.deleteForMe(c.id, [c.messages.first], now);
      expect(ChatSearch.run(s, 'gate').messages, isEmpty);
    });
  });

  test('folders: a chat can be in two; deleting one keeps the chats', () {
    final s = newStore();
    s.ensureRoom('room:#crew', '#crew', 7, joined: true);
    final a = s.addFolder('Festival');
    final b = s.addFolder(' Friends ');
    s.setInFolder(a.id, 'room:#crew', true);
    s.setInFolder(b.id, 'room:#crew', true);
    expect(s.folders.map((f) => f.name), ['Festival', 'Friends']);
    s.moveFolderUp(b.id);
    expect(s.folders.first.name, 'Friends');
    s.deleteFolder(a.id);
    expect(s.conversation('room:#crew'), isNotNull);
    expect(s.folders.single.chats, {'room:#crew'});
    s.removeConversation('room:#crew');
    expect(s.folders.single.chats, isEmpty);
  });

  test('nicknames: shown everywhere, survive their own rename', () {
    final s = newStore();
    s.upsertPeer(peer(2, 'Ada'));
    final dm = s.ensureDirect(s.peer(2)!);
    s.addMessage(dm.id, text(1, 'hi'));
    s.setAlias(2, 'Drummer');
    expect(dm.title, 'Drummer');
    expect(dm.messages.single.senderName, 'Drummer');
    s.upsertPeer(peer(2, 'Ada L'));
    expect(dm.title, 'Drummer');
    expect(s.peer(2)!.nickname, 'Ada L');
    // The key-change check uses the real name, not yours.
    expect(
      s.keyChangeCandidate(userId: 9, nickname: 'ada l', nodeId: 1)?.userId,
      2,
    );
    expect(
      s.keyChangeCandidate(userId: 9, nickname: 'Drummer', nodeId: 1),
      isNull,
    );
    s.setAlias(2, '');
    expect(dm.title, 'Ada L');
  });

  Future<void> survivesRestart(ChatRepository repo) async {
    final s = newStore(repo);
    s.upsertPeer(peer(2, 'Ada'));
    s.upsertPeer(peer(3, 'Kofi'));
    s.setAlias(2, 'Drummer');
    s.setBlocked(3, true);
    s.ensureRoom('room:#crew', '#crew', 7, joined: true);
    s.addMessage('room:#crew', text(1, 'one'));
    s.addMessage('room:#crew', text(2, 'two'));
    s.setPinned('room:#crew', true);
    s.setMuted('room:#crew', Conversation.mutedForever);
    s.setInFolder(s.addFolder('Festival').id, 'room:#crew', true);
    s.deleteForMe('room:#crew', [
      s.conversation('room:#crew')!.messages.first,
    ], now);
    await s.flush();

    final t = newStore(repo)..hydrate(await repo.load());
    final c = t.conversation('room:#crew')!;
    expect(c.pinned, isTrue);
    expect(c.isMuted(DateTime(2050)), isTrue);
    expect(c.messages.single.text, 'two');
    expect(c.messages.single.senderName, 'Drummer');
    expect(t.isDeleted(c.id, 2, 1), isTrue);
    expect(t.isBlocked(3), isTrue);
    expect(t.folders.single.chats, {'room:#crew'});
    t.forgetOldDeletions(now.add(const Duration(hours: 25)));
    await t.flush();
    expect((await repo.load()).deleted, isEmpty);
  }

  test('all of it survives a restart (memory)', () async {
    await survivesRestart(MemoryChatRepository());
  });

  test('all of it survives a restart (SQLite), and v7 upgrades', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('lorachat_db8');
    final path = '${dir.path}/lorachat.db';
    Future<SqliteChatRepository> open() => SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: path,
    );
    var repo = await open();
    await repo.close();
    // Turn it into the v7 database the app had before.
    final db = await databaseFactoryFfi.openDatabase(path);
    for (final t in ['conversations', 'messages', 'peers']) {
      await db.execute('ALTER TABLE $t DROP COLUMN extra');
    }
    await db.execute('DROP TABLE deleted_messages');
    await db.execute('DROP TABLE blobs');
    await db.setVersion(7);
    await db.close();
    repo = await open();
    await repo.setBlob('pic:me', Uint8List(3)); // the table is back
    expect((await repo.load()).blobs.keys, ['pic:me']);
    await survivesRestart(repo);
    await repo.close();
    await dir.delete(recursive: true);
  });

  group('over the air', () {
    late DemoWorld world;
    late Identity identity;
    late Uint8List meshKey;
    setUp(() async {
      world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
      identity = await IdentityStore(MemorySecretStore())
          .loadOrCreate(random: Random(9));
      meshKey = await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
    });

    Uint8List inner(DemoPeer p, String s) =>
        InnerPlaintext(sender: p.userId, sentAt: 1000, text: s).encode();

    Frame? hear(FakeAsync fake, Harness h, DemoPeer p, Uint8List body) {
      Frame? f;
      meshFrame(meshKey, p, body).then((x) => f = x);
      fake.flushMicrotasks();
      h.link.hearFrame(f!);
      fake.flushMicrotasks();
      return f;
    }

    test('a deleted message stays deleted when a late copy arrives', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final ada = h.peerNamed('Ada');
        final c = h.store.conversation(ChatService.meshRoomId)!;
        final f = hear(fake, h, ada, inner(ada, 'oops'))!;
        expect(c.messages, hasLength(1));
        h.service.deleteForMe(c.id, c.messages);
        expect(c.messages, isEmpty);
        h.link.hearFrame(f);
        fake.flushMicrotasks();
        h.link.storedFrame(f, 30);
        fake.flushMicrotasks();
        expect(c.messages, isEmpty);
      });
    });

    test('deleting a DM that is still sending stops its retries', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final sam = h.store.peer(h.peerNamed('Sam').userId)!..rssi = -90;
        final dm = h.service.openDirect(sam);
        h.service.sendText(dm, 'never mind');
        fake.elapse(const Duration(seconds: 1));
        final id = h.store.conversation(dm)!.messages.single.msgId;
        h.service.deleteForMe(dm, h.store.conversation(dm)!.messages);
        fake.elapse(const Duration(minutes: 3));
        expect(h.link.sent.where((s) => s.msgId == id), hasLength(1));
        expect(h.store.conversation(dm)!.messages, isEmpty);
      });
    });

    test('blocked: hidden, DM still ACKed, SOS still shows', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final ada = h.peerNamed('Ada');
        final c = h.store.conversation(ChatService.meshRoomId)!;
        hear(fake, h, ada, inner(ada, 'before'));
        h.store.setBlocked(ada.userId, true);
        expect(h.store.visibleMessages(c), isEmpty);
        hear(fake, h, ada, inner(ada, 'while blocked!'));
        expect(c.messages, hasLength(1));

        Frame? dm;
        world
            .dmToPhone(ada, h.link.nodeInfo!.nodeId, 'psst')
            .then((f) => dm = f);
        fake.flushMicrotasks();
        h.link.sent.clear();
        h.link.hearFrame(dm!);
        fake.flushMicrotasks();
        expect(h.store.conversation('dm:${ada.userId}')?.messages ?? [], isEmpty);
        expect(h.link.sent.where((s) => s.type == FrameType.dmAck), hasLength(1));

        Frame? sos;
        world.sosFrame(ada, active: true).then((f) => sos = f);
        fake.flushMicrotasks();
        h.link.hearFrame(sos!);
        fake.flushMicrotasks();
        expect(h.store.activeSos.single.userId, ada.userId);
        expect(h.store.unacknowledgedSos, hasLength(1));

        h.store.setBlocked(ada.userId, false);
        expect(h.store.visibleMessages(c).first.text, 'before');
      });
    });

    test('muted: no notification, urgent included; unread still counts', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
          now: h.link.now,
        );
        n.start();
        fake.flushMicrotasks();
        h.connect(fake);
        final ada = h.store.peer(h.peerNamed('Ada').userId)!;
        final dm = h.store.ensureDirect(ada);
        ChatMessage m(int id, {bool urgent = false}) => ChatMessage(
          msgId: id,
          text: 'hey',
          outgoing: false,
          at: h.link.now(),
          senderUserId: ada.userId,
          senderName: 'Ada',
          urgent: urgent,
        );
        h.store.setMuted(dm.id, h.link.now().add(const Duration(hours: 1)));
        h.store.addMessage(dm.id, m(1));
        h.store.addMessage(dm.id, m(2, urgent: true));
        fake.flushMicrotasks();
        expect(sink.shown, isEmpty);
        expect(dm.unread, 2);
        fake.elapse(const Duration(hours: 1, seconds: 1));
        h.store.addMessage(dm.id, m(3));
        fake.flushMicrotasks();
        expect(sink.shown.where((a) => a.conversationId == dm.id), isNotEmpty);
        n.dispose();
      });
    });
  });
}
