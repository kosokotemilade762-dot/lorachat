// Catching up on places (PROTOCOL.md §3.6.5), with simulated phones and boards.
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/chat/room_invite.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/lora_air.dart';
import 'location_test.dart' show here;

const _crew = 'room:#crew';

void main() {
  late DemoWorld world;
  late List<Identity> ids;
  late Uint8List key;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < 3; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(90 + i)),
    ];
    await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
    key = await MeshCrypto.roomKey('#crew', 'pw');
  });

  void join(FakeAsync fake, App a) {
    a.chat.joinInvite(
      RoomInvite(name: '#crew', key: key, protectedRoom: true),
    );
    fake.flushMicrotasks();
  }

  /// Three people, each with a board, out of Bluetooth range of each other.
  /// The first [members] are in the group.
  (List<App>, LoraAir) scene(FakeAsync fake, {int members = 3}) {
    final air = FakeAir();
    final lora = LoraAir();
    const names = ['One', 'Two', 'Three'];
    final apps = [
      for (final (i, n) in names.indexed) App(fake, air, n, ids[i], world),
    ];
    air.tooFar.addAll([
      {'One', 'Two'},
      {'One', 'Three'},
      {'Two', 'Three'},
    ]);
    for (final (i, a) in apps.indexed) {
      lora.give(a, 0x0101 * (i + 1));
      if (i < members) join(fake, a);
    }
    fake.elapse(const Duration(minutes: 12));
    lora.sent.clear();
    return (apps, lora);
  }

  int mark(FakeAsync fake, App a, PlaceType t) {
    a.chat.markPlace(_crew, here, t);
    fake.flushMicrotasks();
    return a.store.places.first.place.id;
  }

  Set<String> shown(App a) =>
      a.store.places.map((p) => p.place.label).toSet();
  List<String> lines(App a) => [
    for (final m in a.store.conversation(_crew)!.messages) m.text,
  ];

  /// What went over the radio in the group.
  List<ExtBody> onAir(FakeAsync fake, LoraAir lora) {
    final out = <ExtBody>[];
    for (final f in lora.of(FrameType.roomMsg)) {
      final p = RoomMsgPayload.decode(f.payload);
      if (p.roomTag != MeshCrypto.roomTag(key)) continue;
      MeshCrypto.open(key, p.nonce, p.ciphertext, f.associatedData()).then(
        (plain) => out.add(InnerPlaintext.decode(plain!).ext!),
      );
    }
    fake.flushMicrotasks();
    return out;
  }

  test('A5: someone who joins later gets places and removals, quietly', () {
    fakeAsync((fake) {
      final ([one, two, three], lora) = scene(fake, members: 2);
      mark(fake, one, PlaceType.food);
      fake.elapse(const Duration(seconds: 2));
      final parking = mark(fake, two, PlaceType.parking);
      fake.elapse(const Duration(seconds: 2));
      one.chat.removePlace(_crew, parking);
      fake.elapse(const Duration(minutes: 1));
      expect([shown(one), shown(two)], everyElement({'Food'}));

      lora.sent.clear();
      join(fake, three);
      fake.elapse(const Duration(minutes: 1));
      expect(shown(three), {'Food'});
      expect(three.store.removedPlaces.single.place.id, parking);
      expect(lines(three), isEmpty, reason: 'old news');
      // One and Two both had it all: mostly only one of them answered.
      final sent = onAir(fake, lora);
      expect(sent.whereType<PlacesReqBody>(), hasLength(1));
      expect(sent.whereType<PlaceBody>().length, inInclusiveRange(2, 3));
    });
  });

  test('A5: away for the mark and the removal of another: both arrive', () {
    fakeAsync((fake) {
      final ([one, two, three], lora) = scene(fake);
      final old = mark(fake, one, PlaceType.exit);
      fake.elapse(const Duration(minutes: 1));
      expect(shown(three), {'Exit'});

      lora.lost = (f, to) => to == 0x0303 || f.src == 0x0303;
      two.chat.removePlace(_crew, old);
      mark(fake, two, PlaceType.water);
      fake.elapse(const Duration(minutes: 1));
      expect(shown(three), {'Exit'});

      // Back in range: the next question, within 35 min, settles it.
      lora.lost = (_, _) => false;
      fake.elapse(const Duration(minutes: 45));
      expect([shown(one), shown(two), shown(three)], everyElement({'Water'}));
    });
  });

  test('A6: marked and removed with no board: sent once there is one', () {
    fakeAsync((fake) {
      final ([one, two, three], _) = scene(fake);
      final exit = mark(fake, two, PlaceType.exit);
      fake.elapse(const Duration(minutes: 1));
      one.board.failConnect = true;
      one.board.drop();
      fake.elapse(const Duration(seconds: 5));
      expect(one.link.state, isNot(LinkState.connected));
      mark(fake, one, PlaceType.water);
      one.chat.removePlace(_crew, exit);
      fake.flushMicrotasks();
      expect(shown(one), {'Water'});
      expect(shown(three), {'Exit'});

      one.board.failConnect = false;
      fake.elapse(const Duration(minutes: 3));
      expect(one.link.state, LinkState.connected);
      expect([shown(two), shown(three)], everyElement({'Water'}));
      expect(lines(three).last, contains('One'));
    });
  });

  test("A6: the board's queue is full for a moment: sent again", () {
    fakeAsync((fake) {
      final ([one, two, _], _) = scene(fake);
      one.board.queueFull = true;
      mark(fake, one, PlaceType.food);
      fake.elapse(const Duration(seconds: 5));
      one.board.queueFull = false;
      expect(two.store.places, isEmpty);
      fake.elapse(const Duration(seconds: 40));
      expect(shown(two), {'Food'});
    });
  });

  test('a board that says late who it is: the question still goes out', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final lora = LoraAir();
      final one = App(fake, air, 'One', ids[0], world);
      final two = App(fake, air, 'Two', ids[1], world);
      air.tooFar.add({'One', 'Two'});
      lora.give(one, 0x0101);
      join(fake, one);
      fake.elapse(const Duration(minutes: 1));
      mark(fake, one, PlaceType.food);
      fake.elapse(const Duration(minutes: 1));
      join(fake, two);
      two.board.noInfo = true;
      lora.give(two, 0x0202);
      fake.elapse(const Duration(seconds: 25)); // past the first question
      expect(two.link.state, LinkState.connected);
      expect(two.store.places, isEmpty);
      two.board
        ..noInfo = false
        ..toPhone(
          const BleNodeInfo(
            nodeId: 0x0202,
            protoVer: 1,
            defaultTtl: 3,
            queueDepth: 0,
            batteryMv: 0,
            fwVersion: '0.4.0',
          ),
        );
      fake.elapse(const Duration(minutes: 3));
      expect(shown(two), {'Food'});
    });
  });

  test('everyone up to date: hardly a question, and no answers', () {
    fakeAsync((fake) {
      final ([one, ...], lora) = scene(fake);
      mark(fake, one, PlaceType.food);
      fake.elapse(const Duration(minutes: 1));
      lora.sent.clear();
      fake.elapse(const Duration(hours: 3));
      final sent = onAir(fake, lora);
      expect(sent.whereType<PlaceBody>(), isEmpty);
      // About one per 30 minutes for the whole group, not one each.
      expect(sent.whereType<PlacesReqBody>().length, inInclusiveRange(4, 8));
    });
  });

  test('a full map: 45 versions reach a newcomer', () {
    fakeAsync((fake) {
      final ([one, _, three], lora) = scene(fake, members: 2);
      final now = one.link.now().millisecondsSinceEpoch ~/ 1000;
      for (var i = 1; i <= maxPlaces + maxRemovedPlaces; i++) {
        one.store.applyPlace(
          _crew,
          PlaceBody(
            id: i,
            by: one.userId,
            at: now - i,
            latE7: here.latE7,
            lonE7: here.lonE7,
            type: 1,
            here: i <= maxPlaces,
          ),
        );
      }
      join(fake, three);
      fake.elapse(const Duration(minutes: 6));
      expect(three.store.places, hasLength(maxPlaces));
      expect(three.store.removedPlaces, hasLength(maxRemovedPlaces));
      lora.sent.clear();
      fake.elapse(const Duration(minutes: 9));
      expect(onAir(fake, lora).whereType<PlaceBody>(), isEmpty);
    });
  });
}
