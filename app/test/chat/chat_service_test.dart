import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/room_invite.dart';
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
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

/// FakeNodeLink that also records every SEND the app gives the board.
class RecordingLink extends FakeNodeLink {
  RecordingLink({required super.world, super.random, super.now, super.timings});
  final sent = <BleSend>[];

  /// Bluetooth writes fail / the board never answers with TX_DONE.
  bool failWrites = false;
  bool mute = false;

  @override
  Future<bool> submit(BleMessage message) async =>
      !failWrites && await super.submit(message);

  @override
  Future<void> writeBytes(Uint8List bytes) {
    final m = BleMessage.decode(bytes);
    if (m is BleSend) sent.add(m);
    if (mute) return Future.value();
    return super.writeBytes(bytes);
  }

  /// Pretend the radio heard [f] (bypasses DemoWorld).
  void hearFrame(Frame f, {int rssi = -80}) =>
      onBytesFromNode(BleRecv(rssi: rssi, frame: f.encode()).encode());

  /// The board hands over [f] from its inbox, heard [ageS] seconds ago.
  void storedFrame(Frame f, int ageS, {int rssi = -95}) => onBytesFromNode(
    BleStored(rssi: rssi, ageS: ageS, frame: f.encode()).encode(),
  );
}

class _CountingRepository extends MemoryChatRepository {
  int peerWrites = 0;

  @override
  Future<void> upsertPeer(Peer p) {
    peerWrites++;
    return super.upsertPeer(p);
  }
}

/// Slow async setup (Argon2, X25519) happens outside fake time; the board,
/// timers and chat logic run inside it.
class Harness {
  Harness(
    FakeAsync fake,
    this.world,
    this.identity, {
    DemoTimings? timings,
    ChatRepository? repo,
  }) {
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
      repo: repo,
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

  test(
    '#mesh message: handed -> on air -> delivered, heard by 2 (ROOM_ACK)',
    () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        h.service.sendText(ChatService.meshRoomId, 'hello venue');
        fake.flushMicrotasks();
        final msg = h.store.conversation(ChatService.meshRoomId)!.messages.last;
        expect(msg.status, DeliveryStatus.handed);
        fake.elapse(const Duration(seconds: 1));
        expect(msg.status, DeliveryStatus.transmitted);
        expect(
          h.events.map((e) => e.kind),
          contains(ChatEventKind.firstSuccess),
        );
        fake.elapse(const Duration(seconds: 8));
        expect(msg.status, DeliveryStatus.delivered);
        expect(msg.heardBy, 2);
        // ACKed: never retried.
        fake.elapse(const Duration(seconds: 60));
        expect(h.link.sent.where((s) => s.msgId == msg.msgId), hasLength(1));
      });
    },
  );

  test(
    '#mesh message nobody ACKs: retried after 15 s and 30 s, stays on air',
    () {
      fakeAsync((fake) {
        final h = Harness(fake, lossyWorld, identity);
        h.connect(fake);
        h.service.sendText(ChatService.meshRoomId, 'anyone?');
        fake.flushMicrotasks();
        final msg = h.store.conversation(ChatService.meshRoomId)!.messages.last;
        fake.elapse(const Duration(minutes: 2));
        final sends = h.link.sent.where((s) => s.msgId == msg.msgId).toList();
        expect(sends, hasLength(3)); // first + 2 retries
        expect(sends.map((s) => s.payload.length).toSet(), hasLength(1));
        // fresh nonce each time
        expect(
          sends
              .map((s) => RoomMsgPayload.decode(s.payload).nonce.join())
              .toSet(),
          hasLength(3),
        );
        expect(msg.status, DeliveryStatus.transmitted); // never "failed"
        expect(msg.heardBy, 0);
      });
    },
  );

  test('encrypted DM to in-range peer: queued -> transmitted -> delivered', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final ada = h.store.peer(h.peerNamed('Ada').userId)!;
      final convId = h.service.openDirect(ada);
      h.service.sendText(convId, 'where are you?');
      fake.flushMicrotasks();
      final msg = h.store.conversation(convId)!.messages.first;
      expect(msg.status, DeliveryStatus.handed); // the BLE write succeeded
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
      expect(msgs.single.status, DeliveryStatus.handed);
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

  test('room invite QR (fix 1): a scanned invite joins #crew, no password '
      'typed; #mesh has no invite', () {
    late String code;
    fakeAsync((fake) {
      final a = Harness(fake, world, identity, timings: fastChatter);
      a.service.joinRoom('crew', DemoWorld.crewPassword);
      fake.flushMicrotasks();
      expect(a.service.inviteFor(ChatService.meshRoomId), isNull);
      code = a.service.inviteFor('room:#crew')!.encode();
      expect(code, startsWith('lorachat:room1:crew:'));
      expect(code, endsWith(':1'));
      a.service.dispose();
    });
    fakeAsync((fake) {
      final b = Harness(fake, world, identity, timings: fastChatter);
      String? id;
      b.service.joinInvite(RoomInvite.decode(code)!).then((v) => id = v);
      fake.flushMicrotasks();
      expect(id, 'room:#crew');
      final crew = b.store.conversation('room:#crew')!;
      expect(crew.protectedRoom, isTrue);
      expect(crew.joined, isTrue);
      b.connect(fake);
      fake.elapse(const Duration(seconds: 120));
      expect(crew.messages, isNotEmpty); // the demo #crew chatter decrypts
      b.link.disconnect();
      b.service.dispose();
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

  group('room ACKs (PROTOCOL.md §5.11)', () {
    /// A #mesh text from Ada's board, sealed with the #mesh key.
    Frame meshText(
      Harness h,
      FakeAsync fake,
      int msgId, {
      int nonceByte = 1,
      int ttl = 3, // straight from Ada's board (the app's TTL is 3)
    }) {
      final ada = h.peerNamed('Ada');
      final key = h.keys.room(MeshCrypto.meshRoomName)!;
      final tag = h.store.conversation(ChatService.meshRoomId)!.roomTag!;
      final inner = InnerPlaintext(
        sender: ada.userId,
        sentAt: 1797457260,
        text: 'front left',
      ).encode();
      final nonce = Uint8List(nonceLength)..fillRange(0, 12, nonceByte);
      Frame shell(Uint8List ct) => Frame(
        type: FrameType.roomMsg,
        ttl: ttl,
        src: ada.nodeId,
        dst: broadcastId,
        msgId: msgId,
        payload: RoomMsgPayload(
          roomTag: tag,
          nonce: nonce,
          ciphertext: ct,
        ).encode(),
      );
      late Uint8List ct;
      MeshCrypto.seal(
        key,
        nonce,
        inner,
        shell(Uint8List(inner.length + macTagLength)).associatedData(),
      ).then((v) => ct = v);
      fake.flushMicrotasks();
      fake.elapse(const Duration(milliseconds: 1));
      return shell(ct);
    }

    Frame ackFrom(Harness h, FakeAsync fake, int fromNode, Frame acked) {
      final key = h.keys.room(MeshCrypto.meshRoomName)!;
      late Uint8List mac;
      MeshCrypto.roomAckMac(
        key,
        fromNode,
        acked.src,
        acked.msgId,
      ).then((v) => mac = v);
      fake.flushMicrotasks();
      fake.elapse(const Duration(milliseconds: 1));
      return Frame(
        type: FrameType.roomAck,
        ttl: 0,
        src: fromNode,
        dst: broadcastId,
        msgId: 0x0A000000 + fromNode,
        payload: RoomAckPayload(
          roomTag: h.store.conversation(ChatService.meshRoomId)!.roomTag!,
          ackedSrc: acked.src,
          ackedMsgId: acked.msgId,
          mac: mac,
        ).encode(),
      );
    }

    List<BleSend> acksSent(Harness h) =>
        h.link.sent.where((s) => s.type == FrameType.roomAck).toList();

    test(
      'a received room text is ACKed once within 1-6 s, with a valid MAC',
      () {
        fakeAsync((fake) {
          final h = Harness(fake, world, identity);
          h.connect(fake);
          final f = meshText(h, fake, 0x51000001);
          h.link.hearFrame(f);
          fake.elapse(const Duration(milliseconds: 900));
          expect(acksSent(h), isEmpty, reason: 'waits at least 1 s');
          fake.elapse(const Duration(seconds: 6));
          final acks = acksSent(h);
          expect(acks, hasLength(1));
          expect(acks.single.dst, broadcastId);
          final a = RoomAckPayload.decode(acks.single.payload);
          expect([a.ackedSrc, a.ackedMsgId], [f.src, f.msgId]);
          late Uint8List mac;
          MeshCrypto.roomAckMac(
            h.keys.room(MeshCrypto.meshRoomName)!,
            h.link.nodeInfo!.nodeId,
            f.src,
            f.msgId,
          ).then((v) => mac = v);
          fake.flushMicrotasks();
          expect(a.mac, mac);
          // The message shows its send time from sent_at.
          final m = h.store
              .conversation(ChatService.meshRoomId)!
              .messages
              .firstWhere((m) => m.msgId == f.msgId);
          expect(m.sentAt, DateTime.fromMillisecondsSinceEpoch(1797457260000));
          h.link.disconnect();
          h.service.dispose();
        });
      },
    );

    test('a relayed room text is shown but not ACKed (the ACK has TTL 0)', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        h.link.hearFrame(meshText(h, fake, 0x51000009, ttl: 2));
        fake.elapse(const Duration(seconds: 10));
        expect(acksSent(h), isEmpty);
        expect(
          h.store
              .conversation(ChatService.meshRoomId)!
              .messages
              .where((m) => m.msgId == 0x51000009),
          hasLength(1),
        );
        h.link.disconnect();
        h.service.dispose();
      });
    });

    test('in a crowd only about 6 of N direct neighbours ACK', () {
      // 60 boards heard directly: p = 6/60, so over 200 texts about 20 ACKs.
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        for (var i = 0; i < 60; i++) {
          h.link.hearFrame(
            Frame(
              type: FrameType.ping,
              ttl: 3,
              src: 0x3000 + i,
              dst: broadcastId,
              msgId: 0x0E000000 + i,
              payload: Uint8List(0),
            ),
          );
        }
        for (var i = 0; i < 200; i++) {
          h.link.hearFrame(meshText(h, fake, 0x52000000 + i));
        }
        fake.elapse(const Duration(seconds: 10));
        expect(acksSent(h).length, inInclusiveRange(5, 45));
        h.link.disconnect();
        h.service.dispose();
      });
    });

    test('a room text from the board inbox: received time = when the board '
        'heard it, "delayed" label, no stale ACK', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final f = meshText(h, fake, 0x51000010);
        h.link.storedFrame(f, 600); // heard 10 min ago, phone was away
        fake.elapse(const Duration(seconds: 10));
        final m = h.store
            .conversation(ChatService.meshRoomId)!
            .messages
            .firstWhere((m) => m.msgId == f.msgId);
        expect(m.at, h.link.now().subtract(const Duration(seconds: 610)));
        expect(m.rssi, -95);
        expect(acksSent(h), isEmpty);
        h.link.disconnect();
        h.service.dispose();
      });
    });

    test('two ACKs from others heard first: no ACK of our own', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final f = meshText(h, fake, 0x51000002);
        h.link.hearFrame(f);
        h.link.hearFrame(ackFrom(h, fake, 0x0C01, f));
        h.link.hearFrame(ackFrom(h, fake, 0x0C02, f));
        fake.elapse(const Duration(seconds: 10));
        expect(acksSent(h), isEmpty);
        h.link.disconnect();
        h.service.dispose();
      });
    });

    test('one ACK heard is not enough: we still ACK', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final f = meshText(h, fake, 0x51000003);
        h.link.hearFrame(f);
        h.link.hearFrame(ackFrom(h, fake, 0x0C01, f));
        fake.elapse(const Duration(seconds: 10));
        expect(acksSent(h), hasLength(1));
        h.link.disconnect();
        h.service.dispose();
      });
    });

    test('a retry (same msg_id, new nonce) is shown once and ACKed again', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        h.link.hearFrame(meshText(h, fake, 0x51000004, nonceByte: 1));
        fake.elapse(const Duration(seconds: 7));
        h.link.hearFrame(meshText(h, fake, 0x51000004, nonceByte: 2));
        fake.elapse(const Duration(seconds: 7));
        final shown = h.store
            .conversation(ChatService.meshRoomId)!
            .messages
            .where((m) => m.msgId == 0x51000004);
        expect(shown, hasLength(1));
        expect(acksSent(h), hasLength(2));
        h.link.disconnect();
        h.service.dispose();
      });
    });

    test('a forged ROOM_ACK (bad MAC) does not mark our message delivered', () {
      fakeAsync((fake) {
        final h = Harness(fake, lossyWorld, identity);
        h.connect(fake);
        h.service.sendText(ChatService.meshRoomId, 'mine');
        fake.elapse(const Duration(seconds: 1));
        final msg = h.store.conversation(ChatService.meshRoomId)!.messages.last;
        h.link.hearFrame(
          Frame(
            type: FrameType.roomAck,
            ttl: 0,
            src: 0x0BAD,
            dst: broadcastId,
            msgId: 77,
            payload: RoomAckPayload(
              roomTag: h.store.conversation(ChatService.meshRoomId)!.roomTag!,
              ackedSrc: h.link.nodeInfo!.nodeId,
              ackedMsgId: msg.msgId,
              mac: Uint8List(8),
            ).encode(),
          ),
        );
        fake.elapse(const Duration(milliseconds: 100));
        expect(msg.status, DeliveryStatus.transmitted);
        expect(msg.heardBy, 0);
        h.link.disconnect();
        h.service.dispose();
      });
    });
  });

  test('a recorded ROOM_ACK sent again from other boards counts once', () {
    fakeAsync((fake) {
      final h = Harness(fake, lossyWorld, identity);
      h.connect(fake);
      h.service.sendText(ChatService.meshRoomId, 'mine');
      fake.elapse(const Duration(seconds: 1));
      final conv = h.store.conversation(ChatService.meshRoomId)!;
      final msg = conv.messages.last;
      final me = h.link.nodeInfo!.nodeId;
      late Uint8List mac;
      MeshCrypto.roomAckMac(
        h.keys.room(conv.title)!,
        0x0C01,
        me,
        msg.msgId,
      ).then((m) => mac = m);
      fake.flushMicrotasks();
      void ack(int src, {int ttl = 0}) {
        h.link.hearFrame(
          Frame(
            type: FrameType.roomAck,
            ttl: ttl,
            src: src,
            dst: broadcastId,
            msgId: 7000 + src + ttl,
            payload: RoomAckPayload(
              roomTag: conv.roomTag!,
              ackedSrc: me,
              ackedMsgId: msg.msgId,
              mac: mac,
            ).encode(),
          ),
        );
        fake.elapse(const Duration(milliseconds: 100));
      }

      ack(0x0C01, ttl: 1);
      expect(msg.heardBy, 0, reason: 'a real one goes one hop');
      ack(0x0C01);
      expect(msg.heardBy, 1);
      ack(0x0C02);
      ack(0x0C03);
      expect(msg.heardBy, 1);
      h.link.disconnect();
      h.service.dispose();
    });
  });

  test('someone heard again right away is not saved again', () async {
    final repo = _CountingRepository();
    final store = ChatStore(
      me: const LocalUser(userId: 1, nickname: 'You'),
      repo: repo,
    );
    final t0 = DateTime(2026, 12, 26);
    var redrawn = 0;
    store.addListener(() => redrawn++);
    void hear(int second, {String name = 'Sam'}) => store.upsertPeer(
      Peer(
        userId: 9,
        nickname: name,
        nodeId: 0x0C01,
        publicKey: Uint8List(32),
        lastSeen: t0.add(Duration(seconds: second)),
      ),
    );
    for (var s = 0; s < 10; s++) {
      hear(s);
    }
    await store.flush();
    expect([repo.peerWrites, redrawn], [1, 1]);
    expect(store.peer(9)!.lastSeen, t0.add(const Duration(seconds: 9)));
    hear(10);
    hear(11, name: 'Sam B'); // news is saved at once
    await store.flush();
    expect([repo.peerWrites, redrawn], [3, 3]);
  });

  test(
    'DM waiting for its ACK goes again at once when the recipient announces',
    () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final samPeer = h.peerNamed('Sam'); // out of range: no ACK
        final sam = h.store.peer(samPeer.userId)!;
        final convId = h.service.openDirect(sam);
        h.service.sendText(convId, 'you there?');
        fake.elapse(const Duration(seconds: 2));
        final msg = h.store.conversation(convId)!.messages.first;
        expect(h.service.attemptsFor(msg.msgId), 1);
        // Sam's announce is heard 2 s in, long before the 8 s wait ends.
        h.link.hearFrame(h.world.announceFrame(samPeer));
        fake.elapse(const Duration(seconds: 1));
        expect(h.service.attemptsFor(msg.msgId), 2);
        h.link.disconnect();
        h.service.dispose();
      });
    },
  );

  test('a DM that failed is sent once more when the recipient announces, '
      'keeping its original send time', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final samPeer = h.peerNamed('Sam');
      final sam = h.store.peer(samPeer.userId)!;
      final convId = h.service.openDirect(sam);
      h.service.sendText(convId, 'meet at gate B');
      fake.elapse(const Duration(minutes: 3));
      final msg = h.store.conversation(convId)!.messages.first;
      expect(msg.status, DeliveryStatus.failed);
      final before = h.link.sent.where((s) => s.msgId == msg.msgId).length;
      h.link.hearFrame(h.world.announceFrame(samPeer));
      fake.elapse(const Duration(seconds: 1));
      final sends = h.link.sent.where((s) => s.msgId == msg.msgId).toList();
      expect(sends.length, before + 1);
      expect(msg.status, isNot(DeliveryStatus.failed));
      // Only once: a second announce doesn't resend it again after it fails.
      fake.elapse(const Duration(minutes: 3));
      h.link.hearFrame(h.world.announceFrame(samPeer));
      fake.elapse(const Duration(seconds: 1));
      expect(
        h.link.sent.where((s) => s.msgId == msg.msgId).length,
        sends.length + 3, // the resend's own 3 retries, nothing more
      );
      h.link.disconnect();
      h.service.dispose();
    });
  });

  test(
    'crosstalk (fix 7): other groups and forged frames are never shown',
    () async {
      Frame roomFrame(int tag, Uint8List ct, int id) => Frame(
        type: FrameType.roomMsg,
        ttl: 2,
        src: 0x0BAD,
        dst: 0xFFFF,
        msgId: id,
        payload: RoomMsgPayload(
          roomTag: tag,
          nonce: Uint8List(nonceLength),
          ciphertext: ct,
        ).encode(),
      );
      // A properly sealed message of a group this phone never joined (#crew).
      final crewKey = await MeshCrypto.roomKey('#crew', 'backstage');
      final inner = InnerPlaintext(
        sender: 0x01020304,
        sentAt: 0,
        text: 'other group secret',
      ).encode();
      final crewTag = MeshCrypto.roomTag(crewKey);
      final ad = roomFrame(
        crewTag,
        Uint8List(inner.length + macTagLength),
        2,
      ).associatedData();
      final sealed = await MeshCrypto.seal(
        crewKey,
        Uint8List(nonceLength),
        inner,
        ad,
      );
      final otherGroup = roomFrame(crewTag, sealed, 2);

      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final convsBefore = h.store.allConversations.length;
        final meshTag = h.store.conversation(ChatService.meshRoomId)!.roomTag!;
        // #mesh's room tag, but the ciphertext fails authentication.
        final forged = roomFrame(
          meshTag,
          Uint8List(60)..fillRange(0, 60, 7),
          1,
        );
        final eventsBefore = h.events.length;
        h.link.hearFrame(forged);
        h.link.hearFrame(otherGroup);
        fake.elapse(const Duration(milliseconds: 500));
        expect(h.store.allConversations.length, convsBefore);
        final shown = h.store.allConversations.expand((c) => c.messages);
        expect(shown.where((m) => m.text == 'other group secret'), isEmpty);
        // Nothing from the other group's sender, and no event about either.
        expect(shown.where((m) => m.senderUserId == 0x01020304), isEmpty);
        expect(h.events.length, eventsBefore);

        // Control: the same path does deliver a real #mesh message.
        final meshKey = h.keys.room(MeshCrypto.meshRoomName)!;
        final meshInner = InnerPlaintext(
          sender: 0x01020304,
          sentAt: 0,
          text: 'same group',
        ).encode();
        Uint8List? meshCt;
        MeshCrypto.seal(
          meshKey,
          Uint8List(nonceLength),
          meshInner,
          roomFrame(
            meshTag,
            Uint8List(meshInner.length + macTagLength),
            3,
          ).associatedData(),
        ).then((v) => meshCt = v);
        fake.flushMicrotasks();
        fake.elapse(const Duration(milliseconds: 10));
        h.link.hearFrame(roomFrame(meshTag, meshCt!, 3));
        fake.elapse(const Duration(milliseconds: 500));
        expect(
          h.store.allConversations
              .expand((c) => c.messages)
              .where((m) => m.text == 'same group'),
          hasLength(1),
        );
        h.link.disconnect();
        h.service.dispose();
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

      // Scanned again: you already have them.
      expect(
        h.service.verifyScanned(VerifyCode.encode(stranger)),
        VerifyOutcome.alreadySaved,
      );
      final newCode = Uint8List(8)..fillRange(0, 8, 5);
      expect(
        h.service.verifyScanned(
          VerifyCode.encode(ada.publicKey, profileCode: newCode),
        ),
        VerifyOutcome.alreadyContact,
      );
      expect(
        h.store.peer(ada.userId)!.profileCode,
        base64Url.encode(newCode),
        reason: 'a code they reset still replaces the old one',
      );
      h.store.setVerified(ada.userId, false);
      expect(h.service.verifyScanned(adaCode), VerifyOutcome.verified);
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
}
