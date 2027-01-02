// Location and SOS to phones nearby (DECISIONS #106).
import 'dart:async';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_offer.dart';
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/theme/app_colors.dart';
import 'package:lorachat/ui/widgets/location_marks.dart';

import '../chat/location_test.dart' show FakePositions, fixAt, here;
import '../support/group.dart';
import 'phone_mesh_link_test.dart' show App, FakeAir;

const _board = DiscoveredBoard(id: 'b', name: 'LoRaChat-1A2B', rssi: -50);
const _mesh = ChatService.meshRoomId;

/// As it arrives: positions travel in steps of 1e-7 degrees.
Matcher at(GeoPoint p) => equals(GeoPoint.fromE7(p.latE7, p.lonE7));

void main() {
  late DemoWorld world;
  late List<Identity> ids;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < 3; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(20 + i)),
    ];
    await groupKey();
  });

  const settle = Duration(seconds: 30);

  List<App> people(FakeAsync fake, int n) {
    final air = FakeAir();
    return [
      for (final (i, name) in ['Ada', 'Kofi', 'Mia'].take(n).indexed)
        App(fake, air, name, ids[i], world),
    ];
  }

  (LocationService, FakePositions) location(
    App a, {
    Duration repeat = const Duration(seconds: 15),
  }) {
    final gps = FakePositions();
    return (
      LocationService(
        service: a.chat,
        store: a.store,
        positions: gps,
        headings: NoHeadingSource(),
        now: a.link.now,
        cancelRepeatAfter: repeat,
      ),
      gps,
    );
  }

  void lose(App a) => a.board
    ..failConnect = true
    ..drop();

  List<BleSend> lora(App a, int type) => a.board.writes
      .whereType<BleSend>()
      .where((m) => m.type == type)
      .toList();

  test('a live share moves every 12 s, only for who it is shared with', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, 3);
      for (final a in [ada, kofi, mia]) {
        a.link.setUsePhones(true);
      }
      fake.elapse(settle);
      final (loc, gps) = location(ada);
      loc.start();
      fake.flushMicrotasks();
      gps.emit(fixAt(here));
      loc.startLive(ada.dm(kofi));
      fake.elapse(const Duration(seconds: 2));
      for (var i = 1; i <= 5; i++) {
        final there = Geo.offset(here, northM: 10.0 * i);
        gps.emit(fixAt(there));
        fake.elapse(const Duration(seconds: 13));
        final seen = kofi.store.locationOf(ada.userId)!.location;
        expect(seen.point, at(there));
        expect(
          kofi.link.now().difference(seen.updatedAt),
          lessThan(const Duration(seconds: 15)),
        );
      }
      expect(kofi.withApp(ada), hasLength(1), reason: 'one bubble');
      expect(mia.store.peopleLocations, isEmpty);

      ada.radio.walkAway();
      fake.elapse(const Duration(minutes: 11));
      final old = kofi.store.locationOf(ada.userId)!.location;
      expect(markerColor(old, kofi.link.now()), AppColors.markerStale);
      loc.dispose();
    });
  });

  test('the extra updates cost no airtime, and stop without a phone near', () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      ada.link.real.connect(_board);
      kofi.link.setUsePhones(true);
      fake.elapse(settle);
      ada.store.peer(kofi.userId)!.nodeId = 0x2E11;
      final (loc, gps) = location(ada);
      loc.start();
      fake.flushMicrotasks();
      gps.emit(fixAt(here));
      loc.startLive(ada.dm(kofi));
      fake.elapse(const Duration(seconds: 100));
      expect(lora(ada, FrameType.dm), hasLength(1));
      final there = Geo.offset(here, northM: 40);
      gps.emit(fixAt(there));
      fake.elapse(const Duration(seconds: 13));
      expect(kofi.store.locationOf(ada.userId)!.location.point, at(there));
      expect(lora(ada, FrameType.dm), hasLength(1));
      loc.dispose();
    });
  });

  test('a normal share waits for the question to be answered', () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      for (final a in [ada, kofi]) {
        joinGroup(fake, a.chat);
      }
      ada.link.real.connect(_board);
      kofi.link.setUsePhones(true);
      fake.elapse(settle);
      final (loc, gps) = location(ada);
      loc.start();
      fake.flushMicrotasks();
      gps.emit(fixAt(here));
      loc.startLive(testGroup);
      fake.elapse(const Duration(seconds: 2));
      lose(ada);
      fake.elapse(const Duration(seconds: 1));
      gps.emit(fixAt(Geo.offset(here, northM: 40)));
      fake.elapse(const Duration(minutes: 1));
      expect(ada.phones.nearby, 1);
      expect(kofi.store.locationOf(ada.userId)!.location.point, at(here));
      loc.dispose();
    });
  });

  test('both boards dead: an SOS goes out at once, without asking', () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      for (final a in [ada, kofi]) {
        joinGroup(fake, a.chat);
      }
      for (final a in [ada, kofi]) {
        a.link.real.connect(_board);
      }
      fake.elapse(settle);
      lose(ada);
      lose(kofi);
      fake.elapse(const Duration(seconds: 5));
      final offer = PhoneOffer(ada.link);
      final (loc, gps) = location(ada);
      loc.start();
      fake.flushMicrotasks();
      gps.emit(fixAt(here));
      ada.chat.sendText(testGroup, 'a normal message waits');
      loc.startSos(note: 'twisted ankle');
      fake.elapse(const Duration(seconds: 2));
      final alarm = kofi.store.unacknowledgedSos.single;
      expect(alarm.userId, ada.userId);
      expect(alarm.location.point, at(here));
      expect(alarm.location.note, 'twisted ankle');
      expect([loc.sos!.sent, loc.sos!.lastError], [1, isNull]);
      for (final a in [ada, kofi]) {
        expect(a.link.usingPhones, isFalse);
      }
      expect(kofi.store.conversation(_mesh)!.messages, hasLength(1));
      expect(kofi.store.conversation(testGroup)!.messages, isEmpty);

      // Tapped once, the alarm stays quiet while the position keeps moving.
      kofi.store.acknowledgeSos(alarm.message.msgId);
      final there = Geo.offset(here, northM: 25);
      gps.emit(fixAt(there));
      fake.elapse(const Duration(seconds: 14));
      expect(kofi.store.unacknowledgedSos, isEmpty);
      expect(kofi.store.activeSos.single.location.point, at(there));
      expect(loc.sos!.sent, 1, reason: 'the count is per minute');

      loc.cancelSos();
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      expect(loc.safeWaiting(null), isFalse, reason: 'it was never on LoRa');
      offer.dispose();
      loc.dispose();
    });
  });

  test('no board at all, someone comes near later: they get the SOS', () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.real.connect(_board);
      kofi.radio.inRange = false;
      fake.elapse(settle);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      expect([loc.sos!.sent, loc.sos!.lastError], [0, isNotNull]);
      kofi.radio.inRange = true;
      fake.elapse(const Duration(seconds: 8));
      expect(kofi.store.unacknowledgedSos, hasLength(1));
      expect([loc.sos!.sent, loc.sos!.lastError], [1, isNull]);
      expect(lora(kofi, FrameType.roomMsg), isEmpty, reason: 'not passed on');

      loc.cancelSos();
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      expect(ada.radio.up, isFalse, reason: 'nothing needs it any more');
      loc.dispose();
    });
  });

  test("the board comes back: the SOS goes over LoRa too, I'm safe to both", () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      ada.link.real.connect(_board);
      kofi.link.setUsePhones(true);
      fake.elapse(settle);
      lose(ada);
      fake.elapse(const Duration(seconds: 3));
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(const Duration(seconds: 3));
      expect(kofi.store.activeSos, hasLength(1));
      expect(lora(ada, FrameType.roomMsg), isEmpty);

      ada.board.failConnect = false;
      fake.elapse(const Duration(seconds: 40));
      final sent = lora(ada, FrameType.roomMsg).length;
      expect(sent, greaterThan(0));
      expect(kofi.store.activeSos, hasLength(1), reason: 'still one');
      loc.cancelSos();
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      expect(lora(ada, FrameType.roomMsg), hasLength(sent + 2));
      expect(loc.safeWaiting(null), isFalse);
      loc.dispose();
    });
  });

  test("I'm safe waits for phones that walked away, but not forever", () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.setUsePhones(true);
      final (loc, _) = location(ada);
      void sosThenAlone() {
        kofi.radio.inRange = true;
        loc.startSos();
        fake.elapse(settle);
        expect(kofi.store.activeSos, hasLength(1));
        kofi.radio.walkAway();
        fake.elapse(const Duration(seconds: 1));
        loc.cancelSos();
        fake.elapse(settle);
        expect(loc.safeWaiting(null), isTrue);
      }

      sosThenAlone();
      kofi.radio.inRange = true;
      fake.elapse(settle);
      expect(kofi.store.activeSos, isEmpty);
      expect(loc.safeWaiting(null), isFalse);

      sosThenAlone();
      fake.elapse(const Duration(minutes: 31));
      expect(loc.safeWaiting(null), isFalse);
      expect(loc.safeMissed(null), isTrue, reason: 'it says so');
      expect(ada.radio.up, isFalse);
      loc.dispose();
    });
  });

  test("I'm safe waits for the person who got the SOS, not just anyone", () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, 3);
      kofi.link.setUsePhones(true);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      kofi.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      loc.cancelSos();
      mia.link.setUsePhones(true);
      fake.elapse(const Duration(minutes: 2));
      expect(ada.phones.nearby, 1);
      expect(loc.safeWaiting(null), isTrue);
      kofi.radio.inRange = true;
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      expect([loc.safeWaiting(null), loc.safeMissed(null)], [false, false]);
      loc.dispose();
    });
  });

  test("I'm safe is tried again for a phone that missed it", () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, 3);
      ada.radio.air.tooFar.add({'Kofi', 'Mia'}); // Mia can't pass it on
      kofi.link.setUsePhones(true);
      mia.link.setUsePhones(true);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      expect(kofi.store.activeSos, hasLength(1));
      ada.radio.deaf.add('Kofi');
      loc.cancelSos();
      fake.elapse(const Duration(minutes: 1));
      expect(mia.store.activeSos, isEmpty);
      expect(kofi.store.activeSos, hasLength(1));
      expect(loc.safeWaiting(null), isTrue);
      ada.radio.deaf.clear();
      fake.elapse(settle);
      expect(kofi.store.activeSos, isEmpty);
      loc.dispose();
    });
  });

  test('restored with no board ever: it stops listening and trying', () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.setUsePhones(true);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      kofi.radio.walkAway();
      loc.cancelSos();
      fake.elapse(settle);
      loc.dispose();
      final (again, _) = location(ada);
      again.resumeSos();
      fake.elapse(const Duration(minutes: 31));
      expect(ada.radio.up, isFalse);
      fake.elapse(const Duration(hours: 12));
      expect(again.blocksBoardSwitch, isNull);
      again.dispose();
    });
  });

  test("after a restart, I'm safe still reaches a phone that comes back", () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.setUsePhones(true);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      kofi.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      loc.cancelSos();
      fake.elapse(settle);
      loc.dispose();

      ada.link.real.connect(_board);
      final (again, _) = location(ada);
      again.resumeSos();
      fake.elapse(const Duration(minutes: 2));
      expect(kofi.store.activeSos, hasLength(1));
      kofi.radio.inRange = true;
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      again.dispose();
    });
  });

  test("closing the app right after I'm safe doesn't lose it", () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.setUsePhones(true);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      loc.cancelSos();
      // Nothing was sent yet.
      final (_, bubble) = ada.store.owedAllClears.single;
      expect(bubble.location!.ended, isTrue);
      loc.dispose();
    });
  });

  test("a phone that reports late still hears I'm safe", () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, 3);
      ada.radio.air.tooFar.add({'Kofi', 'Mia'});
      ada.link.real.connect(_board);
      kofi.link.setUsePhones(true);
      mia.link.setUsePhones(true);
      fake.elapse(settle);
      ada.radio
        ..slow.add('Mia')
        ..stuck = Completer();
      final (loc, _) = location(ada, repeat: const Duration(seconds: 1));
      loc.startSos();
      fake.elapse(const Duration(seconds: 1));
      expect(kofi.store.activeSos, hasLength(1));
      kofi.radio.walkAway();
      loc.cancelSos();
      fake.elapse(const Duration(seconds: 4));
      expect(ada.store.owedAllClears, isEmpty, reason: 'all known ones told');
      fake.elapse(const Duration(minutes: 1)); // Mia's write times out
      expect(ada.store.owedAllClears, hasLength(1));
      kofi.radio.inRange = true;
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      loc.dispose();
    });
  });

  test("I'm safe after a second SOS also reaches who only got the first", () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.setUsePhones(true);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      kofi.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      loc.cancelSos();
      fake.elapse(const Duration(seconds: 5));
      loc.startSos();
      fake.elapse(const Duration(seconds: 5));
      expect(loc.sos!.sentPhones, isFalse, reason: 'nobody got this one');
      loc.cancelSos();
      fake.elapse(const Duration(seconds: 5));
      expect(loc.safeWaiting(null), isTrue);
      kofi.radio.inRange = true;
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      expect(loc.safeWaiting(null), isFalse);
      loc.dispose();
    });
  });

  test("closing the app while the SOS is still being sent keeps I'm safe", () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      final (loc, _) = location(ada);
      loc.startSos(); // nobody near
      fake.elapse(const Duration(seconds: 1));
      ada.radio.stuck = Completer();
      kofi.link.setUsePhones(true);
      while (ada.phones.nearby == 0) {
        fake.elapse(const Duration(milliseconds: 100));
        if (ada.phones.nearby == 0 && ada.radio.air.links.isNotEmpty) {
          ada.radio.stuck?.complete();
          ada.radio.stuck = null;
        }
      }
      ada.radio.stuck ??= Completer();
      loc.setSosNote('leg');
      fake.flushMicrotasks();
      loc.cancelSos();
      expect(ada.store.owedAllClears, hasLength(1));
      loc.dispose();
    });
  });

  test("after a restart, an old I'm safe doesn't end a newer SOS", () {
    fakeAsync((fake) {
      final [ada, _] = people(fake, 2);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(const Duration(seconds: 1));
      loc.cancelSos();
      fake.elapse(const Duration(seconds: 1));
      final old = ada.store.conversation(_mesh)!.messages.single;
      loc.startSos();
      fake.elapse(const Duration(seconds: 1));
      ada.store.updateLocation(_mesh, old.msgId, (l) => l.safeOwed = true);
      loc.dispose();
      final (again, _) = location(ada);
      again.resumeSos();
      fake.flushMicrotasks();
      expect(ada.store.owedAllClears, isEmpty);
      expect(again.sos, isNotNull);
      again.dispose();
    });
  });

  test('both links drop while one phone is slow: the other one got it', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = people(fake, 3);
      for (final a in [ada, kofi, mia]) {
        a.link.setUsePhones(true);
      }
      fake.elapse(settle);
      ada.radio
        ..slow.add('Mia')
        ..stuck = Completer();
      kofi.radio.deaf.add('Mia');
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(const Duration(seconds: 5));
      expect(kofi.store.activeSos, hasLength(1));
      ada.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      ada.radio.stuck!.completeError(StateError('gone'));
      ada.radio.stuck = null;
      fake.flushMicrotasks();
      expect(loc.sos!.sentPhones, isTrue);
      loc.cancelSos();
      fake.elapse(const Duration(minutes: 1));
      expect(loc.safeWaiting(null), isTrue);
      ada.radio.inRange = true;
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      loc.dispose();
    });
  });

  test("a late answer about an older I'm safe leaves the newer one alone", () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      final crew = ChatService.roomId(DemoWorld.crewRoom);
      for (final a in [ada, kofi]) {
        a.chat.joinRoom(DemoWorld.crewRoom, DemoWorld.crewPassword);
        fake.elapse(const Duration(seconds: 5));
      }
      ada.link.real.connect(_board);
      fake.elapse(settle);
      final (loc, _) = location(ada);
      loc.startSos(groupId: crew);
      fake.elapse(const Duration(seconds: 5));
      ada.board.noTxDone = true;
      loc.cancelSos(groupId: crew); // answered a minute later
      fake.elapse(const Duration(seconds: 1));
      ada.board.noTxDone = false;
      kofi.link.setUsePhones(true);
      loc.startSos(groupId: crew);
      fake.elapse(settle);
      expect(kofi.store.activeSos, hasLength(1));
      kofi.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      loc.cancelSos(groupId: crew);
      fake.elapse(const Duration(minutes: 2));
      expect(loc.safeWaiting(crew), isTrue);
      kofi.radio.inRange = true;
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.store.activeSos, isEmpty);
      loc.dispose();
    });
  });

  test('a stuck Bluetooth write does not hold up the SOS over LoRa', () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.setUsePhones(true);
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      ada.radio.stuck = Completer();
      fake.elapse(const Duration(seconds: 15));
      ada.link.real.connect(_board);
      fake.elapse(settle);
      expect(lora(ada, FrameType.roomMsg), isNotEmpty);
      expect(loc.sos!.sentLora, isTrue);
      loc.dispose();
    });
  });

  test('a practice SOS on the demo board never reaches a phone', () {
    fakeAsync((fake) {
      final [ada, kofi] = people(fake, 2);
      kofi.link.setUsePhones(true);
      ada.link.setUseDemo(true);
      fake.elapse(const Duration(seconds: 1));
      final (loc, _) = location(ada);
      loc.startSos();
      fake.elapse(settle);
      expect(ada.radio.up, isFalse);
      expect(kofi.store.activeSos, isEmpty);
      loc.dispose();
    });
  });

  test('an older update that comes late changes nothing', () {
    fakeAsync((fake) {
      final [ada, _] = people(fake, 2);
      final t = ada.link.now();
      void hear(int? sentS, {bool ended = false, double north = 0}) =>
          ada.store.applyIncomingLocation(
            _mesh,
            ChatMessage(
              msgId: 100 + (sentS ?? 99),
              text: 'SOS',
              outgoing: false,
              at: t,
              senderUserId: 7,
              senderName: 'Mia',
              sentAt: sentS == null ? null : t.add(Duration(seconds: sentS)),
              location: SharedLocation(
                kind: LocationKind.sos,
                updatedAt: t,
                point: Geo.offset(here, northM: north),
                ended: ended,
              ),
            ),
          );
      hear(0);
      hear(20, north: 20);
      hear(10, north: 10); // over LoRa, sent before the last one
      expect(
        ada.store.activeSos.single.location.point,
        Geo.offset(here, northM: 20),
      );
      hear(5, ended: true); // their clock was set back
      expect(ada.store.activeSos, isEmpty);
      hear(15);
      expect(ada.store.activeSos, isEmpty, reason: 'no second alarm');
      hear(60);
      expect(ada.store.activeSos, hasLength(1), reason: 'a new one');
      hear(50, ended: true); // of the one before, slow over LoRa
      expect(ada.store.activeSos, hasLength(1));
      hear(null, ended: true); // their phone doesn't know the time
      expect(ada.store.activeSos, isEmpty);
    });
  });
}
