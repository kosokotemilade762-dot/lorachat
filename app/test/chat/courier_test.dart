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
    late bool board;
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
    void later(Duration d) {
      clock = clock.add(d);
      c.check();
    }

    setUp(() {
      clock = DateTime(2026, 12, 27, 20);
      near = {};
      given = [];
      onAir = [];
      board = false;
      c = Couriers(
        now: () => clock,
        near: () => near,
        give: (u, f) => given.add((u, f)),
        toBoard: (f) {
          if (board) onAir.add(f);
          return board;
        },
      );
    });
    tearDown(() => c.dispose());

    test('each phone gets it once, after a minute, never its sender', () {
      c.keep(dm(phoneIdOf(5), 1));
      near = {5, 6};
      later(const Duration(seconds: 59));
      expect(given, isEmpty);
      later(const Duration(seconds: 1));
      near = {5, 6, 7};
      later(const Duration(minutes: 5));
      expect(given.map((g) => g.$1), [6, 7]);
      expect(given.first.$2.ttl, 7);
      expect(given.first.$2.flags, FrameFlags.needsLora);
    });

    test('its own board sends it 3 times, 10 minutes apart', () {
      c.keep(dm(5, 1));
      later(const Duration(minutes: 2));
      expect(onAir, isEmpty);
      board = true;
      for (var i = 0; i < 60; i++) {
        later(const Duration(minutes: 1));
      }
      expect(onAir, hasLength(3));
    });

    test('limits: 10 per sender, 50 in all, a retry replaces the old one', () {
      c
        ..keep(dm(5, 1))
        ..keep(dm(5, 1, n: 1));
      expect(c.length, 1);
      for (var i = 0; i < 30; i++) {
        c.keep(dm(5, 100 + i));
      }
      expect(c.length, 10);
      for (var s = 10; s < 100; s++) {
        c.keep(dm(s, 1));
      }
      expect(c.length, 50);
      later(const Duration(hours: 24));
      expect(c.length, 0);
    });

    test('saved copies come back; damaged ones are left out', () {
      final saved = <String, Uint8List>{};
      c.onKept = (x) => saved[x.key] = x.frame.encode();
      c.keep(dm(5, 1));
      final b = Couriers(
        now: () => clock,
        near: () => {6},
        give: (u, f) => given.add((u, f)),
        toBoard: (_) => false,
      );
      String? dropped;
      b
        ..onDropped = ((k) => dropped = k)
        ..restore([
          (saved.values.single, clock.subtract(const Duration(hours: 1))),
          (Uint8List(4), clock),
        ])
        ..check();
      expect(b.length, 1);
      expect(given.single.$1, 6);
      b.clear();
      expect(dropped, saved.keys.single);
      b.dispose();
    });
  });

  test('ChatService and Couriers give up at the same time', () {
    expect(ChatService.carriedFor, Couriers.keepFor);
  });
}
