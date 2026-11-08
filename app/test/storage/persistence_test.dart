import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/storage/chat_repository.dart';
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

  again.removeConversation('room:#crew');
  await again.flush();
  expect(
    (await repo.load()).conversations.map((c) => c.id),
    isNot(contains('room:#crew')),
  );
}

void main() {
  test('memory repository round trip', () => roundTrip(MemoryChatRepository()));

  test('SQLite repository round trip (same schema as on the phone)', () async {
    sqfliteFfiInit();
    final repo = await SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    await roundTrip(repo);
    await repo.close();
  });

  test(
    'restart keeps identity, nickname, joined rooms and their keys',
    () async {
      final repo = MemoryChatRepository();
      final secrets = MemorySecretStore();
      final first = await createServices(repo: repo, secrets: secrets);
      expect(first.settings.hasNickname, isFalse);
      await first.settings.setNickname('Zoë');
      final (id, err) = await first.service.joinRoom('crew', 'backstage');
      expect(err, isNull);
      final userId = first.store.me.userId;
      await first.store.flush();
      first.dispose();

      final second = await createServices(repo: repo, secrets: secrets);
      expect(second.store.me.userId, userId);
      expect(second.settings.nickname, 'Zoë');
      expect(second.keys.hasRoom('#crew'), isTrue);
      expect(second.store.conversation(id!)!.protectedRoom, isTrue);
      expect(second.store.conversation(ChatService.meshRoomId), isNotNull);
      second.dispose();
    },
  );
}
