// A phone with a working board also listens on Bluetooth, so a friend whose
// board is dead can reach it (DECISIONS #105).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_offer.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../chat/location_test.dart' show fixAt, here;
import '../support/group.dart';
import 'phone_mesh_link_test.dart' show App, FakeAir;

const _board = DiscoveredBoard(id: 'b', name: 'LoRaChat-1A2B', rssi: -50);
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

  const settle = Duration(seconds: 30);

  /// Ada's board just died and she turned Bluetooth mode on; Kofi's works.
  (App, App) adaDeadKofiAlive(FakeAsync fake) {
    final air = FakeAir();
    final ada = App(fake, air, 'Ada', ids[0], world);
    final kofi = App(fake, air, 'Kofi', ids[1], world);
    for (final a in [ada, kofi]) {
      joinGroup(fake, a.chat);
    }
    kofi.link.real.connect(_board);
    ada.link.setUsePhones(true);
    fake.elapse(settle);
    kofi.board.writes.clear(); // the group's first question about places
    return (ada, kofi);
  }

  List<BleSend> lora(App a, int type) => a.board.writes
      .whereType<BleSend>()
      .where((m) => m.type == type)
      .toList();
  List<String> texts(App a, String chat) =>
      a.store.conversation(chat)!.messages.map((m) => m.text).toList();

  test('my board off, the friend\'s on: both ways, chats and #mesh', () {
    fakeAsync((fake) {
      final (ada, kofi) = adaDeadKofiAlive(fake);
      expect(kofi.link.isPhones, isFalse, reason: 'Kofi stays on LoRa');
      expect(kofi.link.state, LinkState.connected);

      ada.chat.sendText(ada.dm(kofi), 'my board died');
      ada.chat.sendText(testGroup, 'anyone?');
      fake.elapse(const Duration(seconds: 6));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);
      expect(kofi.withApp(ada).single.text, 'my board died');
      expect(texts(kofi, testGroup), ['anyone?']);
      // Answered over Bluetooth, and nothing of Ada's went on to LoRa.
      for (final t in [FrameType.dm, FrameType.dmAck, FrameType.roomMsg]) {
        expect(lora(kofi, t), isEmpty);
      }
      expect(lora(kofi, FrameType.roomAck), isEmpty);

      kofi.chat.sendText(kofi.dm(ada), 'on my way');
      kofi.chat.sendText(testGroup, 'here');
      fake.elapse(const Duration(minutes: 3));
      expect(kofi.withApp(ada).last.status, DeliveryStatus.delivered);
      expect(ada.withApp(kofi).map((m) => m.text), [
        'my board died',
        'on my way',
      ]);
      expect(texts(ada, testGroup), ['anyone?', 'here']);
      // For everyone else, Kofi's message is on LoRa with all its repeats.
      expect(lora(kofi, FrameType.roomMsg), hasLength(3));
    });
  });

  test('heard on both networks: shown once', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final ada = App(fake, air, 'Ada', ids[0], world);
      final kofi = App(fake, air, 'Kofi', ids[1], world);
      for (final a in [ada, kofi]) {
        joinGroup(fake, a.chat);
      }
      for (final a in [ada, kofi]) {
        a.link.real.connect(_board);
      }
      fake.elapse(settle);
      expect([ada.phones.nearby, kofi.phones.nearby], [1, 1]);
      ada.store.peer(kofi.userId)!.nodeId = 0x1A2B;
      kofi.store.peer(ada.userId)!.nodeId = 0x1A2B;

      ada.board.writes.clear(); // its question about places
      ada.chat.sendText(ada.dm(kofi), 'hi');
      ada.chat.sendText(testGroup, 'hi all');
      fake.elapse(const Duration(seconds: 1));
      final sent = [
        ...lora(ada, FrameType.dm),
        ...lora(ada, FrameType.roomMsg),
      ];
      expect(sent, hasLength(2));
      for (final s in sent) {
        kofi.board.toPhone(
          BleRecv(
            rssi: -90,
            frame: Frame(
              type: s.type,
              ttl: s.ttl,
              src: 0x1A2B,
              dst: s.dst,
              msgId: s.msgId,
              payload: s.payload,
            ).encode(),
          ),
        );
      }
      fake.elapse(const Duration(seconds: 10));
      expect(kofi.withApp(ada), hasLength(1));
      expect(texts(kofi, testGroup), ['hi all']);
      // Each copy is confirmed where it came from.
      expect(lora(kofi, FrameType.dmAck), hasLength(1));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);
    });
  });

  test('the board drops while a DM is on its way: the phone still gets it', () {
    fakeAsync((fake) {
      final (ada, kofi) = adaDeadKofiAlive(fake);
      kofi.chat.sendText(kofi.dm(ada), 'just now');
      kofi.board
        ..failConnect = true
        ..drop();
      fake.elapse(const Duration(seconds: 2));
      expect(ada.withApp(kofi).single.text, 'just now');
      expect(kofi.withApp(ada).single.status, DeliveryStatus.delivered);
    });
  });

  test('LoRa fails but a phone took it: a room message is not "failed"', () {
    fakeAsync((fake) {
      final (_, kofi) = adaDeadKofiAlive(fake);
      kofi.board.stuckWrites = true;
      kofi.chat.sendPin(testGroup, fixAt(here));
      kofi.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 20));
      expect(
        kofi.store.conversation(testGroup)!.messages.map((m) => m.status),
        // The text is confirmed by the phone; a pin never is.
        [DeliveryStatus.transmitted, DeliveryStatus.delivered],
      );
    });
  });

  test('no board and Bluetooth mode off: the radio stays off', () {
    fakeAsync((fake) {
      final a = App(fake, FakeAir(), 'Ada', ids[0], world);
      fake.elapse(settle);
      expect(a.radio.up, isFalse);
      a.link.real.connect(_board);
      fake.elapse(const Duration(seconds: 2));
      expect(a.radio.up, isTrue);
      a.link.disconnect(); // "Forget this board"
      fake.elapse(const Duration(seconds: 3));
      expect(a.radio.up, isFalse);
    });
  });

  group('the offer', () {
    /// Ada and Kofi next to each other; Ada's board drops mid-chat.
    (App, App, PhoneOffer) dropped(FakeAsync fake) {
      final air = FakeAir();
      final ada = App(fake, air, 'Ada', ids[0], world);
      final kofi = App(fake, air, 'Kofi', ids[1], world);
      for (final a in [ada, kofi]) {
        joinGroup(fake, a.chat);
      }
      final offer = PhoneOffer(ada.link);
      ada.link.real.connect(_board);
      kofi.link.setUsePhones(true);
      fake.elapse(settle);
      ada.board
        ..failConnect = true
        ..drop();
      fake.flushMicrotasks();
      return (ada, kofi, offer);
    }

    void boardBack(FakeAsync fake, App a) {
      a.board.failConnect = false;
      fake.elapse(const Duration(minutes: 1));
      expect(a.link.state, LinkState.connected);
    }

    test('asks after 30 s and never switches by itself', () {
      fakeAsync((fake) {
        final (ada, kofi, offer) = dropped(fake);
        fake.elapse(const Duration(seconds: 29));
        expect(offer.asking, isFalse);
        ada.chat.sendText(ada.dm(kofi), 'one');
        ada.chat.sendText(testGroup, 'two');
        fake.elapse(const Duration(seconds: 2));
        expect(offer.asking, isTrue);
        fake.elapse(const Duration(minutes: 10)); // no answer
        expect(offer.asking, isTrue);
        expect(ada.link.usingPhones, isFalse);
        expect(kofi.withApp(ada), isEmpty);
        expect(ada.withApp(kofi).single.status, DeliveryStatus.queued);

        offer.use();
        fake.elapse(const Duration(seconds: 10));
        expect([offer.asking, offer.declined], [false, false]);
        expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);
        expect(kofi.withApp(ada).single.text, 'one');
        expect(texts(kofi, testGroup), ['two']);

        boardBack(fake, ada);
        expect(ada.link.usingPhones, isFalse);
        fake.elapse(const Duration(minutes: 3));
        expect(kofi.withApp(ada), hasLength(1));
        expect(texts(kofi, testGroup), ['two']);
        offer.dispose();
      });
    });

    test('"Not now" lasts until the board was back and drops again', () {
      fakeAsync((fake) {
        final (ada, _, offer) = dropped(fake);
        fake.elapse(const Duration(seconds: 31));
        offer.notNow();
        fake.elapse(const Duration(minutes: 30));
        expect([offer.asking, offer.declined], [false, true]);

        boardBack(fake, ada);
        expect(offer.declined, isFalse);
        ada.board
          ..failConnect = true
          ..drop();
        fake.elapse(const Duration(seconds: 31));
        expect(offer.asking, isTrue);
        offer.dispose();
      });
    });

    test('a board that is back but never says who it is still counts as gone',
        () {
      fakeAsync((fake) {
        final (ada, _) = adaDeadKofiAlive(fake);
        ada.link.real.connect(_board);
        fake.elapse(settle);
        expect(ada.link.usingPhones, isFalse);
        final offer = PhoneOffer(ada.link);
        ada.board
          ..noInfo = true
          ..drop();
        fake.elapse(const Duration(seconds: 45));
        expect(offer.asking, isTrue);
        offer.use();
        fake.elapse(const Duration(seconds: 45));
        expect(ada.link.usingPhones, isTrue);
        ada.board.noInfo = false;
        fake.elapse(settle);
        expect(ada.link.usingPhones, isFalse);
        offer.dispose();
      });
    });

    test('what the board kept is not dated later than it was heard', () {
      fakeAsync((fake) {
        final (ada, _, offer) = dropped(fake);
        ada.link.setUsePhones(true);
        final ages = <int>[];
        ada.link.heard.listen((h) {
          if (h.message case final BleStored s) ages.add(s.ageS);
        });
        ada.board
          ..noInfo = true
          ..failConnect = false;
        while (ada.link.real.state != LinkState.connected) {
          fake.elapse(const Duration(seconds: 1));
        }
        ada.board.toPhone(
          BleStored(rssi: -80, ageS: 60, frame: Uint8List(frameOverhead)),
        );
        fake.elapse(const Duration(seconds: 3));
        ada.board.toPhone(
          const BleNodeInfo(
            nodeId: 0x1A2B,
            protoVer: 1,
            defaultTtl: 3,
            queueDepth: 0,
            batteryMv: 0,
            fwVersion: '0.4.0',
          ),
        );
        fake.elapse(const Duration(seconds: 1));
        expect(ages, [63]);
        offer.dispose();
      });
    });

    test('a held text never goes to a room that replaced its own', () {
      fakeAsync((fake) {
        final (_, kofi) = adaDeadKofiAlive(fake);
        kofi.board
          ..failConnect = true
          ..drop();
        fake.elapse(const Duration(seconds: 2));
        kofi.chat.sendText(testGroup, 'for the old room');
        fake.elapse(const Duration(seconds: 1));
        final held = kofi.store.conversation(testGroup)!.messages.single;
        kofi.store.removeConversation(testGroup);
        joinGroup(fake, kofi.chat);
        kofi.board.failConnect = false;
        fake.elapse(const Duration(minutes: 1));
        expect(kofi.link.state, LinkState.connected);
        // The new room asks for its places, but the text stays here.
        expect(
          lora(kofi, FrameType.roomMsg).map((m) => m.msgId),
          isNot(contains(held.msgId)),
        );
      });
    });

    test('a short drop asks nothing; held texts go out over LoRa', () {
      fakeAsync((fake) {
        final (ada, kofi, offer) = dropped(fake);
        ada.store.peer(kofi.userId)!.nodeId = 0x2E11;
        var asked = false;
        offer.addListener(() => asked |= offer.asking);
        ada.chat.sendText(ada.dm(kofi), 'wait for it');
        fake.elapse(const Duration(seconds: 5));
        expect(lora(ada, FrameType.dm), isEmpty);
        boardBack(fake, ada);
        expect(asked, isFalse);
        expect(lora(ada, FrameType.dm), isNotEmpty);
        expect(kofi.withApp(ada).map((m) => m.text), ['wait for it']);
        offer.dispose();
      });
    });
  });
}
