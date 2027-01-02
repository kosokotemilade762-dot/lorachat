// Two phones of a group give each other what the other one missed
// (docs/design/missed-messages.md part C, PROTOCOL.md §7.8).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/link/phone_transport.dart';
import 'package:lorachat/notify/message_notifier.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/group.dart';
import '../support/lora_air.dart';
import 'replies_reactions_test.dart' show FakeSink;

const _names = ['Ada', 'Kofi', 'Mia'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DemoWorld world;
  late List<Identity> ids;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < _names.length; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(20 + i)),
    ];
    await groupKey();
  });

  /// Each with a board of their own, out of Bluetooth range of each other.
  /// [together]: whose boards hear each other.
  List<App> people(
    FakeAsync fake, {
    Set<String> together = const {},
    Set<String> strangers = const {},
    int chunk = 182,
  }) {
    final air = FakeAir();
    final near = LoraAir();
    final all = [
      for (final (i, n) in _names.indexed) App(fake, air, n, ids[i], world, chunk: chunk),
    ];
    for (final (i, a) in all.indexed) {
      for (final b in _names.skip(i + 1)) {
        air.tooFar.add({_names[i], b});
      }
      (together.contains(_names[i]) ? near : LoraAir()).give(a, 0x0A00 + i);
      if (!strangers.contains(_names[i])) joinGroup(fake, a.chat);
    }
    fake.elapse(const Duration(seconds: 30));
    return all;
  }

  void meet(FakeAsync fake, App a, String an, String bn) {
    a.radio.air.meet(an, bn);
    fake.elapse(const Duration(seconds: 30));
  }

  List<ChatMessage> chat(App a) => a.store.conversation(testGroup)!.messages;
  Set<String> texts(App a) => {for (final m in chat(a)) m.text};

  void say(FakeAsync fake, App a, String text) {
    a.chat.sendText(testGroup, text);
    fake.elapse(const Duration(seconds: 50)); // with its repeats
  }

  test('C1: 30 missed messages are there within 30 s, once each', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = people(fake);
      for (var i = 0; i < 30; i++) {
        say(fake, ada, 'm$i');
      }
      expect(chat(kofi), isEmpty);
      meet(fake, ada, 'Ada', 'Kofi');
      expect(chat(kofi), hasLength(30));
      expect(texts(kofi), {for (var i = 0; i < 30; i++) 'm$i'});
      expect(chat(kofi).every((m) => m.senderUserId == ada.userId), isTrue);
      // None of it went over LoRa, not even a receipt.
      final overLora = kofi.board.writes.whereType<BleSend>().map((m) => m.type);
      expect(overLora, isNot(contains(FrameType.roomAck)));

      // Meeting again brings nothing twice.
      ada.radio.air.part('Ada', 'Kofi');
      fake.elapse(const Duration(minutes: 1));
      meet(fake, ada, 'Ada', 'Kofi');
      expect(chat(kofi), hasLength(30));
      expect(chat(ada), hasLength(30));
    });
  });

  test('missed ones go in their place, marked, with one quiet notification', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = people(fake);
      final sink = FakeSink();
      final n = MessageNotifier(
        store: kofi.store,
        service: kofi.chat,
        sink: sink,
        now: kofi.link.now,
      )..start();
      fake.flushMicrotasks();
      n.didChangeAppLifecycleState(AppLifecycleState.paused);
      say(fake, ada, 'first');
      say(fake, kofi, 'mine');
      ada.chat.sendText(testGroup, 'come now', urgent: true);
      fake.elapse(const Duration(seconds: 50));
      say(fake, kofi, 'mine too');
      expect(sink.shown, isEmpty);
      meet(fake, ada, 'Ada', 'Kofi');
      final all = chat(kofi);
      expect(all.map((m) => m.text), ['first', 'mine', 'come now', 'mine too']);
      expect(all.map((m) => m.missedFrom), ['Ada', null, 'Ada', null]);
      expect(all[2].urgent, isTrue);
      expect(kofi.store.conversation(testGroup)!.unread, 2);

      // C8: no alarm for the urgent one, now or later.
      fake.elapse(const Duration(minutes: 5));
      final alert = sink.shown.single;
      expect([alert.title, alert.body], ['#crew', '2 missed messages']);
      expect([alert.loud, alert.urgent], [false, false]);

      // Live ones alert as always.
      ada.chat.sendText(testGroup, 'live');
      fake.elapse(const Duration(seconds: 10));
      expect(sink.shown.last.body, contains('live'));
      expect(chat(kofi).last.missedFrom, isNull);
      n.dispose();
    });
  });

  test('read before the notification: none', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = people(fake);
      final sink = FakeSink();
      final n = MessageNotifier(
        store: kofi.store,
        service: kofi.chat,
        sink: sink,
        now: kofi.link.now,
      )..start();
      fake.flushMicrotasks();
      n.didChangeAppLifecycleState(AppLifecycleState.paused);
      say(fake, ada, 'first');
      ada.radio.air.meet('Ada', 'Kofi');
      for (var i = 0; i < 600 && chat(kofi).isEmpty; i++) {
        fake.elapse(const Duration(milliseconds: 100));
      }
      kofi.store.markRead(testGroup);
      fake.elapse(const Duration(minutes: 1));
      expect(chat(kofi), hasLength(1));
      expect(sink.shown, isEmpty);
      n.dispose();
    });
  });

  test('some of them read before the notification: it counts the rest', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = people(fake);
      final counts = <int>[];
      final sub = kofi.store.events.listen((e) {
        if (e.kind == ChatEventKind.missed) counts.add(e.count);
      });
      for (var i = 0; i < 5; i++) {
        say(fake, ada, 'm$i');
      }
      ada.radio.air.meet('Ada', 'Kofi');
      for (var i = 0; i < 6000 && chat(kofi).length < 2; i++) {
        fake.elapse(const Duration(milliseconds: 10));
      }
      final read = chat(kofi).length;
      expect(read, lessThan(5));
      kofi.store.markRead(testGroup);
      fake.elapse(const Duration(minutes: 1));
      expect(chat(kofi), hasLength(5));
      expect(counts, [5 - read]);
      sub.cancel();
    });
  });

  test('C2: both missed something: both have all of it', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = people(fake);
      for (var i = 0; i < 5; i++) {
        say(fake, ada, 'a$i');
        say(fake, kofi, 'k$i');
      }
      meet(fake, ada, 'Ada', 'Kofi');
      final all = {for (var i = 0; i < 5; i++) ...['a$i', 'k$i']};
      expect([texts(ada), texts(kofi)], [all, all]);
      expect([chat(ada).length, chat(kofi).length], [10, 10]);
    });
  });

  test('C3: heard over LoRa, passed on by Bluetooth, and replies find it', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, together: {'Ada', 'Mia'});
      say(fake, mia, 'gate C at 9');
      expect(texts(ada), {'gate C at 9'});
      final heard = ada.link.now();
      fake.elapse(const Duration(minutes: 20));
      meet(fake, ada, 'Ada', 'Kofi');
      final got = chat(kofi).single;
      expect(got.senderUserId, mia.userId);
      expect(got.msgId, chat(mia).single.msgId);
      expect(got.at.difference(heard).inMinutes.abs(), lessThan(2));

      ada.chat.sendText(testGroup, 'ok', replyTo: got.msgId);
      fake.elapse(const Duration(seconds: 10));
      final reply = chat(kofi).last;
      expect(reply.text, 'ok');
      expect(kofi.store.findMessage(testGroup, reply.replyTo!), got);
    });
  });

  test('C4: it goes on to somebody who is only linked to us', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake);
      say(fake, ada, 'gate C at 9');
      meet(fake, kofi, 'Kofi', 'Mia');
      expect(chat(mia), isEmpty);
      meet(fake, ada, 'Ada', 'Kofi');
      expect(texts(kofi), {'gate C at 9'});
      expect(chat(mia).single.missedFrom, 'Kofi');
      expect(chat(mia).single.senderUserId, ada.userId);
      expect(chat(ada), hasLength(1));
    });
  });

  test('a phone that restarted gets it again, also if we saw no goodbye', () {
    fakeAsync((fake) {
      for (final (mine, theirs) in [(0, 1), (1, 0)]) {
        final all = people(fake);
        final (us, them) = (all[mine], all[theirs]);
        final air = us.radio.air;
        air.meet('Ada', 'Kofi');
        fake.elapse(const Duration(minutes: 1));
        say(fake, us, 'gate C');
        expect(chat(them), hasLength(1));
        // The app is closed: our side of the link doesn't notice.
        air.links.clear();
        them
          ..chat.dispose()
          ..phones.dispose();
        air.phones.remove(them.radio);
        final again = App(fake, air, them.radio.name, ids[theirs], world);
        again.link.setUsePhones(true);
        joinGroup(fake, again.chat);
        fake.elapse(const Duration(seconds: 40));
        expect(chat(again).map((m) => m.text), contains('gate C'));
      }
    });
  });

  test('C9: a live message waits for at most one from a sync', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = people(fake, chunk: 20);
      for (var i = 0; i < 40; i++) {
        say(fake, ada, 'm$i');
      }
      final got = <PhoneMessage>[];
      final joiner = PhoneJoiner();
      kofi.radio.events.listen((e) {
        final whole = e is PhoneData ? joiner.add(e.chunk) : null;
        final m = whole == null ? null : PhoneMessage.decode(whole);
        if (m != null) got.add(m);
      });
      ada.radio.air.meet('Ada', 'Kofi');
      for (var i = 0; i < 1200 && got.whereType<HistItem>().length < 5; i++) {
        fake.elapse(const Duration(milliseconds: 50));
      }
      expect(got.whereType<HistItem>().length, greaterThanOrEqualTo(5));
      final before = got.length;
      ada.chat.sendText(ada.dm(kofi), 'where are you?');
      fake.elapse(const Duration(seconds: 1));
      final next = got.skip(before).toList();
      final dm = next.indexWhere(
        (m) =>
            m is PhoneFrame && Frame.decode(m.raw).type == FrameType.dm,
      );
      expect(dm, isNonNegative);
      // The one being written, and the one that was next in line.
      expect(next.take(dm).whereType<HistItem>().length, lessThanOrEqualTo(2));
      expect(got.whereType<HistItem>().length, lessThan(40));
      fake.elapse(const Duration(seconds: 30));
      expect(chat(kofi), hasLength(40));
    });
  });

  test('polls come with their votes', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, together: {'Ada', 'Mia'});
      ada.chat.sendPoll(testGroup, 'Encore?', ['yes', 'no']);
      fake.elapse(const Duration(seconds: 50));
      mia.chat.vote(testGroup, chat(mia).single.msgId, 1);
      fake.elapse(const Duration(seconds: 50));
      meet(fake, ada, 'Ada', 'Kofi');
      final poll = chat(kofi).single.poll!;
      expect(poll.question, 'Encore?');
      expect(poll.votes.keys, contains(mia.userId));
    });
  });

  test('C5: a stranger gets no list and no message, and new codes each time', () {
    fakeAsync((fake) {
      final [ada, _, mia] = people(fake, strangers: {'Mia'});
      say(fake, ada, 'secret');
      final got = <PhoneMessage>[];
      final joiners = <String, PhoneJoiner>{};
      mia.radio.events.listen((e) {
        if (e is! PhoneData) return;
        final whole = (joiners[e.linkId] ??= PhoneJoiner()).add(e.chunk);
        final m = whole == null ? null : PhoneMessage.decode(whole);
        if (m != null) got.add(m);
      });
      for (var i = 0; i < 2; i++) {
        meet(fake, ada, 'Ada', 'Mia');
        expect(got.whereType<HistRooms>().last.codes, isEmpty);
        // What she says first is enough to get the codes.
        mia.phones.sendWhenIdle(ada.userId, HistRooms(Uint8List(8), const []));
        fake.elapse(const Duration(seconds: 2));
        // She pretends to share it, with the code she just got.
        final said = got.whereType<HistRooms>().last;
        mia.phones.sendWhenIdle(
          ada.userId,
          HistHave(room: said.codes.single, oldestS: 0, ids: const []),
        );
        mia.phones.sendWhenIdle(ada.userId, said);
        fake.elapse(const Duration(seconds: 10));
        ada.radio.air.part('Ada', 'Mia');
        fake.elapse(const Duration(minutes: 1));
      }
      expect(got.whereType<HistHave>(), isEmpty);
      expect(got.whereType<HistItem>(), isEmpty);
      final said = got
          .whereType<HistRooms>()
          .where((m) => m.codes.isNotEmpty)
          .toList();
      expect({for (final m in said) m.codes.single}, hasLength(said.length));
      expect(said.length, greaterThanOrEqualTo(2));
    });
  });

  test("C6: deleted here: it doesn't come back, and isn't passed on", () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, together: {'Ada', 'Mia'});
      say(fake, mia, 'one');
      say(fake, mia, 'two');
      ada.chat.deleteForMe(testGroup, [chat(ada).first]);
      meet(fake, ada, 'Ada', 'Kofi');
      expect(texts(kofi), {'two'});
      kofi.chat.deleteForMe(testGroup, chat(kofi));
      ada.radio.air.part('Ada', 'Kofi');
      fake.elapse(const Duration(minutes: 1));
      meet(fake, ada, 'Ada', 'Kofi');
      expect(chat(kofi), isEmpty);
      expect(texts(ada), {'two'});
    });
  });

  test('C11: nothing older than 6 hours, also not in two steps', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake);
      say(fake, ada, 'old');
      fake.elapse(const Duration(hours: 5, minutes: 50));
      meet(fake, ada, 'Ada', 'Kofi');
      expect(texts(kofi), {'old'});
      fake.elapse(const Duration(minutes: 15));
      meet(fake, kofi, 'Kofi', 'Mia');
      expect(chat(mia), isEmpty);
    });
  });

  test('somebody who joins next to a member gets the last 6 hours', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = people(fake, strangers: {'Kofi'});
      say(fake, ada, 'we are at the left bar');
      meet(fake, ada, 'Ada', 'Kofi');
      expect(kofi.store.conversation(testGroup), isNull);
      joinGroup(fake, kofi.chat);
      fake.elapse(const Duration(seconds: 30));
      expect(texts(kofi), {'we are at the left bar'});
    });
  });

  test('from someone you blocked: hidden, and not passed on', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake);
      meet(fake, ada, 'Ada', 'Kofi'); // you can only block who you know
      ada.radio.air.part('Ada', 'Kofi');
      kofi.store.setBlocked(ada.userId, true);
      say(fake, ada, 'hello?');
      meet(fake, ada, 'Ada', 'Kofi');
      expect(chat(kofi), isEmpty);
      ada.radio.walkAway();
      meet(fake, kofi, 'Kofi', 'Mia');
      expect(chat(mia), isEmpty);
    });
  });
}
