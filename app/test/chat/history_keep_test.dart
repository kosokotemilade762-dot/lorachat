// What a phone keeps of the last 6 hours, for members who missed it
// (docs/design/missed-messages.md part C, DECISIONS #129).
import 'dart:async';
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
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/group.dart';
import '../support/lora_air.dart';
import 'location_test.dart' show fixAt, here;

void main() {
  late DemoWorld world;
  late List<Identity> ids;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < 2; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(20 + i)),
    ];
    await groupKey();
  });

  /// Ada and Kofi in #crew: over Bluetooth, or with [boards] over LoRa.
  (App, App) pair(FakeAsync fake, {bool boards = false}) {
    final air = FakeAir();
    final ada = App(fake, air, 'Ada', ids[0], world);
    final kofi = App(fake, air, 'Kofi', ids[1], world);
    if (boards) {
      air.tooFar.add({'Ada', 'Kofi'});
      LoraAir()
        ..give(ada, 0x0A0A)
        ..give(kofi, 0x0B0B);
    }
    for (final a in [ada, kofi]) {
      joinGroup(fake, a.chat);
      if (!boards) a.link.setUsePhones(true);
    }
    fake.elapse(const Duration(seconds: 30));
    return (ada, kofi);
  }

  List<KeptFrame> kept(App a) => a.store.recentOf(testGroup, a.link.now());

  void wait(FakeAsync fake) => fake.elapse(const Duration(seconds: 10));

  for (final boards in [false, true]) {
    test('both ends keep the same sealed text, ${boards ? 'LoRa' : 'phones'}', () {
      fakeAsync((fake) {
        final (ada, kofi) = pair(fake, boards: boards);
        ada.chat.sendText(testGroup, 'gate C at 9');
        wait(fake);
        final mine = kept(ada).single;
        final theirs = kept(kofi).single;
        final msg = kofi.store.conversation(testGroup)!.messages.single;
        expect([mine.msgId, theirs.msgId], [msg.msgId, msg.msgId]);
        expect([mine.fromBoard, theirs.fromBoard], [boards, boards]);

        // Whoever gets it can open it, with the group's key only.
        final f = Frame.decode(theirs.frame);
        final p = RoomMsgPayload.decode(f.payload);
        expect(f.src, Frame.decode(mine.frame).src);
        InnerPlaintext? inner;
        groupKey()
            .then(
              (key) => MeshCrypto.open(
                key,
                p.nonce,
                p.ciphertext,
                f.associatedData(),
              ),
            )
            .then((plain) => inner = InnerPlaintext.decode(plain!));
        fake.flushMicrotasks();
        expect([inner!.sender, inner!.text], [ada.userId, 'gate C at 9']);
      });
    });
  }

  test('polls and votes are kept; what is only true for a moment is not', () {
    fakeAsync((fake) {
      final (ada, kofi) = pair(fake);
      ada.chat.sendPoll(testGroup, 'Encore?', ['yes', 'no']);
      wait(fake);
      final poll = kofi.store.conversation(testGroup)!.messages.single;
      kofi.chat.vote(testGroup, poll.msgId, 0);
      wait(fake);
      expect(kept(ada), hasLength(2));
      expect(kept(kofi), hasLength(2));

      kofi.chat.react(testGroup, poll.msgId, 1);
      ada.chat.sendPin(testGroup, fixAt(here));
      ada.chat.pinMessage(testGroup, poll.msgId, true);
      ada.chat.sendSos(active: true, fix: fixAt(here));
      ada.chat.sendText(ada.dm(kofi), 'just for you');
      wait(fake);
      expect(kept(ada), hasLength(2));
      expect(kept(kofi), hasLength(2));
      expect(
        kofi.store.recentOf(ChatService.meshRoomId, kofi.link.now()),
        isEmpty,
      );
    });
  });

  test('C7: nothing from a chat with disappearing messages', () {
    fakeAsync((fake) {
      final (ada, kofi) = pair(fake);
      ada.chat.setTimer(testGroup, DisappearTimer.day);
      wait(fake);
      ada.chat.sendText(testGroup, 'gone tomorrow');
      ada.chat.sendPoll(testGroup, 'Encore?', ['yes', 'no']);
      wait(fake);
      expect(kofi.store.conversation(testGroup)!.messages, isNotEmpty);
      expect([...kept(ada), ...kept(kofi)], isEmpty);
    });
  });

  test('C6: deleted: remembered, but not passed on', () {
    fakeAsync((fake) {
      final (ada, kofi) = pair(fake);
      ada.chat.sendText(testGroup, 'oops');
      wait(fake);
      for (final a in [ada, kofi]) {
        a.chat.deleteForMe(
          testGroup,
          a.store.conversation(testGroup)!.messages,
        );
        expect(kept(a).single.canPassOn, isFalse);
        // Nor after a restart.
        StoredData? saved;
        a.store.flush().then((_) async => saved = await a.store.repo.load());
        fake.flushMicrotasks();
        expect(saved!.recent.single.canPassOn, isFalse);
      }
    });
  });

  test('deleted while it was being sent, or sent again: not passed on', () {
    fakeAsync((fake) {
      final (ada, kofi) = pair(fake, boards: true);
      ada.board.slowWrites = Completer();
      ada.chat.sendText(testGroup, 'oops');
      fake.elapse(const Duration(seconds: 1));
      ada.chat.deleteForMe(
        testGroup,
        ada.store.conversation(testGroup)!.messages,
      );
      ada.board.slowWrites!.complete();
      ada.board.slowWrites = null;
      wait(fake);
      expect(kept(ada).where((k) => k.canPassOn), isEmpty);

      ada.chat.sendText(testGroup, 'again');
      wait(fake);
      final m = ada.store.conversation(testGroup)!.messages.single;
      ada.store.removeMessage(testGroup, m.msgId); // as retry() does
      expect(kept(ada).where((k) => k.canPassOn), isEmpty);
      kofi.chat.dispose();
    });
  });

  test('blocked later: what they said is not passed on either', () {
    fakeAsync((fake) {
      final (ada, kofi) = pair(fake);
      ada.chat.sendText(testGroup, 'hello?');
      wait(fake);
      expect(kept(kofi).single.canPassOn, isTrue);
      kofi.store.setBlocked(ada.userId, true);
      expect(kept(kofi).single.canPassOn, isFalse);
    });
  });

  test('from someone you blocked: remembered, but not passed on', () {
    fakeAsync((fake) {
      final (ada, kofi) = pair(fake);
      kofi.store.setBlocked(ada.userId, true);
      ada.chat.sendText(testGroup, 'hello?');
      wait(fake);
      expect(kept(ada).single.canPassOn, isTrue);
      expect(kept(kofi).single.canPassOn, isFalse);
    });
  });

  test('gone after 6 hours, and when you leave the group', () {
    fakeAsync((fake) {
      final (ada, kofi) = pair(fake);
      ada.chat.sendText(testGroup, 'first');
      wait(fake);
      fake.elapse(const Duration(hours: 5, minutes: 50));
      expect(kept(kofi), hasLength(1));
      fake.elapse(const Duration(minutes: 11));
      expect(kept(kofi), isEmpty);
      // Off the phone too, also when nothing new comes.
      fake.elapse(const Duration(minutes: 30));
      StoredData? quiet;
      kofi.store.repo.load().then((d) => quiet = d);
      fake.flushMicrotasks();
      expect(quiet!.recent, isEmpty);
      ada.chat.sendText(testGroup, 'second');
      wait(fake);
      expect(kept(kofi), hasLength(1));
      List<KeptFrame>? saved;
      kofi.store.repo.load().then((d) => saved = d.recent);
      fake.flushMicrotasks();
      expect(saved, hasLength(1), reason: 'the old one is deleted, not hidden');
      kofi.chat.leaveRoom(testGroup);
      fake.flushMicrotasks();
      kofi.store.repo.load().then((d) => saved = d.recent);
      fake.flushMicrotasks();
      expect([...kept(kofi), ...saved!], isEmpty);
    });
  });

  test('at most 60 per group, the newest; C10: also after a restart', () async {
    final repo = MemoryChatRepository();
    const you = LocalUser(userId: 1, nickname: 'You');
    final t0 = DateTime(2026, 12, 30, 20);
    final store = ChatStore(me: you, repo: repo)
      ..ensureRoom(testGroup, '#crew', 1, joined: true);
    KeptFrame frame(int i) => KeptFrame(
      room: testGroup,
      msgId: i,
      heardAt: t0.add(Duration(seconds: i)),
      fromBoard: i.isEven,
      frame: Uint8List(20),
    );
    final now = t0.add(const Duration(minutes: 5));
    for (var i = 0; i < 70; i++) {
      store.keepRecent(frame(i), now);
    }
    store.keepRecent(frame(69).withoutFrame(), now); // a later copy
    await store.flush();
    expect((await repo.load()).recent, hasLength(60));
    final again = ChatStore(me: you, repo: repo)..hydrate(await repo.load());
    for (final s in [store, again]) {
      final all = s.recentOf(testGroup, now);
      expect(all.map((k) => k.msgId), [for (var i = 10; i < 70; i++) i]);
      expect(all.last.canPassOn, isTrue);
    }
  });
}
