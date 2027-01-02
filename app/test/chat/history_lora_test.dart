// "Get the last 5" over LoRa (docs/design/missed-messages.md part D,
// PROTOCOL.md §3.6.6).
import 'dart:async';
import 'dart:convert';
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
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/bridge_payload.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/group.dart';
import '../support/lora_air.dart';
import 'location_test.dart' show fixAt, here;

const _names = ['Ada', 'Kofi', 'Mia', 'Sam'];

void main() {
  late DemoWorld world;
  late List<Identity> ids;
  late Uint8List key;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < _names.length; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(20 + i)),
    ];
    key = await groupKey();
  });

  /// [n] people of a group in LoRa range, none in Bluetooth range.
  (List<App>, LoraAir) people(FakeAsync fake, int n) {
    final air = FakeAir();
    final lora = LoraAir();
    final all = [
      for (var i = 0; i < n; i++) App(fake, air, _names[i], ids[i], world),
    ];
    for (final (i, a) in all.indexed) {
      for (var j = i + 1; j < n; j++) {
        air.tooFar.add({_names[i], _names[j]});
      }
      lora.give(a, 0x0A00 + i);
      joinGroup(fake, a.chat);
    }
    fake.elapse(const Duration(minutes: 1));
    return (all, lora);
  }

  /// The [T]s that went over LoRa.
  List<T> sent<T extends ExtBody>(FakeAsync fake, LoraAir lora) {
    final out = <T>[];
    for (var f in lora.sent) {
      if (f.type == FrameType.bridged) {
        f = BridgedPayload.decode(f.payload).unwrap(f);
      }
      if (f.type != FrameType.roomMsg) continue;
      final p = RoomMsgPayload.decode(f.payload);
      MeshCrypto.open(key, p.nonce, p.ciphertext, f.associatedData()).then((
        plain,
      ) {
        final ext = plain == null ? null : InnerPlaintext.decode(plain).ext;
        if (ext is T) out.add(ext);
      });
      fake.flushMicrotasks();
    }
    return out;
  }

  List<ChatMessage> chat(App a) => a.store.conversation(testGroup)!.messages;
  CatchUp? state(App a) => a.chat.catchUp.value[testGroup];

  /// [who]'s board hears nothing while [talk] runs, long enough to notice.
  void away(FakeAsync fake, LoraAir lora, App who, void Function() talk) {
    final id = who.board.nodeId;
    lora.lost = (_, to) => to == id;
    talk();
    fake.elapse(const Duration(minutes: 15));
    lora.lost = (_, _) => false;
  }

  void say(FakeAsync fake, App a, String text) {
    a.chat.sendText(testGroup, text);
    fake.elapse(const Duration(seconds: 50));
  }

  String? ask(FakeAsync fake, App a) {
    String? error = 'not finished';
    a.chat.getLastMissed(testGroup).then((e) => error = e);
    fake.flushMicrotasks();
    return error;
  }

  test('D1, D3: a tap brings the last 5 within 60 s; without one, nothing', () {
    fakeAsync((fake) {
      final ([ada, kofi], lora) = people(fake, 2);
      away(fake, lora, kofi, () {
        for (var i = 0; i < 7; i++) {
          say(fake, ada, 'message $i');
        }
      });
      expect(state(kofi), isNull);
      say(fake, ada, 'and this one is heard');
      expect(state(kofi), CatchUp.mayMiss);
      fake.elapse(const Duration(minutes: 5));
      expect(sent<HistReqBody>(fake, lora), isEmpty);
      expect(chat(kofi), hasLength(1));

      expect(ask(fake, kofi), isNull);
      expect(state(kofi), CatchUp.asking);
      fake.elapse(const Duration(seconds: 60));
      expect(chat(kofi).map((m) => m.text), [
        for (var i = 2; i < 7; i++) 'message $i',
        'and this one is heard',
      ]);
      final m = chat(kofi).first;
      expect([m.senderUserId, m.missedFrom, m.copied], [ada.userId, 'Ada', true]);
      expect(state(kofi), isNull);
      expect(ask(fake, kofi), contains('again in'));
    });
  });

  test('asking again brings the ones before, not the same five', () {
    fakeAsync((fake) {
      final ([ada, kofi], lora) = people(fake, 2);
      away(fake, lora, kofi, () {
        for (var i = 0; i < 7; i++) {
          say(fake, ada, 'message $i');
        }
      });
      final counts = <int>[];
      final sub = kofi.store.events.listen((e) {
        if (e.kind == ChatEventKind.missed) counts.add(e.count);
      });
      ask(fake, kofi);
      fake.elapse(const Duration(minutes: 1));
      expect(chat(kofi), hasLength(5));
      expect(counts, [5], reason: 'one notification');
      fake.elapse(const Duration(minutes: 10));
      ask(fake, kofi);
      fake.elapse(const Duration(minutes: 1));
      expect(chat(kofi).map((m) => m.text), [
        for (var i = 0; i < 7; i++) 'message $i',
      ]);
      sub.cancel();
    });
  });

  test('the board could not send the question: it can be asked again', () {
    fakeAsync((fake) {
      final ([_, kofi], _) = people(fake, 2);
      kofi.board.queueFull = true;
      ask(fake, kofi);
      fake.elapse(const Duration(minutes: 1));
      expect(state(kofi), CatchUp.mayMiss);
      kofi.board.queueFull = false;
      expect(ask(fake, kofi), isNull);
      fake.elapse(const Duration(minutes: 1));
    });
  });

  test('a late answer takes back "Nobody had more"', () {
    fakeAsync((fake) {
      final ([ada, kofi], lora) = people(fake, 2);
      away(fake, lora, kofi, () => say(fake, ada, 'one'));
      say(fake, ada, 'heard');
      // Ada's board is stuck for a while, with a message of hers first.
      ada.board.slowWrites = Completer();
      ada.chat.sendText(testGroup, 'mine first');
      ask(fake, kofi);
      fake.elapse(const Duration(seconds: 40));
      expect(state(kofi), CatchUp.nothing);
      ada.board.slowWrites!.complete();
      ada.board.slowWrites = null;
      fake.elapse(const Duration(minutes: 1));
      expect(chat(kofi).map((m) => m.text), containsAll(['one', 'mine first']));
      expect(state(kofi), isNull);
    });
  });

  test('not offered in a chat with disappearing messages', () {
    fakeAsync((fake) {
      final ([ada, kofi], lora) = people(fake, 2);
      kofi.store.conversation(testGroup)!.timer = DisappearTimer.hour;
      away(fake, lora, kofi, () {});
      say(fake, ada, 'hi');
      expect(state(kofi), isNull);
    });
  });

  test('D2: three could answer: each message goes out once', () {
    fakeAsync((fake) {
      final ([ada, kofi, mia, sam], lora) = people(fake, 4);
      away(fake, lora, kofi, () {
        for (final (i, a) in [ada, mia, sam, ada, mia].indexed) {
          say(fake, a, 'm$i');
        }
      });
      ask(fake, kofi);
      fake.elapse(const Duration(minutes: 2));
      expect(chat(kofi).map((m) => m.text), ['m0', 'm1', 'm2', 'm3', 'm4']);
      final ids = sent<HistMsgBody>(fake, lora).map((b) => b.msgId);
      expect(ids, hasLength(5));
      expect(ids.toSet(), hasLength(5));
    });
  });

  test('nobody has more: it says so', () {
    fakeAsync((fake) {
      final ([ada, kofi], lora) = people(fake, 2);
      say(fake, ada, 'heard');
      ask(fake, kofi);
      fake.elapse(const Duration(seconds: 40));
      expect(state(kofi), CatchUp.nothing);
      expect(sent<HistMsgBody>(fake, lora), isEmpty);
    });
  });

  test('D4: the original by Bluetooth takes the place of the copy', () {
    fakeAsync((fake) {
      final ([ada, kofi], lora) = people(fake, 2);
      final long = 'é' * 70; // 140 bytes
      away(fake, lora, kofi, () => say(fake, ada, long));
      ask(fake, kofi);
      fake.elapse(const Duration(seconds: 30));
      final copy = chat(kofi).single;
      expect(copy.text, endsWith('é…'));
      expect(utf8.encode(copy.text).length, lessThanOrEqualTo(130));
      expect(
        kofi.store.recentOf(testGroup, kofi.link.now()),
        isEmpty,
        reason: 'a copy is never passed on',
      );
      ada.radio.air.meet('Ada', 'Kofi');
      fake.elapse(const Duration(seconds: 30));
      final m = chat(kofi).single;
      expect([m.text, m.copied, m.missedFrom], [long, false, 'Ada']);
    });
  });

  test('D6: also for a phone with no board, through a bridge', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final lora = LoraAir();
      final [one, two, three] = [
        for (var i = 0; i < 3; i++) App(fake, air, _names[i], ids[i], world),
      ];
      air.tooFar.addAll([
        {'Ada', 'Mia'},
        {'Kofi', 'Mia'},
      ]);
      lora
        ..give(two, 0x0202)
        ..give(three, 0x0303);
      // Two is not in the group: it only carries.
      joinGroup(fake, one.chat);
      joinGroup(fake, three.chat);
      fake.elapse(const Duration(seconds: 30)); // the boards connect
      say(fake, three, 'gate C at 9');
      one.link.setUsePhones(true);
      fake.elapse(const Duration(minutes: 2));
      expect(chat(one), isEmpty);
      ask(fake, one);
      fake.elapse(const Duration(seconds: 40));
      expect(chat(one).single.text, 'gate C at 9');
    });
  });

  test('a phone that asks too often, or an old recording: no answer', () {
    fakeAsync((fake) {
      final ([ada, kofi], lora) = people(fake, 2);
      say(fake, ada, 'one');
      final now = fake.getClock(DateTime(2026, 12, 24, 20)).now;
      var id = 9000;

      /// A question from Kofi's phone, whatever his app would allow.
      void question(Duration age) {
        Frame frame(Uint8List payload) => Frame(
          type: FrameType.roomMsg,
          ttl: 3,
          src: kofi.board.nodeId,
          dst: broadcastId,
          msgId: ++id,
          payload: payload,
        );
        final inner = InnerPlaintext.extended(
          sender: kofi.userId,
          sentAt: now().subtract(age).millisecondsSinceEpoch ~/ 1000,
          ext: const HistReqBody([], oldestS: 0),
        ).encode();
        // As long as the real one: the seal covers the length.
        final f = frame(Uint8List(2 + 12 + inner.length + 16));
        final nonce = Uint8List(12)..[0] = id & 0xFF;
        MeshCrypto.seal(
          key,
          nonce,
          inner,
          f.associatedData(),
        ).then((sealed) {
          id--;
          ada.board.toPhone(
            BleRecv(
              rssi: -90,
              frame: frame(
                RoomMsgPayload(
                  roomTag: MeshCrypto.roomTag(key),
                  nonce: nonce,
                  ciphertext: sealed,
                ).encode(),
              ).encode(),
            ),
          );
        });
        fake.elapse(const Duration(seconds: 30));
      }

      int answers() => sent<HistMsgBody>(fake, lora).length;
      question(const Duration(minutes: 10));
      expect(answers(), 0);
      question(Duration.zero);
      expect(answers(), 1);
      question(Duration.zero);
      expect(answers(), 1);
      fake.elapse(const Duration(minutes: 10));
      question(Duration.zero);
      expect(answers(), 2);
    });
  });

  test('one question per person in 10 min; none answered during an SOS', () {
    fakeAsync((fake) {
      final ([ada, kofi, mia], lora) = people(fake, 3);
      away(fake, lora, kofi, () => say(fake, ada, 'one'));
      mia.chat.sendSos(active: true, fix: fixAt(here));
      fake.elapse(const Duration(seconds: 5));
      ask(fake, kofi);
      fake.elapse(const Duration(minutes: 1));
      expect(sent<HistReqBody>(fake, lora), hasLength(1));
      expect(sent<HistMsgBody>(fake, lora), isEmpty);
    });
  });
}
