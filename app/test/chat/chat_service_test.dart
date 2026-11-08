import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/key_ring.dart';
import 'package:lorachat/crypto/mesh_cipher.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/storage/secret_store.dart';

/// Slow async setup (Argon2, X25519) happens outside fake time; the board,
/// timers and chat logic run inside it.
class Harness {
  Harness(FakeAsync fake, this.world, this.identity, {DemoTimings? timings}) {
    final clock = fake.getClock(DateTime(2026, 11, 8, 20));
    link = FakeNodeLink(
      world: world,
      random: Random(2),
      now: clock.now,
      timings: timings ?? const DemoTimings(),
    );
    secrets = MemorySecretStore();
    keys = KeyRing(identity, secrets);
    store = ChatStore(
      me: LocalUser(userId: identity.userId, nickname: 'You'),
    );
    service = ChatService(
      link: link,
      store: store,
      cipher: MeshCipher(keys, peerPublicKey: (u) => store.peer(u)?.publicKey),
      keys: keys,
      ackTimeout: const Duration(seconds: 10),
      random: Random(3),
    );
    store.events.listen(events.add);
    service.ensureMeshRoom();
    fake.flushMicrotasks();
  }
  final DemoWorld world;
  final Identity identity;
  late final FakeNodeLink link;
  late final MemorySecretStore secrets;
  late final KeyRing keys;
  late final ChatStore store;
  late final ChatService service;
  final events = <ChatEvent>[];

  void connect(FakeAsync fake) {
    link.startScan();
    fake.elapse(const Duration(seconds: 3));
    expect(link.discovered, hasLength(2));
    link.connect(link.discovered.first);
    fake.elapse(
      const Duration(seconds: 3),
    ); // connect, announces, PEER replies, our ANNOUNCE
  }

  DemoPeer peerNamed(String n) =>
      world.peers.firstWhere((p) => p.nickname == n);
}

const fastChatter = DemoTimings(
  chatterMin: Duration(seconds: 2),
  chatterJitterMs: 1000,
);

void main() {
  late DemoWorld world;
  late Identity identity;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1));
    identity = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    await MeshCrypto.roomKey(
      '#crew',
      'backstage',
    ); // warm the memo outside fake time
    await MeshCrypto.roomKey('#crew', 'wrong-password');
  });

  test('scan finds demo boards; connect delivers node info and peers', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      expect(h.link.state, LinkState.connected);
      expect(h.link.nodeInfo?.nodeId, 0x1A2B);
      expect(
        h.store.peers.map((p) => p.nickname),
        containsAll(['Ada', 'Kofi', 'Mia', 'Sam']),
      );
      expect(
        h.store.peer(h.peerNamed('Ada').userId)!.publicKey,
        h.peerNamed('Ada').publicKey,
      );
    });
  });

  test('#mesh message: queued -> transmitted (rooms have no ACK)', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      h.service.sendText(ChatService.meshRoomId, 'hello venue');
      fake.flushMicrotasks();
      final msg = h.store.conversation(ChatService.meshRoomId)!.messages.last;
      expect(msg.status, DeliveryStatus.queued);
      fake.elapse(const Duration(seconds: 1));
      expect(msg.status, DeliveryStatus.transmitted);
      fake.elapse(const Duration(seconds: 30));
      expect(msg.status, DeliveryStatus.transmitted);
      expect(h.events.map((e) => e.kind), contains(ChatEventKind.firstSuccess));
    });
  });

  test('encrypted DM to in-range peer: queued -> transmitted -> delivered', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final ada = h.store.peer(h.peerNamed('Ada').userId)!;
      final convId = h.service.openDirect(ada);
      h.service.sendText(convId, 'where are you?');
      fake.flushMicrotasks();
      final msg = h.store.conversation(convId)!.messages.first;
      expect(msg.status, DeliveryStatus.queued);
      fake.elapse(const Duration(milliseconds: 900));
      expect(msg.status, DeliveryStatus.transmitted);
      fake.elapse(const Duration(seconds: 3));
      expect(
        msg.status,
        DeliveryStatus.delivered,
      ); // Ada decrypted it and sent a valid ACK MAC
      expect(h.events.map((e) => e.kind), contains(ChatEventKind.delivered));
    });
  });

  test(
    'DM to out-of-range peer fails after the ACK timeout; retry re-sends',
    () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final sam = h.store.peer(h.peerNamed('Sam').userId)!;
        final convId = h.service.openDirect(sam);
        h.service.sendText(convId, 'you there?');
        fake.elapse(const Duration(seconds: 1));
        final msg = h.store.conversation(convId)!.messages.first;
        expect(msg.status, DeliveryStatus.transmitted);
        fake.elapse(const Duration(seconds: 10));
        expect(msg.status, DeliveryStatus.failed);

        h.service.retry(convId, msg.msgId);
        fake.flushMicrotasks();
        final msgs = h.store.conversation(convId)!.messages;
        expect(msgs, hasLength(1));
        expect(msgs.single.msgId, isNot(msg.msgId));
        expect(msgs.single.status, DeliveryStatus.queued);
      });
    },
  );

  test('queued messages fail when the board link is lost', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      h.service.sendText(ChatService.meshRoomId, 'going...');
      fake.flushMicrotasks();
      h.link.simulateSignalLoss();
      fake.flushMicrotasks();
      expect(
        h.store.conversation(ChatService.meshRoomId)!.messages.last.status,
        DeliveryStatus.failed,
      );
    });
  });

  test('#mesh chatter is decrypted and counts as unread', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity, timings: fastChatter);
      h.connect(fake);
      fake.elapse(const Duration(seconds: 30));
      final room = h.store.conversation(ChatService.meshRoomId)!;
      expect(room.messages.where((m) => !m.outgoing), isNotEmpty);
      expect(room.unread, greaterThan(0));
      expect(room.messages.first.senderName, isIn(['Ada', 'Kofi', 'Mia']));
      expect(room.messages.first.text, isIn(DemoWorld.roomLines));
    });
  });

  test(
    'password room: right password reads #crew, wrong password reads nothing',
    () {
      fakeAsync((fake) {
        final right = Harness(fake, world, identity, timings: fastChatter);
        (String?, String?) joined = (null, null);
        right.service.joinRoom('Crew', 'backstage').then((r) => joined = r);
        fake.flushMicrotasks();
        expect(joined, ('room:#crew', null));
        right.connect(fake);
        fake.elapse(const Duration(seconds: 120));
        final crew = right.store.conversation('room:#crew')!;
        expect(crew.protectedRoom, isTrue);
        expect(
          crew.messages.map((m) => m.text),
          everyElement(isIn(DemoWorld.crewLines)),
        );
        expect(crew.messages, isNotEmpty);
        right.link.disconnect();
        right.service.dispose();
      });
      fakeAsync((fake) {
        final wrong = Harness(fake, world, identity, timings: fastChatter);
        wrong.service.joinRoom('crew', 'wrong-password');
        fake.flushMicrotasks();
        wrong.connect(fake);
        fake.elapse(const Duration(seconds: 120));
        expect(wrong.store.conversation('room:#crew')!.messages, isEmpty);
        // #mesh still works.
        expect(
          wrong.store.conversation(ChatService.meshRoomId)!.messages,
          isNotEmpty,
        );
        wrong.link.disconnect();
        wrong.service.dispose();
      });
    },
  );

  test('room name rules and leaving a room', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      final results = <(String?, String?)>[];
      h.service.joinRoom('has space', 'x').then(results.add);
      h.service.joinRoom('#mesh', 'secret').then(results.add);
      h.service.joinRoom('crew', 'backstage').then(results.add);
      fake.flushMicrotasks();
      expect(results[0].$2, contains('letters'));
      expect(results[1].$2, contains('public'));
      expect(results[2], ('room:#crew', null));
      expect(h.keys.hasRoom('#crew'), isTrue);
      expect(
        h.store.activeConversations.map((c) => c.id),
        contains('room:#crew'),
      );

      h.service.leaveRoom('room:#crew');
      h.service.leaveRoom(ChatService.meshRoomId); // not allowed: no-op
      fake.flushMicrotasks();
      expect(h.store.conversation('room:#crew'), isNull);
      expect(h.keys.hasRoom('#crew'), isFalse);
      expect(h.store.conversation(ChatService.meshRoomId), isNotNull);
    });
  });

  test('cannot send without a board, or over 140 bytes', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      String? err;
      h.service.sendText(ChatService.meshRoomId, 'hi').then((e) => err = e);
      fake.flushMicrotasks();
      expect(err, 'Connect a board to send');
      h.connect(fake);
      h.service
          .sendText(ChatService.meshRoomId, 'x' * 141)
          .then((e) => err = e);
      fake.flushMicrotasks();
      expect(err, 'Message is too long');
    });
  });
}
