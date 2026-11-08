import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/chat/payload_cipher.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/node_link.dart';

const meshTag = 0x6D73;

class Harness {
  Harness(FakeAsync fake) {
    final clock = fake.getClock(DateTime(2026, 11, 8, 20));
    world = DemoWorld(meshRoomTag: meshTag, random: Random(1));
    link = FakeNodeLink(world: world, random: Random(2), now: clock.now);
    store = ChatStore(me: const LocalUser(userId: 0x0BADCAFE, nickname: 'You'));
    service = ChatService(
      link: link,
      store: store,
      cipher: const InsecureDemoCipher(),
      meshRoomTag: meshTag,
      ackTimeout: const Duration(seconds: 10),
      random: Random(3),
    );
    store.events.listen(events.add);
  }
  late final DemoWorld world;
  late final FakeNodeLink link;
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
    ); // connect + announces + PEER replies
  }

  DemoPeer peerNamed(String n) =>
      world.peers.firstWhere((p) => p.nickname == n);
}

void main() {
  test('scan finds demo boards and connect delivers node info and peers', () {
    fakeAsync((fake) {
      final h = Harness(fake);
      h.connect(fake);
      expect(h.link.state, LinkState.connected);
      expect(h.link.nodeInfo?.nodeId, 0x1A2B);
      expect(h.link.batteryMv, FakeNodeLink.fullBatteryMv);
      expect(
        h.store.peers.map((p) => p.nickname),
        containsAll(['Ada', 'Kofi', 'Mia', 'Sam']),
      );
      expect(
        h.store.peers.firstWhere((p) => p.nickname == 'Ada').nodeId,
        0x2E11,
      );
    });
  });

  test('room message: queued -> transmitted (rooms have no ACK)', () {
    fakeAsync((fake) {
      final h = Harness(fake);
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

  test('DM to in-range peer: queued -> transmitted -> delivered', () {
    fakeAsync((fake) {
      final h = Harness(fake);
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
      expect(msg.status, DeliveryStatus.delivered);
      expect(h.events.map((e) => e.kind), contains(ChatEventKind.delivered));
    });
  });

  test(
    'DM to out-of-range peer fails after the ACK timeout, retry re-sends',
    () {
      fakeAsync((fake) {
        final h = Harness(fake);
        h.connect(fake);
        final sam = h.store.peer(h.peerNamed('Sam').userId)!;
        final convId = h.service.openDirect(sam);
        h.service.sendText(convId, 'you there?');
        fake.elapse(const Duration(seconds: 1));
        final msg = h.store.conversation(convId)!.messages.first;
        expect(msg.status, DeliveryStatus.transmitted);
        fake.elapse(const Duration(seconds: 10));
        expect(msg.status, DeliveryStatus.failed);
        expect(h.events.map((e) => e.kind), contains(ChatEventKind.failed));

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
      final h = Harness(fake);
      h.connect(fake);
      h.service.sendText(ChatService.meshRoomId, 'going...');
      fake.flushMicrotasks();
      h.link.simulateSignalLoss();
      fake.flushMicrotasks();
      expect(h.link.state, LinkState.lost);
      expect(
        h.store.conversation(ChatService.meshRoomId)!.messages.last.status,
        DeliveryStatus.failed,
      );
    });
  });

  test('peers chatter in #mesh and count as unread', () {
    fakeAsync((fake) {
      final h = Harness(fake);
      h.connect(fake);
      fake.elapse(const Duration(seconds: 40));
      final room = h.store.conversation(ChatService.meshRoomId)!;
      expect(room.messages.where((m) => !m.outgoing), isNotEmpty);
      expect(room.unread, greaterThan(0));
      expect(room.messages.first.senderName, isIn(['Ada', 'Kofi', 'Mia']));
      expect(room.messages.first.rssi, isNotNull);
      expect(h.events.map((e) => e.kind), contains(ChatEventKind.incoming));
    });
  });

  test('cannot send without a board, or over 140 bytes', () {
    fakeAsync((fake) {
      final h = Harness(fake);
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
