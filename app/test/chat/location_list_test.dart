// Location lists and Find (PROTOCOL.md §3.11, §3.6.3, DECISIONS #118).
import 'dart:async';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/protocol/bridge_payload.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/group.dart';
import '../support/lora_air.dart';
import 'location_test.dart' show FakePositions, fixAt, here;

/// About [metres] north of [here].
GeoPoint north(double metres) =>
    GeoPoint(here.lat + metres / 111320, here.lon);

class Walker {
  Walker(this.fake, this.app) {
    loc = LocationService(
      service: app.chat,
      store: app.store,
      positions: gps,
      headings: NoHeadingSource(),
      now: app.link.now,
    );
    unawaited(loc.start());
    fake.flushMicrotasks();
    at(0);
  }
  final FakeAsync fake;
  final App app;
  final gps = FakePositions();
  late final LocationService loc;
  void at(double metres) {
    gps.emit(fixAt(north(metres)));
    fake.flushMicrotasks();
  }

  void share(String chat) {
    loc.startLive(chat);
    fake.elapse(const Duration(seconds: 5));
  }
}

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
    await groupKey();
  });

  /// One and Four have no board and are near Two, who has one. Three has a
  /// board and is only in LoRa range.
  (List<App>, LoraAir) scene(FakeAsync fake) {
    final air = FakeAir();
    final lora = LoraAir();
    final [one, two, three, four] = [
      for (final (i, n) in ['One', 'Two', 'Three', 'Four'].indexed)
        App(fake, air, n, ids[i], world),
    ];
    for (final a in [one, two, three, four]) {
      joinGroup(fake, a.chat);
    }
    for (final n in ['One', 'Two', 'Four']) {
      air.tooFar.add({'Three', n});
    }
    lora
      ..give(two, 0x0202)
      ..give(three, 0x0303);
    one.link.setUsePhones(true);
    four.link.setUsePhones(true);
    fake.elapse(const Duration(minutes: 2));
    lora.sent.clear();
    return ([one, two, three, four], lora);
  }

  SharedLocation? seen(App by, App who) =>
      by.store.locationOf(who.userId)?.location;

  int crossed(LoraAir lora, int type) => lora
      .of(FrameType.bridged)
      .where((f) => BridgedPayload.decode(f.payload).type == type)
      .length;

  test('two people walk: one list per 2 minutes moves both far away', () {
    fakeAsync((fake) {
      final ([one, two, three, four], lora) = scene(fake);
      final a = Walker(fake, one)..share(testGroup);
      final b = Walker(fake, four)..share(testGroup);
      fake.elapse(const Duration(seconds: 20));
      expect(seen(three, one)?.kind, LocationKind.live);
      lora.sent.clear();
      for (var m = 0; m < 20; m++) {
        a.at(m * 40);
        b.at(m * -40);
        fake.elapse(const Duration(minutes: 1));
      }
      final lists = lora.of(FrameType.locList);
      expect(lists.length, inInclusiveRange(8, 10));
      // Everybody heard here is one hop away, so nobody needs to repeat it.
      expect(lists.map((f) => f.ttl).toSet(), {0});
      // On their own only about every 5 minutes, in case lists get lost.
      expect(crossed(lora, FrameType.roomMsg), lessThanOrEqualTo(2 * 5));
      for (final (who, metres) in [(one, 19 * 40.0), (four, 19 * -40.0)]) {
        final l = seen(three, who)!;
        expect(Geo.distanceM(l.point!, north(metres)), lessThan(125));
        expect(l.isActive(three.link.now()), isTrue);
      }
      expect(seen(three, one)!.via ?? seen(three, four)!.via, 'Two');
      a.loc.dispose();
      b.loc.dispose();
      expect(two.store.peopleLocations, hasLength(2));
    });
  });

  test('standing still: hardly anything goes over LoRa, pins stay live', () {
    fakeAsync((fake) {
      final ([one, _, three, _], lora) = scene(fake);
      final a = Walker(fake, one)..share(testGroup);
      lora.sent.clear();
      fake.elapse(const Duration(minutes: 30));
      // One about every 5 minutes, so that the pins don't go stale.
      expect(lora.of(FrameType.locList).length, inInclusiveRange(4, 8));
      expect(crossed(lora, FrameType.roomMsg), lessThanOrEqualTo(8));
      expect(seen(three, one)!.isActive(three.link.now()), isTrue);
      a.loc.dispose();
    });
  });

  test('A8: a position shared in a DM never goes in a list', () {
    fakeAsync((fake) {
      final ([one, two, three, _], lora) = scene(fake);
      final a = Walker(fake, one)..share(one.dm(three));
      for (var m = 0; m < 15; m++) {
        a.at(m * 40);
        fake.elapse(const Duration(minutes: 1));
      }
      expect(seen(three, one), isNotNull);
      expect(lora.of(FrameType.locList), isEmpty);
      expect(two.store.peopleLocations, isEmpty);
      // On its own at most every 5 minutes, with its retries.
      expect(crossed(lora, FrameType.dm), lessThanOrEqualTo(4));
      a.loc.dispose();
    });
  });

  test('A8: a list starts nothing, ends nothing and leaves an SOS alone', () {
    fakeAsync((fake) {
      final ([one, _, three, _], _) = scene(fake);
      final now = three.link.now();
      three.store.moveLive(testGroup, one.userId, north(9), now, via: 'Two');
      expect(seen(three, one), isNull);

      one.chat.sendSos(active: true, fix: fixAt(here));
      fake.elapse(const Duration(seconds: 10));
      three.store.moveLive(
        ChatService.meshRoomId,
        one.userId,
        north(900),
        three.link.now(),
        via: 'Two',
      );
      expect(seen(three, one)!.kind, LocationKind.sos);
      expect(Geo.distanceM(seen(three, one)!.point!, here), lessThan(1));

      final a = Walker(fake, one)..share(testGroup);
      a.loc.stopLive();
      fake.elapse(const Duration(seconds: 30));
      final share = three.store
          .conversation(testGroup)!
          .messages
          .lastWhere((m) => m.location?.kind == LocationKind.live)
          .location!;
      expect(share.ended, isTrue);
      three.store.moveLive(
        testGroup,
        one.userId,
        north(900),
        three.link.now(),
        via: 'Two',
      );
      expect(share.ended, isTrue);
      expect(Geo.distanceM(share.point!, here), lessThan(1));
      a.loc.dispose();
    });
  });

  test('late positions never undo newer ones, and wake no share up', () {
    fakeAsync((fake) {
      final ([one, _, three, _], _) = scene(fake);
      final w = Walker(fake, one)..share(testGroup);
      fake.elapse(const Duration(seconds: 20));
      final now = three.link.now();
      final l = seen(three, one)!;
      three.store.moveLive(testGroup, one.userId, north(500), now, via: 'Two');
      // Their own, slower than the list.
      three.store.applyIncomingLocation(
        testGroup,
        ChatMessage(
          msgId: 99,
          text: '',
          outgoing: false,
          at: now,
          sentAt: now,
          senderUserId: one.userId,
          senderName: 'One',
          location: SharedLocation(
            kind: LocationKind.live,
            updatedAt: now.subtract(const Duration(minutes: 1)),
            point: north(100),
            liveUntil: now.add(const Duration(minutes: 30)),
          ),
        ),
      );
      expect(Geo.distanceM(l.point!, north(500)), lessThan(1));
      expect((l.updatedAt, l.via), (now, 'Two'));
      // It ran out before this list came in.
      l.liveUntil = now.add(const Duration(minutes: 1));
      three.store.moveLive(
        testGroup,
        one.userId,
        north(900),
        now.add(const Duration(seconds: 30)),
        via: 'Two',
        now: now.add(const Duration(minutes: 2)),
      );
      expect(Geo.distanceM(l.point!, north(500)), lessThan(1));
      w.loc.dispose();
    });
  });

  test('A9: Find gives a position every 20 s for 5 minutes, then stops', () {
    fakeAsync((fake) {
      final ([one, _, three, _], lora) = scene(fake);
      final a = Walker(fake, one)..share(testGroup);
      final looking = Walker(fake, three);
      fake.elapse(const Duration(seconds: 20));
      lora.sent.clear();
      looking.loc.find(one.userId);
      fake.elapse(const Duration(seconds: 10));
      expect(a.loc.beingFound, isTrue);
      var fresh = 0;
      for (var i = 0; i < 15; i++) {
        a.at(i * 5);
        fake.elapse(const Duration(seconds: 20));
        final age = three.link.now().difference(seen(three, one)!.updatedAt);
        if (age < const Duration(seconds: 25)) fresh++;
      }
      expect(fresh, greaterThanOrEqualTo(13));
      fake.elapse(const Duration(seconds: 30));
      expect(a.loc.beingFound, isFalse);
      lora.sent.clear();
      fake.elapse(const Duration(minutes: 3));
      expect(crossed(lora, FrameType.roomMsg), lessThanOrEqualTo(2));
      a.loc.dispose();
      looking.loc.dispose();
    });
  });

  test('Find asked without a connection: it asks again when there is one', () {
    fakeAsync((fake) {
      final ([one, _, three, _], lora) = scene(fake);
      final w = Walker(fake, one)..share(testGroup);
      final finder = Walker(fake, three);
      fake.elapse(const Duration(seconds: 20));
      three.link.real.disconnect();
      fake.elapse(const Duration(seconds: 2));
      finder.loc.find(one.userId);
      fake.elapse(const Duration(seconds: 2));
      lora
        ..give(three, 0x0303)
        ..sent.clear();
      fake.elapse(const Duration(seconds: 5));
      expect(w.loc.beingFound, isFalse);
      finder.loc.find(one.userId);
      fake.elapse(const Duration(seconds: 10));
      expect(w.loc.beingFound, isTrue);
      w.loc.dispose();
      finder.loc.dispose();
    });
  });

  test('Find does nothing for someone who shares nothing', () {
    fakeAsync((fake) {
      final ([one, _, three, _], lora) = scene(fake);
      final a = Walker(fake, one);
      final looking = Walker(fake, three);
      looking.loc.find(one.userId);
      three.chat.askToFind(testGroup, one.userId); // even if asked anyway
      fake.elapse(const Duration(minutes: 1));
      expect(a.loc.beingFound, isFalse);
      expect(three.store.peopleLocations, isEmpty);
      expect(crossed(lora, FrameType.roomMsg), 0);
      a.loc.dispose();
      looking.loc.dispose();
    });
  });
}
