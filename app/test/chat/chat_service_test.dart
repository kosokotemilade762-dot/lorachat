import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/key_ring.dart';
import 'package:lorachat/crypto/mesh_cipher.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/crypto/verify_code.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

/// FakeNodeLink that also records every SEND the app gives the board.
class RecordingLink extends FakeNodeLink {
  RecordingLink({required super.world, super.random, super.now, super.timings});
  final sent = <BleSend>[];

  @override
  Future<void> writeBytes(Uint8List bytes) {
    final m = BleMessage.decode(bytes);
    written.add(m);
    if (m is BleSend) sent.add(m);
    return super.writeBytes(bytes);
  }

  /// Pretend the radio heard [f] (bypasses DemoWorld).
  void hearFrame(Frame f, {int rssi = -80}) =>
      onBytesFromNode(BleRecv(rssi: rssi, frame: f.encode()).encode());

  /// Pretend the board kept [f] while the phone was away (PROTOCOL.md §4.5).
  void hearStored(Frame f, {int rssi = -80, int ageS = 600}) => onBytesFromNode(
    BleStored(rssi: rssi, ageS: ageS, frame: f.encode()).encode(),
  );

  /// Every BLE message the phone wrote (not just SENDs).
  final written = <BleMessage>[];
}

/// Slow async setup (Argon2, X25519) happens outside fake time; the board,
/// timers and chat logic run inside it.
class Harness {
  Harness(FakeAsync fake, this.world, this.identity, {DemoTimings? timings}) {
    final clock = fake.getClock(DateTime(2026, 11, 8, 20));
    link = RecordingLink(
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
      random: Random(3),
    );
    store.events.listen(events.add);
    service.ensureMeshRoom();
    fake.flushMicrotasks();
  }
  final DemoWorld world;
  final Identity identity;
  late final RecordingLink link;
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
  late DemoWorld lossyWorld; // every first ACK is lost
  late Identity identity;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    lossyWorld = await DemoWorld.create(random: Random(1), ackLossRate: 1);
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

  test('DM to out-of-range peer: 3 retries (8/20/45 s), then failed; tap-retry re-sends', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final sam = h.store.peer(h.peerNamed('Sam').userId)!;
      // Last heard at a normal signal: the plain schedule (no weak-link wait).
      sam.rssi = -90;
      final convId = h.service.openDirect(sam);
      h.service.sendText(convId, 'you there?');
      fake.elapse(const Duration(seconds: 1));
      final msg = h.store.conversation(convId)!.messages.first;
      expect(msg.status, DeliveryStatus.transmitted);
      expect(h.service.attemptsFor(msg.msgId), 1);
      fake.elapse(const Duration(seconds: 9)); // first wait (8 s) is over
      expect(h.service.attemptsFor(msg.msgId), 2);
      fake.elapse(const Duration(seconds: 21));
      expect(h.service.attemptsFor(msg.msgId), 3);
      fake.elapse(const Duration(seconds: 46));
      expect(h.service.attemptsFor(msg.msgId), 4);
      expect(msg.status, DeliveryStatus.transmitted); // still hoping
      fake.elapse(const Duration(seconds: 46)); // last 45 s wait
      expect(msg.status, DeliveryStatus.failed);
      expect(h.service.attemptsFor(msg.msgId), isNull);
      final dmSends = h.link.sent
          .where((s) => s.type == FrameType.dm && s.msgId == msg.msgId)
          .toList();
      expect(dmSends, hasLength(4)); // same msg_id every time (PLAN.md §7.2)
      final nonces = dmSends
          .map((s) => DmPayload.decode(s.payload).nonce.join(','))
          .toSet();
      expect(nonces, hasLength(4)); // fresh nonce every time

      h.service.retry(convId, msg.msgId);
      fake.flushMicrotasks();
      final msgs = h.store.conversation(convId)!.messages;
      expect(msgs, hasLength(1));
      expect(msgs.single.msgId, isNot(msg.msgId));
      expect(msgs.single.status, DeliveryStatus.queued);
    });
  });

  test('weak link: DM retries wait 1.5x longer (12/30/67.5 s)', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final sam = h.store.peer(h.peerNamed('Sam').userId)!;
      sam.rssi = -115; // one bar
      final convId = h.service.openDirect(sam);
      h.service.sendText(convId, 'you there?');
      fake.elapse(const Duration(seconds: 1));
      final msg = h.store.conversation(convId)!.messages.first;
      expect(h.service.attemptsFor(msg.msgId), 1);
      fake.elapse(const Duration(seconds: 9));
      expect(h.service.attemptsFor(msg.msgId), 1, reason: 'still waiting');
      fake.elapse(const Duration(seconds: 4)); // 12 s wait is over
      expect(h.service.attemptsFor(msg.msgId), 2);
      fake.elapse(const Duration(seconds: 31)); // 30 s
      expect(h.service.attemptsFor(msg.msgId), 3);
    });
  });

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
  test('lost ACK: the retry (same msg_id) gets the ACK -> delivered', () {
    fakeAsync((fake) {
      final h = Harness(fake, lossyWorld, identity);
      h.connect(fake);
      final ada = h.store.peer(h.peerNamed('Ada').userId)!;
      final convId = h.service.openDirect(ada);
      h.service.sendText(convId, 'meet at the bar');
      fake.elapse(const Duration(seconds: 5));
      final msg = h.store.conversation(convId)!.messages.first;
      expect(msg.status, DeliveryStatus.transmitted); // ACK was lost
      fake.elapse(const Duration(seconds: 8)); // retry at ~8 s, ACK ~2 s later
      expect(msg.status, DeliveryStatus.delivered);
      expect(h.link.sent.where((s) => s.type == FrameType.dm), hasLength(2));
      fake.elapse(const Duration(minutes: 3));
      expect(msg.status, DeliveryStatus.delivered); // no more retries
      expect(h.link.sent.where((s) => s.type == FrameType.dm), hasLength(2));
    });
  });

  test('receiving a DM retry: shown once, ACKed again', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final ada = h.peerNamed('Ada');
      Future<Frame> dmFromAda(int msgId, int nonceByte) async {
        final key = await MeshCrypto.dmKey(
          ada.privateKey,
          identity.publicKey,
          ada.userId,
          identity.userId,
        );
        final inner = InnerPlaintext(
          sender: ada.userId,
          sentAt: 0,
          text: 'did you get this?',
        ).encode();
        final nonce = Uint8List(nonceLength)..fillRange(0, 12, nonceByte);
        Frame shell(Uint8List payload) => Frame(
          type: FrameType.dm,
          ttl: 2,
          src: ada.nodeId,
          dst: 0x1A2B,
          msgId: msgId,
          payload: payload,
        );
        final ad = shell(
          Uint8List(4 + nonceLength + inner.length + macTagLength),
        ).associatedData();
        final ct = await MeshCrypto.seal(key, nonce, inner, ad);
        return shell(
          DmPayload(
            toUser: identity.userId,
            nonce: nonce,
            ciphertext: ct,
          ).encode(),
        );
      }

      late Frame first, again, retry;
      dmFromAda(77, 1).then((f) => first = f);
      dmFromAda(77, 1).then((f) => again = f); // same copy via another relay
      dmFromAda(77, 2).then((f) => retry = f); // retry: fresh nonce
      fake.flushMicrotasks();
      int acks() => h.link.sent
          .where(
            (s) =>
                s.type == FrameType.dmAck &&
                DmAckPayload.decode(s.payload).ackedMsgId == 77,
          )
          .length;

      h.link.hearFrame(first);
      fake.flushMicrotasks();
      h.link.hearFrame(again);
      fake.flushMicrotasks();
      expect(acks(), 1);
      h.link.hearFrame(retry);
      fake.flushMicrotasks();
      expect(acks(), 2);
      final conv = h.store.conversation('dm:${ada.userId}')!;
      expect(conv.messages.where((m) => m.msgId == 77), hasLength(1));
    });
  });

  test('key change: contact re-announces with a new key -> warning', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final oldAda = h.store.peer(h.peerNamed('Ada').userId)!;
      h.service.sendText(h.service.openDirect(oldAda), 'hi');
      fake.elapse(const Duration(seconds: 5)); // Ada is now a contact

      // Kofi isn't a contact: his new key is just a new person, no warning.
      final kofi = h.peerNamed('Kofi');
      final oldKofiId = kofi.userId;
      kofi.newKey().then((_) => h.link.hearFrame(world.announceFrame(kofi)));
      // Ada reinstalls: same nickname and board, new key.
      h.link.simulateKeyChange();
      fake.elapse(const Duration(seconds: 1));

      final newKofi = h.store.peer(kofi.userId)!;
      expect(newKofi.userId, isNot(oldKofiId));
      expect(newKofi.keyChangedFrom, isNull);

      final newAda = h.store.peer(h.peerNamed('Ada').userId)!;
      expect(newAda.userId, isNot(oldAda.userId));
      expect(newAda.keyChangedFrom, oldAda.userId);
      expect(h.store.replacementFor(oldAda.userId)?.userId, newAda.userId);
      expect(
        h.events.where((e) => e.kind == ChatEventKind.keyChanged),
        hasLength(1),
      );

      h.store.dismissKeyWarning(newAda.userId);
      expect(newAda.keyChangedFrom, isNull);
    });
  });

  test('QR verification outcomes', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final ada = h.peerNamed('Ada');
      final mia = h.peerNamed('Mia');
      final adaCode = VerifyCode.encode(ada.publicKey);

      expect(h.service.verifyScanned('hello'), VerifyOutcome.notACode);
      expect(
        h.service.verifyScanned(h.service.myVerifyCode),
        VerifyOutcome.yourOwn,
      );
      expect(
        h.service.verifyScanned(adaCode, expectUserId: mia.userId),
        VerifyOutcome.mismatch,
      );
      expect(h.store.peer(mia.userId)!.verified, isFalse);
      final stranger = Uint8List(32)..fillRange(0, 32, 9);
      expect(
        h.service.verifyScanned(VerifyCode.encode(stranger)),
        VerifyOutcome.savedForLater,
      );
      expect(
        h.service.verifyScanned(adaCode, expectUserId: ada.userId),
        VerifyOutcome.verified,
      );
      expect(h.store.peer(ada.userId)!.verified, isTrue);
      expect(h.store.isContact(h.store.peer(ada.userId)!), isTrue);
    });
  });

  test('QR scanned before their announce: verified once they are heard', () async {
    final zed = await DemoPeer.create('Zed', 0x4444);
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      expect(
        h.service.verifyScanned(VerifyCode.encode(zed.publicKey)),
        VerifyOutcome.savedForLater,
      );
      expect(h.store.peer(zed.userId), isNull);
      expect(h.store.isPreVerified(zed.userId), isTrue);

      h.link.hearFrame(world.announceFrame(zed));
      fake.flushMicrotasks();
      final p = h.store.peer(zed.userId)!;
      expect(p.verified, isTrue);
      expect(p.nickname, 'Zed');
      expect(h.store.isPreVerified(zed.userId), isFalse);
    });
  });

  test('announce: repeated after connect, and answered when someone new appears', () async {
    final zed = await DemoPeer.create('Zed', 0x4444);
    final yan = await DemoPeer.create('Yan', 0x5555);
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      int announces() =>
          h.link.sent.where((s) => s.type == FrameType.announce).length;

      h.connect(fake);
      expect(announces(), 1);
      fake.elapse(const Duration(seconds: 25));
      expect(announces(), 2); // the repeat, in case the first one collided

      // Two minutes later someone new shows up: we answer so they hear us.
      fake.elapse(const Duration(minutes: 2));
      h.link.hearFrame(world.announceFrame(zed));
      fake.elapse(const Duration(seconds: 8));
      expect(announces(), 3);

      // Another newcomer right after: no second answer within 60 s.
      h.link.hearFrame(world.announceFrame(yan));
      fake.elapse(const Duration(seconds: 8));
      expect(announces(), 3);

      // Someone we already know re-announcing doesn't trigger an answer.
      fake.elapse(const Duration(minutes: 2));
      h.link.hearFrame(world.announceFrame(zed));
      fake.elapse(const Duration(seconds: 8));
      expect(announces(), 3);
    });
  });

  test('removeUsers deletes people, their DMs and their room messages', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity, timings: fastChatter);
      h.connect(fake);
      final ada = h.peerNamed('Ada');
      h.service.sendText(h.service.openDirect(h.store.peer(ada.userId)!), 'hi');
      fake.elapse(const Duration(seconds: 30));
      final ids = world.peers.map((p) => p.userId).toSet();

      h.store.removeUsers(ids);
      expect(h.store.peers.where((p) => ids.contains(p.userId)), isEmpty);
      expect(h.store.conversation('dm:${ada.userId}'), isNull);
      for (final c in h.store.allConversations) {
        expect(c.messages.where((m) => ids.contains(m.senderUserId)), isEmpty);
      }
    });
  });

  test('allDemoUserIds covers every demo person', () async {
    final ids = await DemoWorld.allDemoUserIds();
    for (final p in world.peers) {
      expect(ids, contains(p.userId));
    }
    final ada = world.peers.first;
    await ada.newKey();
    expect(ids, contains(ada.userId));
  });

  test('on connect the phone asks for stored frames; a stored DM is shown and ACKed', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      expect(h.link.written.whereType<BleGetStored>(), hasLength(1));

      final ada = h.peerNamed('Ada');
      late Frame dm;
      () async {
        final key = await MeshCrypto.dmKey(
          ada.privateKey,
          identity.publicKey,
          ada.userId,
          identity.userId,
        );
        final inner = InnerPlaintext(
          sender: ada.userId,
          sentAt: 0,
          text: 'kept for you',
        ).encode();
        final nonce = Uint8List(nonceLength)..fillRange(0, 12, 9);
        Frame shell(Uint8List payload) => Frame(
          type: FrameType.dm,
          ttl: 2,
          src: ada.nodeId,
          dst: 0x1A2B,
          msgId: 4242,
          payload: payload,
        );
        final ad = shell(
          Uint8List(4 + nonceLength + inner.length + macTagLength),
        ).associatedData();
        final ct = await MeshCrypto.seal(key, nonce, inner, ad);
        dm = shell(
          DmPayload(toUser: identity.userId, nonce: nonce, ciphertext: ct)
              .encode(),
        );
      }();
      fake.flushMicrotasks();
      h.link.hearStored(dm, ageS: 900);
      fake.flushMicrotasks();
      final conv = h.store.conversation('dm:${ada.userId}')!;
      expect(conv.messages.last.text, 'kept for you');
      expect(
        h.link.sent.where(
          (s) =>
              s.type == FrameType.dmAck &&
              DmAckPayload.decode(s.payload).ackedMsgId == 4242,
        ),
        hasLength(1),
      );
    });
  });

  test('a late DM_ACK turns a failed DM delivered', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final samPeer = h.peerNamed('Sam');
      final sam = h.store.peer(samPeer.userId)!;
      sam.rssi = -90;
      final convId = h.service.openDirect(sam);
      h.service.sendText(convId, 'you there?');
      fake.elapse(const Duration(minutes: 3));
      final msg = h.store.conversation(convId)!.messages.first;
      expect(msg.status, DeliveryStatus.failed);

      // Sam's board kept it; his phone came back and ACKed it much later.
      late Frame ack;
      () async {
        final key = await MeshCrypto.dmKey(
          samPeer.privateKey,
          identity.publicKey,
          samPeer.userId,
          identity.userId,
        );
        ack = Frame(
          type: FrameType.dmAck,
          ttl: 2,
          src: samPeer.nodeId,
          dst: 0x1A2B,
          msgId: 5151,
          payload: DmAckPayload(
            toUser: identity.userId,
            ackedMsgId: msg.msgId,
            mac: await MeshCrypto.ackMac(key, msg.msgId),
          ).encode(),
        );
      }();
      fake.flushMicrotasks();
      h.link.hearFrame(ack);
      fake.flushMicrotasks();
      expect(msg.status, DeliveryStatus.delivered);

      // A forged ACK (wrong MAC) for another failed DM changes nothing.
      h.service.sendText(convId, 'second');
      fake.elapse(const Duration(minutes: 3));
      final msg2 = h.store.conversation(convId)!.messages.last;
      expect(msg2.status, DeliveryStatus.failed);
      h.link.hearFrame(
        Frame(
          type: FrameType.dmAck,
          ttl: 2,
          src: samPeer.nodeId,
          dst: 0x1A2B,
          msgId: 5152,
          payload: DmAckPayload(
            toUser: identity.userId,
            ackedMsgId: msg2.msgId,
            mac: Uint8List(8),
          ).encode(),
        ),
      );
      fake.flushMicrotasks();
      expect(msg2.status, DeliveryStatus.failed);
    });
  });
}
