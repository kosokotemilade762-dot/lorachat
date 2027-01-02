// Messages over the internet (PROTOCOL.md §8, docs/design/internet-bridge.md).
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/net/internet_link.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/fake_relays.dart';
import '../support/group.dart';
import '../support/lora_air.dart';
import 'location_test.dart' show fixAt, here;

void main() {
  late DemoWorld world;
  late List<Identity> ids;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < 3; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(90 + i)),
    ];
    await groupKey();
  });

  /// People far from each other, each with internet and no board.
  ({List<App> apps, FakeRelays net}) scene(FakeAsync fake, {int people = 2}) {
    final net = FakeRelays();
    final air = FakeAir();
    final apps = [
      for (final (i, n) in ['Ada', 'Sam', 'Mia'].take(people).indexed)
        App(fake, air, n, ids[i], world, net: net),
    ];
    for (final a in apps) {
      joinGroup(fake, a.chat);
    }
    fake.elapse(const Duration(minutes: 1));
    return (apps: apps, net: net);
  }

  List<ChatMessage> room(App a) =>
      a.store.conversation(testGroup)?.messages ?? const [];

  test('N1: DMs both ways without a board, once each and delivered', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], net: _) = scene(fake);
      // They know each other from the group.
      expect(ada.store.peer(sam.userId)?.nickname, 'Sam');
      expect(ada.chat.isOnline(sam.userId), isTrue);
      for (var i = 0; i < 50; i++) {
        ada.chat.sendText(ada.dm(sam), 'to Sam $i');
        sam.chat.sendText(sam.dm(ada), 'to Ada $i');
        fake.elapse(const Duration(seconds: 3));
      }
      for (final (me, other) in [(ada, sam), (sam, ada)]) {
        final all = me.withApp(other);
        final out = all.where((m) => m.outgoing).toList();
        expect(out, hasLength(50));
        expect(out.every((m) => m.status == DeliveryStatus.delivered), isTrue);
        final got = all.where((m) => !m.outgoing).map((m) => m.text).toList();
        expect(got, hasLength(50));
        expect(got.toSet(), hasLength(50));
      }
    });
  });

  test('N1: a group message, a reaction, a poll and a vote', () {
    fakeAsync((fake) {
      final (apps: [ada, sam, mia], net: _) = scene(fake, people: 3);
      ada.chat.sendText(testGroup, 'who is coming?');
      fake.elapse(const Duration(seconds: 5));
      for (final a in [sam, mia]) {
        expect(room(a).single.text, 'who is coming?');
        expect(room(a).single.missedFrom, isNull);
      }
      expect(room(ada).single.status, DeliveryStatus.transmitted);
      expect(room(ada).single.onNet, isTrue);
      sam.chat.react(testGroup, room(sam).single.msgId, 1);
      mia.chat.sendPoll(testGroup, 'When?', ['8', '9']);
      fake.elapse(const Duration(seconds: 5));
      expect(room(ada).first.reactions, {sam.userId: 1});
      final poll = room(ada).last;
      ada.chat.vote(testGroup, poll.msgId, 1);
      fake.elapse(const Duration(seconds: 5));
      expect(room(mia).last.poll!.counts, [0, 1]);
    });
  });

  test('N2: three hours away: everything is there, in order, once', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      final events = <ChatEvent>[];
      sam.store.events.listen(events.add);
      net.setOnline('Sam', false);
      for (var i = 0; i < 6; i++) {
        ada.chat.sendText(testGroup, 'group $i');
        ada.chat.sendText(ada.dm(sam), 'dm $i');
        fake.elapse(const Duration(minutes: 30));
      }
      final waiting = ada.withApp(sam);
      expect(
        waiting.every((m) => m.status == DeliveryStatus.transmitted && m.onNet),
        isTrue,
        reason: 'on the internet, and not called failed or delivered',
      );
      expect(room(sam), isEmpty);
      net.setOnline('Sam', true);
      fake.elapse(const Duration(minutes: 4));
      expect(room(sam).map((m) => m.text), [
        for (var i = 0; i < 6; i++) 'group $i',
      ]);
      expect(room(sam).first.missedFrom, ChatMessage.fromNet);
      expect(sam.withApp(ada).map((m) => m.text), [
        for (var i = 0; i < 6; i++) 'dm $i',
      ]);
      // One quiet notification for the group.
      expect(
        events.where((e) => e.kind == ChatEventKind.missed).single.count,
        6,
      );
      expect(
        ada.withApp(sam).every((m) => m.status == DeliveryStatus.delivered),
        isTrue,
      );
    });
  });

  test('nobody reads it for a day: failed', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      net.setOnline('Sam', false);
      ada.chat.sendText(ada.dm(sam), 'hello?');
      fake.elapse(const Duration(hours: 23));
      expect(ada.withApp(sam).single.status, DeliveryStatus.transmitted);
      fake.elapse(const Duration(hours: 2));
      expect(ada.withApp(sam).single.status, DeliveryStatus.failed);
    });
  });

  test('N9: nothing of a "Radio only" group, or when switched off', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      ada.store.setRadioOnly(testGroup, true);
      fake.elapse(const Duration(seconds: 5));
      final before = net.notes.length;
      ada.chat.sendText(testGroup, 'just here');
      fake.elapse(const Duration(minutes: 15));
      expect(room(ada), isEmpty, reason: 'there is no radio: refused');
      sam.chat.sendText(testGroup, 'hi Ada');
      fake.elapse(const Duration(seconds: 5));
      expect(room(ada), isEmpty);
      // Sam said hello and wrote; Ada put nothing there.
      expect(net.notes.length - before, lessThanOrEqualTo(4));

      ada.internet!.stop();
      fake.elapse(const Duration(seconds: 1));
      final then = net.notes.length;
      ada.chat.sendText(ada.dm(sam), 'hello?');
      fake.elapse(const Duration(seconds: 30));
      expect(net.notes.length, then);
      for (final r in net.all.values) {
        expect(r.sockets.length, lessThanOrEqualTo(1), reason: 'only Sam');
      }
    });
  });

  test('N10: a public SOS, live positions and timers stay off it', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      // Ada has a board, so that it can be sent at all.
      LoraAir().give(ada, 0x0101);
      fake.elapse(const Duration(seconds: 40));
      final before = net.notes.length;
      ada.chat.sendSos(active: true, fix: fixAt(here));
      ada.chat.sendSos(active: false);
      ada.chat.setTimer(ada.dm(sam), DisappearTimer.hour);
      fake.elapse(const Duration(seconds: 5));
      ada.chat.sendText(ada.dm(sam), 'goes away');
      fake.elapse(const Duration(minutes: 2));
      // Hellos, and the change of the timer with its receipt.
      expect(sam.store.activeSos, isEmpty);
      final texts = sam.withApp(ada).map((m) => m.text);
      expect(texts, isNot(contains('goes away')));
      expect(net.notes.length - before, lessThanOrEqualTo(8));
      // One for the group does go.
      ada.chat.sendSos(
        active: true,
        fix: fixAt(here),
        groupId: testGroup,
        sosId: 77,
      );
      fake.elapse(const Duration(seconds: 5));
      expect(sam.store.activeSos.single.userId, ada.userId);
    });
  });

  test('with a board too: shown once, and the receipt is enough', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], net: _) = scene(fake);
      final lora = LoraAir()
        ..give(ada, 0x0101)
        ..give(sam, 0x0202);
      fake.elapse(const Duration(minutes: 1));
      ada.chat.sendText(ada.dm(sam), 'both ways');
      ada.chat.sendText(testGroup, 'all of you');
      fake.elapse(const Duration(minutes: 2));
      expect(sam.withApp(ada).single.text, 'both ways');
      expect(room(sam).single.text, 'all of you');
      expect(ada.withApp(sam).single.status, DeliveryStatus.delivered);
      // The radio fails from here on: internet brings it, and nothing says
      // "failed".
      lora.lost = (_, _) => true;
      ada.chat.sendText(ada.dm(sam), 'far away');
      fake.elapse(const Duration(seconds: 10));
      expect(sam.withApp(ada).last.text, 'far away');
      expect(ada.withApp(sam).last.status, DeliveryStatus.delivered);
    });
  });

  test('a board that says no does not fail what a relay took', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], net: _) = scene(fake);
      LoraAir().give(ada, 0x0101);
      fake.elapse(const Duration(seconds: 30));
      ada.board.failWrites = true;
      ada.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 5));
      expect(room(ada).single.status, DeliveryStatus.transmitted);
      expect(room(sam).single.text, 'hi');
    });
  });

  test('without internet nothing changes; what was written goes later', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      LoraAir().give(ada, 0x0101);
      fake.elapse(const Duration(seconds: 30));
      net.setOnline('Ada', false);
      fake.elapse(const Duration(seconds: 5));
      ada.chat.sendText(testGroup, 'from the tunnel');
      fake.elapse(const Duration(minutes: 3));
      expect(room(sam), isEmpty);
      expect(room(ada).single.onNet, isFalse);
      net.setOnline('Ada', true);
      fake.elapse(const Duration(minutes: 4));
      expect(room(sam).single.text, 'from the tunnel');
      expect(room(ada).single.onNet, isTrue);
    });
  });

  test('only scanned each other: they meet over the internet', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      final air = FakeAir();
      final ada = App(fake, air, 'Ada', ids[0], world, net: net);
      final sam = App(fake, air, 'Sam', ids[1], world, net: net);
      fake.elapse(const Duration(seconds: 30));
      expect(
        ada.chat.verifyScanned(sam.chat.myVerifyCode),
        VerifyOutcome.savedForLater,
      );
      sam.chat.verifyScanned(ada.chat.myVerifyCode);
      fake.elapse(const Duration(minutes: 11));
      expect(ada.store.peer(sam.userId)?.verified, isTrue);
      ada.chat.sendText(ada.dm(sam), 'hi');
      fake.elapse(const Duration(seconds: 5));
      expect(sam.withApp(ada).single.text, 'hi');
      expect(ada.withApp(sam).single.status, DeliveryStatus.delivered);
    });
  });

  test('a hello sent again by somebody else does not make Sam online', () {
    fakeAsync((fake) {
      final (apps: [ada, sam, mia], net: _) = scene(fake, people: 3);
      late Frame hello;
      mia.internet!.notes.listen((n) {
        if (n.frame.type == FrameType.announce &&
            n.frame.src == phoneIdOf(sam.userId)) {
          hello = n.frame;
        }
      });
      fake.elapse(const Duration(minutes: 6));
      expect(ada.chat.isOnline(sam.userId), isTrue);
      sam.internet!.stop();
      fake.elapse(const Duration(minutes: 10));
      expect(ada.chat.isOnline(sam.userId), isFalse);
      // Another msg_id, or it is known already.
      mia.internet!.put(
        NetBox.room(testGroup, mia.store.conversation(testGroup)!.roomTag!),
        Frame(
          type: hello.type,
          ttl: 0,
          src: hello.src,
          dst: hello.dst,
          msgId: 4242,
          payload: hello.payload,
        ),
      );
      fake.elapse(const Duration(seconds: 5));
      expect(ada.chat.isOnline(sam.userId), isFalse);
    });
  });

  test('without a board a timer can be turned on, and off again', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], net: _) = scene(fake);
      ada.chat.setTimer(testGroup, DisappearTimer.hour);
      fake.elapse(const Duration(seconds: 5));
      final there = sam.store.conversation(testGroup)!;
      expect(there.timer, DisappearTimer.hour);
      expect(ada.chat.worksOnline(ada.store.conversation(testGroup)!), isFalse);
      ada.chat.setTimer(testGroup, DisappearTimer.off);
      fake.elapse(const Duration(seconds: 5));
      expect(there.timer, DisappearTimer.off);
    });
  });

  test('no live share that nobody gets; a pin is fine', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], net: _) = scene(fake);
      String? error;
      ada.chat
          .sendLive(
            testGroup,
            fixAt(here),
            until: ada.link.now().add(const Duration(hours: 1)),
          )
          .then((r) => error = r.$2);
      fake.elapse(const Duration(seconds: 5));
      expect(error, ChatService.needsRadio);
      expect(room(ada), isEmpty);
      ada.chat.sendPin(testGroup, fixAt(here));
      fake.elapse(const Duration(seconds: 5));
      expect(room(sam).single.location?.kind, LocationKind.pin);
    });
  });

  test('the end of a live share stays off it too', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], net: _) = scene(fake);
      LoraAir().give(ada, 0x0101);
      fake.elapse(const Duration(seconds: 40));
      int? id;
      ada.chat
          .sendLive(
            testGroup,
            fixAt(here),
            until: ada.link.now().add(const Duration(hours: 1)),
          )
          .then((r) => id = r.$1);
      fake.elapse(const Duration(seconds: 30));
      final came = <int>[];
      sam.internet!.notes.listen((n) => came.add(n.frame.type));
      ada.chat.endLive(testGroup, id!);
      fake.elapse(const Duration(seconds: 50));
      expect(came.where((t) => t != FrameType.announce), isEmpty);
      expect(room(sam), isEmpty);
    });
  });

  test('a reaction made without internet goes later too', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      LoraAir().give(ada, 0x0101);
      sam.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(minutes: 1));
      net.setOnline('Ada', false);
      fake.elapse(const Duration(seconds: 5));
      ada.chat.react(testGroup, room(ada).single.msgId, 2);
      fake.elapse(const Duration(minutes: 2));
      expect(room(sam).single.reactions, isEmpty);
      net.setOnline('Ada', true);
      fake.elapse(const Duration(minutes: 4));
      expect(room(sam).single.reactions, {ada.userId: 2});
    });
  });

  test('a board that could not send a group SOS, and a relay that did', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], net: _) = scene(fake);
      LoraAir().give(ada, 0x0101);
      fake.elapse(const Duration(seconds: 40));
      ada.board.failWrites = true;
      final steps = <(SendStep, Set<int>?)>[];
      ada.chat.sendSos(
        active: true,
        fix: fixAt(here),
        groupId: testGroup,
        sosId: 5,
        onResult: (step, {phones}) => steps.add((step, phones)),
      );
      fake.elapse(const Duration(seconds: 10));
      expect(sam.store.activeSos.single.userId, ada.userId);
      expect(steps.last.$1, SendStep.sent);
      expect(steps.last.$2, isNotNull, reason: 'not over LoRa');
    });
  });

  test('a chat that was not read online starts from the beginning', () {
    fakeAsync((fake) {
      final (apps: [ada, sam, mia], net: _) = scene(fake, people: 3);
      sam.store.setRadioOnly(testGroup, true);
      fake.elapse(const Duration(minutes: 1));
      for (var i = 0; i < 3; i++) {
        ada.chat.sendText(testGroup, 'news $i');
        fake.elapse(const Duration(minutes: 20));
      }
      expect(room(sam), isEmpty);
      sam.store.setRadioOnly(testGroup, false);
      fake.elapse(const Duration(seconds: 10));
      expect(room(sam), hasLength(3));
      expect(room(mia), hasLength(3));
    });
  });

  test('stopped before the relays were done: nothing is skipped next time', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      final saved = <String>[];
      sam.internet!
        ..onRead = saved.add
        ..stop();
      expect(saved, hasLength(1));
      ada.chat.sendText(testGroup, 'an hour old');
      fake.elapse(const Duration(hours: 1));
      sam.internet!.start();
      fake.elapse(const Duration(milliseconds: 250)); // connected, no more
      sam.internet!.stop();
      expect(saved, hasLength(1), reason: 'not read up to now');
      sam.internet!.start();
      fake.elapse(const Duration(seconds: 10));
      expect(room(sam).single.text, 'an hour old');
    });
  });

  test('my own receipt is tried again, helping friends or not', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      sam.chat.helpFriends = false;
      final before = net.notes.length;
      ada.chat.sendText(ada.dm(sam), 'there?');
      for (var i = 0; i < 300 && net.notes.length == before; i++) {
        fake.elapse(const Duration(milliseconds: 10));
      }
      expect(net.notes, hasLength(before + 1));
      // On its way to Sam. From here on they take nothing.
      for (final r in net.all.values) {
        r.refuses = true;
      }
      fake.elapse(const Duration(seconds: 2));
      expect(sam.withApp(ada), hasLength(1));
      net.setOnline('Ada', false); // so that she doesn't ask again
      fake.elapse(const Duration(seconds: 10));
      expect(net.notes, hasLength(before + 1));
      for (final r in net.all.values) {
        r.refuses = false;
      }
      fake.elapse(const Duration(minutes: 1));
      expect(net.notes, hasLength(before + 2));
    });
  });

  test('a relay learns nothing readable, and every note is as long', () {
    fakeAsync((fake) {
      final (apps: [ada, sam], :net) = scene(fake);
      ada.chat.sendText(ada.dm(sam), 'x');
      ada.chat.sendText(testGroup, 'y' * 130);
      fake.elapse(const Duration(seconds: 5));
      final notes = net.notes;
      expect(notes.map((e) => (e['content']! as String).length).toSet(), {312});
      expect(notes.map((e) => e['pubkey']).toSet(), hasLength(notes.length));
      expect('$notes', isNot(contains('crew')));
    });
  });
}
