// Phones carry sealed DMs for people out of reach (PROTOCOL.md §7.7).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/link/couriers.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/format.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/lora_air.dart';

void main() {
  late DemoWorld world;
  late List<Identity> ids;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < 4; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(80 + i)),
    ];
    await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
  });

  /// One and Four have no board; Two and Three do. One met Three through Two,
  /// who has walked off since: now One only has Four nearby.
  (List<App>, FakeAir, LoraAir) alone(FakeAsync fake) {
    final air = FakeAir();
    final lora = LoraAir();
    final apps = [
      for (final (i, n) in ['One', 'Two', 'Three', 'Four'].indexed)
        App(fake, air, n, ids[i], world),
    ];
    for (final n in ['One', 'Two', 'Four']) {
      air.tooFar.add({'Three', n});
    }
    lora
      ..give(apps[1], 0x0202)
      ..give(apps[2], 0x0303);
    apps[0].link.setUsePhones(true);
    apps[3].link.setUsePhones(true);
    fake.elapse(const Duration(minutes: 2));
    air
      ..part('One', 'Two')
      ..part('Four', 'Two');
    fake.elapse(const Duration(minutes: 1));
    return (apps, air, lora);
  }

  int carries(App a) => a.link.bridge!.couriers.length;

  test('A10: a DM walks to a bridge, and its receipt walks back', () {
    fakeAsync((fake) {
      final ([one, two, three, four], air, _) = alone(fake);
      one.chat.sendText(one.dm(three), 'meet at the gate');
      fake.elapse(const Duration(minutes: 4));
      final m = one.withApp(three).single;
      expect(m.status, DeliveryStatus.transmitted);
      expect(m.carriedBy, 1);
      expect(formatOutgoingTimes(m), endsWith(' · carried by 1 phone'));
      expect(carries(four), 1);
      expect(
        four.store.allConversations.expand((c) => c.messages),
        isEmpty,
        reason: "Four can't read it",
      );

      air.part('One', 'Four');
      fake.elapse(const Duration(minutes: 30));
      expect(three.withApp(one), isEmpty);
      air.meet('Four', 'Two');
      fake.elapse(const Duration(minutes: 1));
      expect(three.withApp(one).single.text, 'meet at the gate');
      expect(one.withApp(three).single.status, DeliveryStatus.transmitted);

      // Four swapped the DM for its receipt.
      expect(carries(four), 1);
      air
        ..part('Four', 'Two')
        ..meet('One', 'Four');
      fake.elapse(const Duration(minutes: 2));
      expect(one.withApp(three).single.status, DeliveryStatus.delivered);
      expect([for (final a in [two, four]) carries(a)], [0, 0]);
      expect(three.withApp(one), hasLength(1));
    });
  });

  test('its board was off for hours: it arrives once they are heard', () {
    fakeAsync((fake) {
      final ([one, two, three, _], air, lora) = alone(fake);
      air.meet('One', 'Two');
      fake.elapse(const Duration(minutes: 2));
      lora.lost = (f, to) => to == 0x0303 || f.src == 0x0303;
      one.chat.sendText(one.dm(three), 'where are you?');
      fake.elapse(const Duration(hours: 3));
      expect(three.withApp(one), isEmpty);
      expect(one.withApp(three).single.carriedBy, greaterThan(0));
      lora.lost = (_, _) => false;
      three.chat.announceNow();
      fake.elapse(const Duration(minutes: 2));
      expect(three.withApp(one).single.text, 'where are you?');
      expect(one.withApp(three).single.status, DeliveryStatus.delivered);
      expect(carries(two), 0);
    });
  });

  test('a lost receipt: the courier brings the DM again, and it is answered',
      () {
    fakeAsync((fake) {
      final ([one, _, three, four], air, lora) = alone(fake);
      one.chat.sendText(one.dm(three), 'hi');
      fake.elapse(const Duration(minutes: 4));
      air.part('One', 'Four');
      // Four's board is back. Three gets the DM, but its answer is lost.
      lora
        ..lost = ((f, _) => f.src == 0x0303)
        ..give(four, 0x0404);
      fake.elapse(const Duration(minutes: 5));
      expect(three.withApp(one).single.text, 'hi');
      expect(four.link.bridge!.couriers.length, 1);
      lora.lost = (_, _) => false;
      air.meet('One', 'Four');
      fake.elapse(const Duration(minutes: 12));
      expect(one.withApp(three).single.status, DeliveryStatus.delivered);
      expect(three.withApp(one), hasLength(1), reason: 'shown once');
      expect(carries(four), 0);
    });
  });

  test('delivered another way: phones that took a copy hear of it', () {
    fakeAsync((fake) {
      // One is linked to Four and Two; only Two knows a way to Three.
      final ([one, two, three, four], air, _) = alone(fake);
      air
        ..meet('One', 'Two')
        ..meet('Three', 'Two')
        ..part('Four', 'Two');
      three.link.setUsePhones(true);
      fake.elapse(const Duration(minutes: 2));
      one.chat.sendText(one.dm(three), 'hi');
      fake.elapse(const Duration(seconds: 10));
      expect(one.withApp(three).single.status, DeliveryStatus.delivered);
      expect([carries(two), carries(four)], [0, 0]);
    });
  });

  test('the switch off: nothing is carried', () {
    fakeAsync((fake) {
      final ([one, _, three, four], _, _) = alone(fake);
      one.chat.sendText(one.dm(three), 'hi');
      fake.elapse(const Duration(seconds: 5));
      expect(carries(four), 1);
      four.link.bridge!.enabled = false;
      expect(carries(four), 0);
      one.chat.sendText(one.dm(three), 'hi again');
      fake.elapse(const Duration(seconds: 5));
      expect(carries(four), 0);
    });
  });

  test('after a day without an answer the DM has failed', () {
    fakeAsync((fake) {
      final ([one, _, three, four], air, _) = alone(fake);
      one.chat.sendText(one.dm(three), 'hi');
      fake.elapse(const Duration(minutes: 4));
      air.part('One', 'Four');
      fake.elapse(const Duration(hours: 23));
      expect(one.withApp(three).single.status, DeliveryStatus.transmitted);
      expect(carries(four), 1);
      fake.elapse(const Duration(hours: 1));
      expect(one.withApp(three).single.status, DeliveryStatus.failed);
      expect(carries(four), 0);
    });
  });

  test('a carried DM is still carried after the app restarts', () async {
    final repo = MemoryChatRepository();
    const me = LocalUser(userId: 1, nickname: 'You');
    final store = ChatStore(me: me, repo: repo);
    final conv = store.ensureDirect(
      Peer(
        userId: 2,
        nickname: 'Ada',
        nodeId: 2,
        publicKey: Uint8List(32),
        lastSeen: DateTime(2026),
      ),
    );
    for (final id in [1, 2]) {
      store.addMessage(
        conv.id,
        ChatMessage(
          msgId: id,
          text: '$id',
          outgoing: true,
          at: DateTime(2026, 12, 27, 12, id),
          senderUserId: 1,
          senderName: 'You',
          status: DeliveryStatus.transmitted,
        ),
      );
    }
    store.setCarriedBy(2, 3);
    await store.flush();
    final again = ChatStore(me: me, repo: repo)..hydrate(await repo.load());
    final [a, b] = again.conversation(conv.id)!.messages;
    expect(a.status, DeliveryStatus.failed);
    expect((b.status, b.carriedBy), (DeliveryStatus.transmitted, 3));
    expect(formatOutgoingTimes(b), endsWith(' · carried by 3 phones'));
  });

  group('Couriers', () {
    late DateTime clock;
    late Set<int> near;
    late List<(int, Frame)> given;
    late List<Frame> onAir;
    late List<DateTime> sentAt;
    late bool board;
    late bool works;
    late Couriers c;
    Frame dm(int src, int id, {int n = 0}) => Frame(
      type: FrameType.dm,
      ttl: 3,
      flags: FrameFlags.needsLora,
      src: src,
      dst: 9,
      msgId: id,
      payload: Uint8List(40)..[39] = n,
    );
    Future<void> later(Duration d) {
      clock = clock.add(d);
      c.check();
      return pumpEventQueue();
    }

    Frame to(int user, int id, {int src = 5}) => Frame(
      type: FrameType.dm,
      ttl: 3,
      flags: FrameFlags.needsLora,
      src: src,
      dst: phoneIdOf(user),
      msgId: id,
      payload: DmPayload(
        toUser: user,
        nonce: Uint8List(12),
        ciphertext: Uint8List(30),
      ).encode(),
    );

    setUp(() {
      clock = DateTime(2026, 12, 27, 20);
      near = {};
      given = [];
      onAir = [];
      sentAt = [];
      board = false;
      works = true;
      c = Couriers(
        now: () => clock,
        near: () => near,
        give: (u, f) async {
          given.add((u, f));
          return works;
        },
        toBoard: (f) {
          if (!board) return null;
          onAir.add(f);
          sentAt.add(clock);
          return Future.value(works);
        },
      );
    });
    tearDown(() => c.dispose());

    test('each phone gets it once, after a minute, never its sender', () async {
      const a = 0x50000, b = 0x60000, d = 0x70000;
      c.keep(dm(phoneIdOf(a), 1));
      near = {a, b};
      await later(const Duration(seconds: 59));
      expect(given, isEmpty);
      await later(const Duration(seconds: 1));
      near = {a, b, d};
      await later(const Duration(minutes: 5));
      expect(given.map((g) => g.$1), [b, d]);
      expect(given.first.$2.ttl, 6);
      expect(given.first.$2.flags, FrameFlags.needsLora);
    });

    test('its own board sends it 3 times, 10 minutes apart', () async {
      c.keep(dm(5, 1));
      await later(const Duration(minutes: 2));
      expect(onAir, isEmpty);
      board = true;
      for (var i = 0; i < 60; i++) {
        await later(const Duration(minutes: 1));
      }
      expect(onAir, hasLength(3));
      for (var i = 1; i < 3; i++) {
        expect(
          sentAt[i].difference(sentAt[i - 1]),
          greaterThanOrEqualTo(Couriers.boardEvery),
        );
      }
    });

    test("what didn't get there doesn't count", () async {
      c.keep(to(0x60000, 1));
      near = {0x70000};
      board = true;
      works = false;
      for (var i = 0; i < 20; i++) {
        await later(const Duration(minutes: 1));
      }
      expect(given, hasLength(20));
      expect(onAir, hasLength(20));
      works = true;
      for (var i = 0; i < 60; i++) {
        await later(const Duration(minutes: 1));
      }
      expect(given, hasLength(21));
      expect(onAir, hasLength(23));
    });

    test('a receipt stays until its sender really has it', () async {
      c.keep(to(0x60000, 1, src: phoneIdOf(0x50000)));
      Frame receipt(int src) => Frame(
        type: FrameType.dmAck,
        ttl: 3,
        src: src,
        dst: phoneIdOf(0x50000),
        msgId: 2,
        payload: DmAckPayload(
          toUser: 0x50000,
          ackedMsgId: 1,
          mac: Uint8List(8),
        ).encode(),
      );
      c.onAck(receipt(77));
      near = {0x70000};
      await later(const Duration(minutes: 1));
      expect(given.single.$2.type, FrameType.dm, reason: 'not from there');
      c.onAck(receipt(phoneIdOf(0x60000)));
      expect(c.length, 1, reason: 'the receipt instead of the DM');
      near = {0x50000};
      works = false;
      await later(const Duration(minutes: 1));
      expect(c.length, 1);
      works = true;
      await later(const Duration(minutes: 1));
      expect(c.length, 0);
    });

    test('two people with one phone id: the other one gets it', () async {
      c.keep(to(0x60002, 1, src: phoneIdOf(0x60001)));
      near = {0x60001, 0x60002};
      await later(const Duration(minutes: 1));
      expect(given.single.$1, 0x60002);
    });

    test('it goes out when its recipient is heard, at most 5 times more', () async {
      c
        ..keep(to(0x60000, 1))
        ..keep(to(0x70000, 2));
      board = true;
      c.onHeard(0x60000);
      expect(onAir, isEmpty, reason: 'it was only just sent');
      for (var i = 0; i < 10; i++) {
        clock = clock.add(const Duration(minutes: 10));
        c.onHeard(0x60000);
        await pumpEventQueue();
      }
      expect(onAir.map((f) => f.msgId), [1, 1, 1, 1, 1]);
      clock = clock.add(Couriers.keepFor);
      c.onHeard(0x70000);
      expect(onAir, hasLength(5), reason: 'too old by now');
    });

    test('limits: 10 per sender, 50 in all, a retry replaces the old one', () async {
      Frame? kept;
      c
        ..onKept = ((x) => kept = x.frame)
        ..keep(dm(5, 1))
        ..keep(dm(5, 1, n: 1));
      expect(c.length, 1);
      expect(kept!.payload.last, 1);
      kept = null;
      c.keep(dm(5, 1, n: 1));
      expect(kept, isNull, reason: 'the same copy: its day goes on');
      for (var i = 0; i < 30; i++) {
        c.keep(dm(5, 100 + i));
      }
      expect(c.length, 10);
      for (var s = 10; s < 100; s++) {
        c.keep(dm(s, 1));
      }
      expect(c.length, 50);
      await later(const Duration(hours: 24));
      expect(c.length, 0);
    });

    test('saved copies come back; damaged ones are left out', () async {
      final saved = <String, SavedCarried>{};
      c.onKept = (x) => saved[x.key] = x.saved;
      c.keep(dm(5, 1));
      board = true;
      await later(const Duration(minutes: 1));
      final one = saved.values.single;
      expect(one.boardTries, 1);
      final b = Couriers(
        now: () => clock,
        near: () => {6},
        give: (u, f) async {
          given.add((u, f));
          return true;
        },
        toBoard: (_) => null,
      );
      String? dropped;
      b
        ..onDropped = ((k) => dropped = k)
        ..restore([
          one,
          (frame: Uint8List(4), at: clock, boardTries: 0, heardTries: 0),
        ])
        ..check();
      expect(b.length, 1);
      expect(given.single.$1, 6);
      b.clear();
      expect(dropped, saved.keys.single);
      b.dispose();
    });
  });

  test('a restart gives no extra tries, and none too soon', () async {
    var clock = DateTime(2026, 12, 27, 20);
    final sent = <int>[];
    final c = Couriers(
      now: () => clock,
      near: () => const {},
      give: (_, _) async => true,
      toBoard: (f) {
        sent.add(f.msgId);
        return Future.value(true);
      },
    );
    SavedCarried saved(int id, int board, int heard) => (
      frame: Frame(
        type: FrameType.dm,
        ttl: 3,
        src: 5,
        dst: 6,
        msgId: id,
        payload: DmPayload(
          toUser: 0x60000,
          nonce: Uint8List(12),
          ciphertext: Uint8List(30),
        ).encode(),
      ).encode(),
      at: clock.subtract(const Duration(hours: 1)),
      boardTries: board,
      heardTries: heard,
    );
    c.restore([
      saved(1, Couriers.maxBoardTries, Couriers.maxHeardTries),
      saved(2, 2, 0),
    ]);
    clock = clock.add(const Duration(minutes: 9));
    c.check();
    await pumpEventQueue();
    expect(sent, isEmpty);
    clock = clock.add(const Duration(minutes: 1));
    c.check();
    await pumpEventQueue();
    expect(sent, [2]);
    clock = clock.add(const Duration(minutes: 10));
    c
      ..check()
      ..onHeard(0x60000);
    await pumpEventQueue();
    expect(sent, [2, 2], reason: 'heard: once more for 2, never for 1');
    c.dispose();
  });

  test('ChatService and Couriers give up at the same time', () {
    expect(ChatService.carriedFor, Couriers.keepFor);
  });
}
