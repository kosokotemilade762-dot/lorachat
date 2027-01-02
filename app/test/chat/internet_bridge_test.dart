// One phone with signal and a board helps its group (PROTOCOL.md §8.4).
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/protocol/bridge_payload.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/fake_relays.dart';
import '../support/group.dart';
import '../support/lora_air.dart';
import 'location_test.dart' show fixAt, here;

typedef Scene = ({
  App you,
  App sam,
  List<App> helpers,
  LoraAir lora,
  FakeRelays net,
});

void main() {
  late DemoWorld world;
  late List<Identity> ids;
  const names = ['You', 'Sam', 'Ada', 'Mia', 'Kofi'];

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < names.length; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(140 + i)),
    ];
    await groupKey();
  });

  /// You: a board, no signal. Sam: at home, internet only. [helpers]: both.
  Scene scene(FakeAsync fake, {int helpers = 1, bool join = true}) {
    final net = FakeRelays();
    final air = FakeAir();
    final lora = LoraAir();
    final apps = [
      for (final (i, n) in names.take(2 + helpers).indexed)
        App(fake, air, n, ids[i], world, net: net),
    ];
    for (var i = 0; i < apps.length; i++) {
      for (var j = i + 1; j < apps.length; j++) {
        air.tooFar.add({names[i], names[j]});
      }
    }
    net.setOnline('You', false);
    if (join) {
      for (final a in apps) {
        joinGroup(fake, a.chat);
      }
    }
    for (final (i, a) in apps.indexed) {
      if (i != 1) lora.give(a, 0x0101 * (i + 1));
    }
    fake.elapse(const Duration(minutes: 2));
    return (
      you: apps[0],
      sam: apps[1],
      helpers: apps.skip(2).toList(),
      lora: lora,
      net: net,
    );
  }

  List<ChatMessage> room(App a) =>
      a.store.conversation(testGroup)?.messages ?? const [];

  Iterable<BridgedPayload> envelopes(LoraAir lora) =>
      lora.of(FrameType.bridged).map((f) => BridgedPayload.decode(f.payload));

  test('N3: group messages both ways through Ada', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada], :lora, net: _) = scene(fake);
      you.chat.sendText(testGroup, 'we are at the left bar');
      fake.elapse(const Duration(seconds: 10));
      expect(room(sam).single.text, 'we are at the left bar');
      expect(room(sam).single.senderName, 'You');
      expect(room(sam).single.otherBoard, isFalse);
      sam.chat.sendText(testGroup, 'on my way');
      fake.elapse(const Duration(seconds: 20));
      expect(room(you).last.text, 'on my way');
      expect(room(you).last.senderName, 'Sam');
      expect(room(you).last.otherBoard, isFalse, reason: 'not suspicious');
      expect(room(you), hasLength(2));
      expect(room(ada), hasLength(2));
      expect(ada.link.bridge!.helped.today, 2);
      expect(you.link.bridge!.helped.today, 0);
      fake.elapse(const Duration(minutes: 5));
      expect(room(you), hasLength(2));
      expect(room(sam), hasLength(2));
      // His hello, and the message, each once.
      expect(
        envelopes(lora).map((e) => e.type),
        [FrameType.announce, FrameType.roomMsg],
      );
    });
  });

  test('N4: 50 DMs each way are delivered, and Ada sees nothing', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada], lora: _, net: _) = scene(fake);
      // They meet in the group.
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 10));
      sam.chat.sendText(testGroup, 'hi!');
      fake.elapse(const Duration(seconds: 20));
      final inTime = {you: 0, sam: 0};
      for (var i = 0; i < 50; i++) {
        you.chat.sendText(you.dm(sam), 'to Sam $i');
        sam.chat.sendText(sam.dm(you), 'to you $i');
        fake.elapse(const Duration(seconds: 30));
        for (final (me, other) in [(you, sam), (sam, you)]) {
          final m = me.withApp(other).lastWhere((m) => m.outgoing);
          if (m.status == DeliveryStatus.delivered) {
            inTime[me] = inTime[me]! + 1;
          }
        }
      }
      fake.elapse(const Duration(minutes: 2));
      for (final (me, other) in [(you, sam), (sam, you)]) {
        expect(inTime[me], greaterThanOrEqualTo(48), reason: 'within 30 s');
        final all = me.withApp(other);
        expect(all.where((m) => m.outgoing), hasLength(50));
        final got = all.where((m) => !m.outgoing).map((m) => m.text).toList();
        expect(got.toSet(), hasLength(got.length), reason: 'none twice');
        expect(got.length, greaterThanOrEqualTo(48));
      }
      for (final other in [you, sam]) {
        expect(ada.withApp(other), isEmpty);
      }
    });
  });

  test('N11: DMs go to the door only, and find another when it is gone', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada, mia], :lora, :net) = scene(
        fake,
        helpers: 2,
      );
      mia.chat.helpFriends = false; // Ada is the only way in
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 10));
      sam.chat.sendText(testGroup, 'hi!');
      fake.elapse(const Duration(seconds: 20));
      expect(you.chat.through(sam.userId), 'Ada');

      Iterable<Frame> mine() => lora.sent.where(
        (f) => f.type == FrameType.bridged && f.src == 0x0101,
      );
      lora.sent.clear();
      you.chat.sendText(you.dm(sam), 'through Ada');
      fake.elapse(const Duration(seconds: 20));
      expect(you.withApp(sam).last.status, DeliveryStatus.delivered);
      expect(mine().map((f) => f.dst), [0x0303]);
      expect(mine().single.ttl, 0, reason: 'her board is right here');

      // Ada leaves; Mia helps from now on. Two tries, then to everyone.
      net.setOnline('Ada', false);
      lora.lost = (f, to) => f.src == 0x0303 || to == 0x0303;
      mia.chat.helpFriends = true;
      lora.sent.clear();
      you.chat.sendText(you.dm(sam), 'is anyone there?');
      fake.elapse(const Duration(seconds: 1));
      you.chat.sendText(you.dm(sam), 'hello?');
      fake.elapse(const Duration(minutes: 2));
      for (final m in you.withApp(sam).reversed.take(2)) {
        expect(m.status, DeliveryStatus.delivered);
      }
      expect(mine().take(4).map((f) => f.dst).toSet(), {0x0303});
      expect(mine().elementAt(4).dst, broadcastId);
      expect(you.chat.through(sam.userId), 'Mia');
      // Nobody left at all: it says so.
      mia.chat.helpFriends = false;
      you.chat.sendText(you.dm(sam), 'hello?');
      fake.elapse(const Duration(minutes: 3));
      expect(you.withApp(sam).last.status, DeliveryStatus.failed);
      expect(ada.withApp(sam), isEmpty);
    });
  });

  test('N5: three people with signal: it crosses once', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: _, :lora, :net) = scene(fake, helpers: 3);
      you.chat.sendText(testGroup, 'hello home');
      fake.elapse(const Duration(seconds: 20));
      expect(room(sam), hasLength(1));
      lora.sent.clear();
      final before = net.notes.length;
      for (var i = 0; i < 10; i++) {
        sam.chat.sendText(testGroup, 'news $i');
        fake.elapse(const Duration(seconds: 40));
      }
      expect(room(you).where((m) => !m.outgoing), hasLength(10));
      final messages = envelopes(lora).where((e) => e.type == FrameType.roomMsg);
      expect(messages.length, 10);
      // Nobody sent them back up.
      final rooms = net.notes.length - before;
      expect(rooms, lessThanOrEqualTo(10 + 4 * 2));
    });
  });

  test('N6: everybody is online: nothing extra on LoRa', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada], :lora, :net) = scene(fake);
      net.setOnline('You', true);
      fake.elapse(const Duration(minutes: 5));
      you.chat.sendText(testGroup, 'I have signal');
      fake.elapse(const Duration(seconds: 20));
      lora.sent.clear();
      sam.chat.sendText(testGroup, 'good');
      sam.chat.sendText(sam.dm(you), 'see you');
      fake.elapse(const Duration(seconds: 30));
      expect(room(you).last.text, 'good');
      expect(room(ada).last.text, 'good');
      expect(you.withApp(sam).single.text, 'see you');
      expect(envelopes(lora), isEmpty);
    });
  });

  test('N6b: signal lost a moment ago: a DM finds the radio', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [_], lora: _, :net) = scene(fake);
      net.setOnline('You', true);
      fake.elapse(const Duration(minutes: 3));
      you.chat.sendText(testGroup, 'walking in');
      fake.elapse(const Duration(seconds: 20));
      net.setOnline('You', false);
      fake.elapse(const Duration(seconds: 5));
      expect(sam.chat.isOnline(you.userId), isTrue, reason: 'as far as he knows');
      sam.chat.sendText(sam.dm(you), 'which gate?');
      fake.elapse(const Duration(seconds: 40));
      expect(you.withApp(sam).single.text, 'which gate?');
      expect(sam.withApp(you).single.status, DeliveryStatus.delivered);
      // And the group does, once they no longer count as online.
      fake.elapse(const Duration(minutes: 7));
      sam.chat.sendText(testGroup, 'gate B?');
      fake.elapse(const Duration(seconds: 20));
      expect(room(you).last.text, 'gate B?');
    });
  });

  test('N7: signal back after two hours: old messages stay off LoRa', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada], :lora, :net) = scene(fake);
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 20));
      net.setOnline('Ada', false);
      for (var i = 0; i < 24; i++) {
        sam.chat.sendText(testGroup, 'old $i');
        fake.elapse(const Duration(minutes: 5));
      }
      lora.sent.clear();
      net.setOnline('Ada', true);
      fake.elapse(const Duration(minutes: 4));
      expect(room(ada).where((m) => m.text.startsWith('old')), hasLength(24));
      expect(
        envelopes(lora).where((e) => e.type == FrameType.roomMsg),
        isEmpty,
      );
      sam.chat.sendText(testGroup, 'new');
      fake.elapse(const Duration(seconds: 30));
      expect(room(you).last.text, 'new');
    });
  });

  test('a sender with a board: the radio first; gone home: through Ada', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [_, mia], :lora, net: _) = scene(
        fake,
        helpers: 2,
      );
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 20));
      lora.sent.clear();
      mia.chat.sendText(testGroup, 'here too');
      fake.elapse(const Duration(seconds: 30));
      expect(room(you).last.text, 'here too');
      expect(envelopes(lora), isEmpty, reason: 'her own board sent it');
      // She walks off with her board on: still online, out of range.
      lora.lost = (f, to) => f.src == 0x0404 || to == 0x0404;
      mia.chat.sendText(testGroup, 'at the station');
      fake.elapse(const Duration(seconds: 30));
      expect(room(you).last.text, 'at the station');
      expect(room(sam).last.text, 'at the station');
    });
  });

  test('a group on "Radio only" still reaches who is online elsewhere', () {
    fakeAsync((fake) {
      final (:you, sam: _, helpers: [ada, mia], :lora, :net) = scene(
        fake,
        helpers: 2,
      );
      you.chat.sendText(testGroup, 'hi');
      net.setOnline('You', true);
      fake.elapse(const Duration(minutes: 1));
      you.store.setRadioOnly(testGroup, true);
      fake.elapse(const Duration(minutes: 1));
      you.chat.sendText(you.dm(ada), 'just us');
      fake.elapse(const Duration(minutes: 5, seconds: 45));
      expect(ada.chat.isOnline(you.userId), isTrue, reason: 'from the DM');
      lora.lost = (f, to) => f.src == 0x0404 || to == 0x0404;
      mia.chat.sendText(testGroup, 'at the station');
      fake.elapse(const Duration(seconds: 30));
      expect(room(you).last.text, 'at the station');
    });
  });

  test('"Radio only" in between: nothing is tried again', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada], lora: _, :net) = scene(fake);
      for (final r in net.all.values) {
        r.refuses = true;
      }
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 20));
      expect(room(ada), hasLength(1));
      ada.store.setRadioOnly(testGroup, true);
      for (final r in net.all.values) {
        r.refuses = false;
      }
      fake.elapse(const Duration(minutes: 2));
      expect(room(sam), isEmpty);
    });
  });

  test('no relay takes it at first: Ada tries again', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada], lora: _, :net) = scene(fake);
      for (final r in net.all.values) {
        r.refuses = true;
      }
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 50));
      expect(room(ada), hasLength(1));
      expect(room(sam), isEmpty);
      for (final r in net.all.values) {
        r.refuses = false;
      }
      fake.elapse(const Duration(minutes: 1));
      expect(room(sam).single.text, 'hi');
      expect(room(sam).single.senderName, 'You');
    });
  });

  test('N10: an SOS to the group crosses at once; the public one never', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [_], lora: _, :net) = scene(fake);
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 20));
      sam.chat.sendSos(
        active: true,
        fix: fixAt(here),
        groupId: testGroup,
        sosId: 9,
      );
      fake.elapse(const Duration(seconds: 2));
      expect(you.store.activeSos.single.userId, sam.userId);

      final before = net.notes.length;
      you.chat.sendSos(active: true, fix: fixAt(here));
      fake.elapse(const Duration(seconds: 20));
      expect(sam.store.activeSos, isEmpty);
      expect(net.notes.length - before, lessThanOrEqualTo(1)); // a hello
    });
  });

  test('the switch off: Ada passes nothing on', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada], :lora, net: _) = scene(fake);
      ada.chat.helpFriends = false;
      you.chat.sendText(testGroup, 'anyone?');
      sam.chat.sendText(testGroup, 'hello?');
      fake.elapse(const Duration(minutes: 1));
      expect(room(ada), hasLength(2));
      expect(room(sam).where((m) => !m.outgoing), isEmpty);
      expect(room(you).where((m) => !m.outgoing), isEmpty);
      expect(envelopes(lora), isEmpty);
    });
  });

  test('photos, votes, reactions and live positions stay off LoRa', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [_], :lora, net: _) = scene(fake);
      you.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 20));
      sam.chat.react(testGroup, room(sam).single.msgId, 1);
      sam.chat.sendLive(
        testGroup,
        fixAt(here),
        until: sam.link.now().add(const Duration(hours: 1)),
      );
      fake.elapse(const Duration(seconds: 30));
      expect(
        envelopes(lora).where((e) => e.type == FrameType.roomMsg),
        isEmpty,
      );
      expect(room(you), hasLength(1));
    });
  });

  test('a stranger to the group gets and learns nothing', () {
    fakeAsync((fake) {
      final (:you, :sam, helpers: [ada, mia], lora: _, net: _) = scene(
        fake,
        helpers: 2,
      );
      mia.chat.leaveRoom(testGroup);
      ada.chat.helpFriends = false; // only Mia could help now
      fake.elapse(const Duration(seconds: 10));
      you.chat.sendText(testGroup, 'hi');
      sam.chat.sendText(testGroup, 'ho');
      fake.elapse(const Duration(seconds: 30));
      expect(room(sam).where((m) => !m.outgoing), isEmpty);
      expect(room(you).where((m) => !m.outgoing), isEmpty);
    });
  });
}
