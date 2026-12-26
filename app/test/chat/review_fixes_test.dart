// Bugs found by the CodeRabbit review of the whole app (DECISIONS #95).
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/key_ring.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/notify/urgent_alerts.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/storage/sqlite_chat_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'chat_features_test.dart' show CrewHarness, crew;
import 'inbox_tools_test.dart' show newStore, peer, text;
import 'location_test.dart' show FakePositions, fixAt, here;

class BrokenSecrets extends MemorySecretStore {
  bool broken = false;
  @override
  Future<void> write(String key, String value) =>
      broken ? Future.error(StateError('locked')) : super.write(key, value);
  @override
  Future<void> delete(String key) =>
      broken ? Future.error(StateError('locked')) : super.delete(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DemoWorld world;
  late Identity me;
  late Uint8List crewKey;
  late Uint8List meshKey;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    me = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    crewKey = await MeshCrypto.roomKey(
      DemoWorld.crewRoom,
      DemoWorld.crewPassword,
    );
    meshKey = await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
  });

  void crewTest(String name, void Function(CrewHarness c) body) => test(
    name,
    () => fakeAsync((fake) {
      final c = CrewHarness(fake, world, me, crewKey, meshKey);
      body(c);
      c.h.service.dispose();
    }),
  );

  LocationService location(CrewHarness c, FakePositions p) => LocationService(
    service: c.h.service,
    store: c.h.store,
    positions: p,
    headings: NoHeadingSource(),
    now: c.h.link.now,
  );

  group('sending', () {
    crewTest('a failed Bluetooth write fails the message', (c) {
      c.h.link.failWrites = true;
      c.run(c.h.service.sendText(crew, 'lost'));
      final m = c.room.messages.last;
      expect([m.text, m.status], ['lost', DeliveryStatus.failed]);
    });

    crewTest('a board that never answers does not hang a message', (c) {
      c.h.link.mute = true;
      c.run(c.h.service.sendText(crew, 'hello?'));
      final m = c.room.messages.singleWhere((m) => m.text == 'hello?');
      expect(m.status, DeliveryStatus.handed);
      c.fake.elapse(ChatService.txDoneTimeout + const Duration(seconds: 1));
      expect(m.status, DeliveryStatus.failed);
    });

    crewTest('retrying a poll sends a poll, not its text', (c) {
      c.h.link.failWrites = true;
      c.run(c.h.service.sendPoll(crew, 'Food?', ['a', 'b']));
      final failed = c.room.messages.singleWhere((m) => m.poll != null);
      c.h.link.failWrites = false;
      expect(c.run(c.h.service.retry(crew, failed.msgId)), isNull);
      final again = c.room.messages.singleWhere((m) => m.poll != null);
      expect(again.msgId, isNot(failed.msgId));
      expect(again.poll!.choices, ['a', 'b']);
      expect((c.lastSent().ext! as PollBody).question, 'Food?');
    });

    test('a message handed over before a restart shows as failed', () async {
      final repo = MemoryChatRepository();
      final s = newStore(repo)..upsertPeer(peer(2, 'Ada'));
      final dm = s.ensureDirect(s.peer(2)!);
      s.addMessage(
        dm.id,
        ChatMessage(
          msgId: 1,
          text: 'x',
          outgoing: true,
          at: DateTime(2026),
          senderUserId: 1,
          senderName: 'You',
          status: DeliveryStatus.handed,
        ),
      );
      await pumpEventQueue();
      final t = newStore(repo)..hydrate(await repo.load());
      expect(
        t.conversation(dm.id)!.messages.single.status,
        DeliveryStatus.failed,
      );
    });
  });

  test('a removed nickname stays removed after a restart', () async {
    final repo = MemoryChatRepository();
    final s = newStore(repo)
      ..upsertPeer(peer(2, 'Ada'))
      ..setAlias(2, 'Sis');
    final dm = s.ensureDirect(s.peer(2)!);
    s.addMessage(dm.id, text(1, 'hi', name: 'Sis'));
    s.setAlias(2, null);
    await pumpEventQueue();
    final t = newStore(repo)..hydrate(await repo.load());
    expect(t.conversation(dm.id)!.messages.single.senderName, 'Ada');
  });

  test('a key that could not be stored does not replace the old one', () async {
    final secrets = BrokenSecrets();
    final keys = KeyRing(me, secrets);
    await keys.addRoom('#a', Uint8List(32));
    secrets.broken = true;
    await expectLater(
      keys.addRoom('#a', Uint8List(32)..[0] = 9),
      throwsStateError,
    );
    expect(keys.room('#a')![0], 0);
    await expectLater(keys.removeRoom('#a'), throwsStateError);
    expect(keys.hasRoom('#a'), isTrue);
  });

  group('SOS', () {
    crewTest('a late cancel of an older SOS leaves the new one on', (c) {
      final mia = c.h.peerNamed('Mia');
      GroupSosBody sos(int id, {bool active = true}) => GroupSosBody(
        sosId: id,
        sos: SosBody(active: active),
      );
      c.hear(mia, sos(1));
      c.hear(mia, sos(2));
      c.hear(mia, sos(1, active: false));
      expect(c.h.store.activeSos, hasLength(1));
      c.hear(mia, sos(2, active: false));
      expect(c.h.store.activeSos, isEmpty);
    });

    crewTest('the first position does not make a second bubble', (c) {
      final p = FakePositions();
      final loc = location(c, p)..start();
      c.fake.flushMicrotasks();
      loc.startSos();
      p.emit(fixAt(here)); // while the first send is still running
      c.fake.elapse(const Duration(seconds: 5));
      final mine = c.h.store
          .conversation(ChatService.meshRoomId)!
          .messages
          .where((m) => m.outgoing && m.location != null);
      expect(mine, hasLength(1));
      expect(mine.single.location!.point, here);
      loc.dispose();
    });

    crewTest('only counts as sent once the board says so', (c) {
      final loc = location(c, FakePositions());
      c.h.link.mute = true;
      loc.startSos();
      c.fake.elapse(const Duration(seconds: 5));
      expect([loc.sos!.sent, loc.sos!.lastError], [0, isNull]);
      c.h.link
        ..mute = false
        ..failWrites = true;
      c.fake.elapse(const Duration(seconds: 60));
      expect([loc.sos!.sent, loc.sos!.lastError], [0, isNotNull]);
      c.h.link.failWrites = false;
      c.fake.elapse(const Duration(seconds: 60));
      expect([loc.sos!.sent, loc.sos!.lastError], [1, isNull]);
      loc.dispose();
    });

    crewTest('"I\'m safe" survives closing the app', (c) {
      final loc = location(c, FakePositions());
      loc.startSos(groupId: crew);
      c.fake.elapse(const Duration(seconds: 5));
      c.h.link.disconnect();
      c.fake.elapse(const Duration(seconds: 1));
      loc.cancelSos(groupId: crew);
      c.fake.elapse(const Duration(seconds: 1));
      expect(loc.blocksBoardSwitch, isNotNull);
      // The screen says nobody knows yet, and the room can't be left.
      expect([loc.safeWaiting(crew), loc.safeProblem(crew)], [true, isNotNull]);
      expect(c.h.service.cantLeave(crew), isNotNull);
      c.h.service.leaveRoom(crew);
      c.fake.flushMicrotasks();
      expect(c.h.store.conversation(crew), isNotNull);
      loc.dispose(); // the app is closed
      expect(c.h.store.owedAllClears, hasLength(1));
      // As it is written to the database and read again.
      final stored = c.h.store.owedAllClears.single.$2.location!;
      final read = SharedLocation.fromJson(
        (jsonDecode(jsonEncode(stored.toJson())) as Map)
            .cast<String, Object?>(),
      )!;
      expect([read.safeOwed, read.ended, read.sosId], [
        true,
        true,
        stored.sosId,
      ]);

      c.h.link.sent.clear();
      final again = location(c, FakePositions())..resumeSos();
      c.h.connect(c.fake);
      c.fake.elapse(const Duration(minutes: 1));
      final sent = c.h.link.sent.where(
        (s) => s.type == FrameType.roomMsg && s.ttl == ChatService.sosTtl,
      );
      expect(sent, hasLength(2));
      expect((c.lastSent().ext! as GroupSosBody).sos.active, isFalse);
      expect(c.h.store.owedAllClears, isEmpty);
      expect(again.blocksBoardSwitch, isNull);
      expect(again.safeWaiting(crew), isFalse);
      expect(c.h.service.cantLeave(crew), isNull);
      again.dispose();
    });

    crewTest('"I see it" without a board goes out when one connects', (c) {
      final mia = c.h.peerNamed('Mia');
      c.hear(mia, const GroupSosBody(sosId: 5, sos: SosBody(active: true)));
      c.h.link.disconnect();
      c.fake.elapse(const Duration(seconds: 1));
      c.h.store.acknowledgeSos(c.h.store.activeSos.single.message.msgId);
      c.fake.elapse(const Duration(seconds: 20));
      c.h.link.sent.clear();
      c.h.connect(c.fake);
      c.fake.elapse(const Duration(seconds: 5));
      expect((c.lastSent().ext! as SosSeenBody).sosId, 5);
    });

    crewTest('a practice SOS blocks switching to the real board', (c) {
      final loc = location(c, FakePositions());
      expect(loc.blocksBoardSwitch, isNull);
      loc.startSos();
      c.fake.elapse(const Duration(seconds: 1));
      expect(loc.blocksBoardSwitch, contains('SOS'));
      loc.dispose();
    });
  });

  test('a tiny file that claims a huge picture is refused', () {
    // WebP header (VP8X) for 16383 x 16383.
    final bomb = Uint8List.fromList([
      ...'RIFF'.codeUnits, 22, 0, 0, 0, ...'WEBP'.codeUnits, //
      ...'VP8X'.codeUnits, 10, 0, 0, 0, 0, 0, 0, 0, //
      0xFE, 0x3F, 0, 0xFE, 0x3F, 0,
    ]);
    expect(webpSize(bomb), (16383, 16383));
    expect(isSmallImage(bomb), isFalse);
    expect(isSmallImage(demoThumbnail), isTrue);
    final heic = Uint8List.fromList([0, 0, 0, 24, ...'ftypheic'.codeUnits]);
    expect(isSmallImage(heic), isFalse, reason: 'size unknown');
  });

  test('opening a chat clears an urgent alert after its last repeat', () {
    fakeAsync((fake) {
      final cancelled = <String>[];
      final u = UrgentAlerts(
        show: (_, _) {},
        cancel: cancelled.add,
        isOpened: (_) => false,
        maxRepeats: 2,
      )..onUrgent('dm:2', 2);
      fake.elapse(const Duration(minutes: 5));
      expect(u.running, isEmpty);
      u.stop('dm:2');
      expect(cancelled, ['dm:2']);
    });
  });

  test('an incomplete database copy is noticed', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('lorachat_copy');
    final f = databaseFactoryFfi;
    Future<void> fill(String name, int rows) async {
      final db = await f.openDatabase('${dir.path}/$name');
      await db.execute('CREATE TABLE m(id INTEGER)');
      for (var i = 0; i < rows; i++) {
        await db.insert('m', {'id': i});
      }
      await db.setVersion(8);
      await db.close();
    }

    await fill('plain.db', 3);
    await fill('full.db', 3);
    await fill('half.db', 1);
    await File('${dir.path}/broken.db').writeAsString('not a database at all');
    Future<bool> check(String name) => SqliteChatRepository.isFullCopy(
      f,
      '${dir.path}/plain.db',
      '${dir.path}/$name',
      'k',
    );
    expect(await check('full.db'), isTrue);
    expect(await check('half.db'), isFalse);
    expect(await check('broken.db'), isFalse);
    await dir.delete(recursive: true);
  });
}
