// Bluetooth and LoRa as one network (PROTOCOL.md §7.7, DECISIONS #118).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/chat/room_invite.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/bridge_payload.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/group.dart';
import '../support/lora_air.dart';
import 'location_test.dart' show fixAt, here;

void main() {
  late DemoWorld world;
  late List<Identity> ids;
  const names = ['One', 'Two', 'Three', 'Four'];

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < names.length; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(60 + i)),
    ];
    await groupKey();
  });

  /// One has no board and is near everyone in [near]; those and Three have
  /// boards. Three is only in LoRa range.
  ({List<App> apps, LoraAir lora}) scene(
    FakeAsync fake, {
    int bridges = 1,
    bool help = true,
  }) {
    final air = FakeAir();
    final lora = LoraAir();
    final one = App(fake, air, 'One', ids[0], world);
    final two = App(fake, air, 'Two', ids[1], world);
    final three = App(fake, air, 'Three', ids[2], world);
    final four = bridges > 1 ? App(fake, air, 'Four', ids[3], world) : null;
    for (final a in [one, two, three, ?four]) {
      joinGroup(fake, a.chat);
    }
    for (final n in ['One', 'Two', 'Four']) {
      air.tooFar.add({'Three', n});
    }
    final near = [two, ?four];
    for (final b in near) {
      b.link.bridge!.enabled = help;
    }
    lora
      ..give(two, 0x0202)
      ..give(three, 0x0303);
    if (four != null) lora.give(four, 0x0404);
    one.link.setUsePhones(true);
    fake.elapse(const Duration(minutes: 2));
    return (apps: [one, two, three, ?four], lora: lora);
  }

  List<String> texts(App a, String chat) =>
      a.store.conversation(chat)?.messages.map((m) => m.text).toList() ??
      const [];

  test('A1, A2: DMs both ways through a stranger, who sees nothing', () {
    fakeAsync((fake) {
      final (apps: [one, two, three], :lora) = scene(fake);
      expect(one.store.peer(three.userId)?.nickname, 'Three');
      expect(three.store.peer(one.userId)?.nickname, 'One');
      expect(one.phones.loraVia, two.userId);
      expect(one.phones.reaches(three.userId), isTrue);
      expect(two.link.bridge!.guests, 1);
      // The groups' first question about places looks like any message.
      final before = two.link.bridge!.helped.today;

      for (var i = 0; i < 50; i++) {
        one.chat.sendText(one.dm(three), 'to three $i');
        fake.elapse(const Duration(seconds: 15));
        three.chat.sendText(three.dm(one), 'to one $i');
        fake.elapse(const Duration(seconds: 15));
      }
      fake.elapse(const Duration(minutes: 1));
      for (final (me, other) in [(one, three), (three, one)]) {
        final all = me.withApp(other);
        final out = all.where((m) => m.outgoing);
        expect(out, hasLength(50));
        expect(out.every((m) => m.status == DeliveryStatus.delivered), isTrue);
        final got = all.where((m) => !m.outgoing).map((m) => m.text).toList();
        expect(got, hasLength(50));
        expect(got.toSet(), hasLength(50));
      }
      expect(two.store.conversation('dm:${one.userId}')?.messages ?? [], isEmpty);
      expect(two.store.conversation('dm:${three.userId}')?.messages ?? [], isEmpty);
      // Two counts them, and keeps no more than the number.
      expect(two.link.bridge!.helped.today - before, 100);
      expect(one.link.bridge!.helped.today, 0);
      // Nothing had to be sent twice.
      final dms = lora.of(FrameType.bridged).where((f) =>
          BridgedPayload.decode(f.payload).type == FrameType.dm);
      expect(dms, hasLength(100));
    });
  });

  test('a lost envelope: the normal retry crosses again', () {
    fakeAsync((fake) {
      final (apps: [one, _, three], :lora) = scene(fake);
      var drop = true;
      lora.lost = (f, _) => drop && f.type == FrameType.bridged;
      one.chat.sendText(one.dm(three), 'hello?');
      fake.elapse(const Duration(seconds: 6));
      expect(three.withApp(one), isEmpty);
      drop = false;
      fake.elapse(const Duration(seconds: 20));
      expect(three.withApp(one).single.text, 'hello?');
      expect(one.withApp(three).single.status, DeliveryStatus.delivered);
    });
  });

  test('the board is busy for a moment: it still crosses', () {
    fakeAsync((fake) {
      final (apps: [one, two, three], lora: _) = scene(fake);
      two.board.failWrites = true;
      one.chat.sendText(testGroup, 'wait for it');
      fake.elapse(const Duration(seconds: 6));
      two.board.failWrites = false;
      fake.elapse(const Duration(seconds: 15));
      expect(texts(three, testGroup), ['wait for it']);
    });
  });

  test("the board's queue is full for a moment: it still crosses, once", () {
    fakeAsync((fake) {
      final (apps: [one, two, three], :lora) = scene(fake);
      lora.sent.clear();
      two.board.queueFull = true;
      one.chat.sendText(testGroup, 'wait for it');
      fake.elapse(const Duration(seconds: 6));
      expect(texts(three, testGroup), isEmpty);
      two.board.queueFull = false;
      fake.elapse(const Duration(seconds: 15));
      expect(texts(three, testGroup), ['wait for it']);
      expect(lora.of(FrameType.bridged), hasLength(1));

      // Switched off and on meanwhile: what was waiting is forgotten.
      two.board.queueFull = true;
      one.chat.sendText(testGroup, 'too late');
      fake.elapse(const Duration(seconds: 4));
      two.link.bridge!
        ..enabled = false
        ..enabled = true;
      two.board.queueFull = false;
      fake.elapse(const Duration(seconds: 40));
      expect(texts(three, testGroup), ['wait for it']);
    });
  });

  test('a board that says nothing: not counted as helped', () {
    fakeAsync((fake) {
      final (apps: [one, two, _], lora: _) = scene(fake);
      final helped = two.link.bridge!.helped;
      final before = helped.today;
      two.board.noTxDone = true;
      one.chat.sendText(testGroup, 'lost on the way');
      fake.elapse(const Duration(seconds: 90));
      expect(helped.today, before);
      two.board.noTxDone = false;
      one.chat.sendText(testGroup, 'this one goes');
      fake.elapse(const Duration(seconds: 10));
      expect(helped.today, before + 1);
    });
  });

  test('A3: group messages, an SOS and its end, both ways', () {
    fakeAsync((fake) {
      final (apps: [one, two, three], lora: _) = scene(fake);
      one.chat.sendText(testGroup, 'from one');
      three.chat.sendText(testGroup, 'from three');
      fake.elapse(const Duration(seconds: 10));
      for (final a in [one, two, three]) {
        expect(texts(a, testGroup).toSet(), {'from one', 'from three'});
        expect(texts(a, testGroup), hasLength(2));
      }
      for (final (from, to) in [(one, three), (three, one)]) {
        int? id;
        from.chat
            .sendSos(active: true, fix: fixAt(here), note: 'n' * 90)
            .then((r) => id = r.$1);
        fake.elapse(const Duration(seconds: 10));
        SharedLocation sos() => to.store
            .conversation(ChatService.meshRoomId)!
            .messages
            .lastWhere((m) => m.senderUserId == from.userId)
            .location!;
        expect(sos().kind, LocationKind.sos);
        expect(sos().note, 'n' * maxSignedSosNoteBytes);
        expect(sos().ended, isFalse);
        expect(sos().proof, SosProof.confirmed);
        from.chat.sendSos(active: false, bubbleId: id);
        fake.elapse(const Duration(seconds: 10));
        expect(sos().ended, isTrue);
      }
    });
  });

  test('the longest reply crosses; a longer one is refused', () {
    fakeAsync((fake) {
      final (apps: [one, _, three], lora: _) = scene(fake);
      three.chat.sendText(three.dm(one), 'question');
      fake.elapse(const Duration(seconds: 10));
      final about = one.withApp(three).single.msgId;
      final chat = one.dm(three);
      String? error;
      one.chat
          .sendText(chat, 'x' * (maxReplyBytes + 1), replyTo: about)
          .then((e) => error = e);
      fake.flushMicrotasks();
      expect(error, 'Message is too long');
      one.chat.sendText(chat, 'y' * maxReplyBytes, replyTo: about);
      one.chat.sendText(chat, 'z' * maxTextBytes);
      fake.elapse(const Duration(seconds: 15));
      expect(three.withApp(one).where((m) => !m.outgoing), hasLength(2));
    });
  });

  test('A4: two bridges: most messages cross LoRa once, all show once', () {
    fakeAsync((fake) {
      final (apps: [one, two, three, four], :lora) = scene(fake, bridges: 2);
      lora.sent.clear();
      for (var i = 0; i < 20; i++) {
        one.chat.sendText(testGroup, 'g$i');
        fake.elapse(const Duration(seconds: 30));
      }
      final crossed = lora
          .of(FrameType.bridged)
          .where((f) =>
              BridgedPayload.decode(f.payload).type == FrameType.roomMsg)
          .length;
      // About one in four times both pick nearly the same moment.
      expect(crossed, inInclusiveRange(20, 32));
      for (final a in [two, three, four]) {
        expect(texts(a, testGroup), [for (var i = 0; i < 20; i++) 'g$i']);
      }
    });
  });

  test('A5: nothing goes back to the network it came from', () {
    fakeAsync((fake) {
      final (apps: [one, _, three, _], :lora) = scene(fake, bridges: 2);
      lora.sent.clear();
      one.chat.sendText(testGroup, 'hi');
      three.chat.sendText(testGroup, 'ho');
      fake.elapse(const Duration(minutes: 5));
      final inner = [
        for (final f in lora.of(FrameType.bridged))
          BridgedPayload.decode(f.payload),
      ];
      expect(inner.where((p) => p.fromBoard), isEmpty);
      final rooms = inner.where((p) => p.type == FrameType.roomMsg);
      expect(rooms.length, inInclusiveRange(1, 2));
    });
  });

  test('A6: with the switch off nothing crosses', () {
    fakeAsync((fake) {
      final (apps: [one, two, three], :lora) = scene(fake, help: false);
      one.chat.sendText(testGroup, 'near only');
      three.chat.sendText(testGroup, 'far only');
      fake.elapse(const Duration(minutes: 1));
      expect(lora.of(FrameType.bridged), isEmpty);
      expect(texts(one, testGroup), ['near only']);
      expect(texts(three, testGroup), ['far only']);
      expect(texts(two, testGroup).toSet(), {'near only', 'far only'});
      expect(one.phones.loraVia, isNull);
    });
  });

  test('someone with a working board is never sent on by a neighbour', () {
    fakeAsync((fake) {
      final (apps: [_, two, three, four], :lora) = scene(fake, bridges: 2);
      lora.sent.clear();
      four.chat.sendText(testGroup, 'mine');
      two.chat.sendText(testGroup, 'also mine');
      fake.elapse(const Duration(seconds: 20));
      expect(texts(three, testGroup), hasLength(2));
      expect(
        lora
            .of(FrameType.bridged)
            .where((f) =>
                BridgedPayload.decode(f.payload).type == FrameType.roomMsg),
        isEmpty,
      );
    });
  });

  test('a new board of their own: DMs stop going through the bridge', () {
    fakeAsync((fake) {
      final (apps: [one, _, three], :lora) = scene(fake);
      lora.give(one, 0x0101);
      fake.elapse(const Duration(minutes: 1));
      expect(one.link.usingPhones, isFalse);
      lora.sent.clear();
      three.chat.sendText(three.dm(one), 'direct');
      fake.elapse(const Duration(seconds: 10));
      expect(one.withApp(three).single.text, 'direct');
      expect(lora.of(FrameType.dm).single.dst, 0x0101);
      expect(lora.of(FrameType.bridged), isEmpty);
    });
  });

  test("a member can't write as another one through an envelope", () {
    fakeAsync((fake) {
      final (apps: [one, two, three, four], :lora) = scene(fake, bridges: 2);
      // Four runs a changed app: an envelope that claims to come from [as].
      Future<void> forge(App as, int msgId) async {
        final inner = InnerPlaintext(
          sender: as.userId,
          sentAt: four.link.now().millisecondsSinceEpoch ~/ 1000,
          text: 'forged $msgId',
        ).encode();
        final nonce = Uint8List(nonceLength)..[0] = msgId;
        Frame frame(Uint8List payload) => Frame(
          type: FrameType.roomMsg,
          ttl: 0,
          src: phoneIdOf(as.userId),
          dst: broadcastId,
          msgId: msgId,
          payload: payload,
        );
        final sealed = await four.chat.cipher.seal(
          testGroup,
          inner,
          nonce: nonce,
          ad: frame(
            Uint8List(2 + nonceLength + inner.length + macTagLength),
          ).associatedData(),
        );
        final room = four.store.conversation(testGroup)!;
        final f = frame(
          RoomMsgPayload(
            roomTag: room.roomTag!,
            nonce: nonce,
            ciphertext: sealed,
          ).encode(),
        );
        await four.link.real.submit(
          BleSend(
            type: FrameType.bridged,
            dst: broadcastId,
            ttl: 3,
            msgId: msgId,
            payload: BridgedPayload.wrap(f, fromBoard: false)!.encode(),
          ),
        );
      }

      forge(two, 7);
      fake.elapse(const Duration(seconds: 5));
      final m = three.store.conversation(testGroup)!.messages.single;
      expect((m.text, m.otherBoard), ('forged 7', true));
      // Somebody who really has no board isn't suspected.
      one.chat.sendText(testGroup, 'really me');
      fake.elapse(const Duration(seconds: 10));
      final real = three.store.conversation(testGroup)!.messages.last;
      expect((real.text, real.otherBoard), ('really me', false));
      expect(lora.of(FrameType.bridged), isNotEmpty);
    });
  });

  test('junk from a phone nearby hardly gets on LoRa', () {
    fakeAsync((fake) {
      final (apps: [one, two, _], :lora) = scene(fake);
      lora.sent.clear();
      for (var i = 0; i < 300; i++) {
        final kind = i.isEven ? FrameType.roomMsg : FrameType.dm;
        one.phones.submit(
          BleSend(
            type: kind,
            dst: i.isEven ? broadcastId : 0x4444,
            ttl: 3,
            msgId: 1000 + i,
            payload: Uint8List(60)..[59] = i % 251,
          ),
        );
        fake.elapse(const Duration(milliseconds: 200));
      }
      fake.elapse(const Duration(minutes: 2));
      // Never more than the burst of 8 and 1 per 5 s, over these 3 minutes.
      expect(lora.of(FrameType.bridged).length, lessThanOrEqualTo(8 + 180 ~/ 5));
      expect(two.link.bridge!.couriers.length, lessThanOrEqualTo(10));
      expect(two.store.conversation(testGroup)!.messages, isEmpty);
    });
  });

  test('a poll too long for the envelope is refused before it shows', () {
    fakeAsync((fake) {
      final (apps: [one, _, _], lora: _) = scene(fake);
      String? room;
      one.chat
          .joinInvite(
            RoomInvite(name: '#crew', key: Uint8List(32), protectedRoom: true),
          )
          .then((id) => room = id);
      fake.elapse(const Duration(seconds: 30));
      String? error;
      one.chat
          .sendPoll(room!, 'q' * 60, [for (final c in 'abcd'.split('')) c * 20])
          .then((e) => error = e);
      fake.elapse(const Duration(seconds: 1));
      expect(error, contains('Bluetooth mode'));
      expect(texts(one, room!), isEmpty);
      one.chat.sendPoll(room!, 'Where?', ['Gate', 'Bar']).then((e) => error = e);
      fake.elapse(const Duration(seconds: 1));
      expect(error, isNull);
    });
  });

  test('the bridge walks away: "LoRa through" goes, and DMs say so', () {
    fakeAsync((fake) {
      final (apps: [one, two, three], lora: _) = scene(fake);
      two.radio.walkAway();
      fake.elapse(const Duration(seconds: 2));
      expect(one.phones.loraVia, isNull);
      expect(one.phones.reaches(three.userId), isFalse);
    });
  });
}
