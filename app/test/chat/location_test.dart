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
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../support/group.dart';
import 'chat_service_test.dart' show Harness;
import 'replies_reactions_test.dart' show openLastSend;

class FakePositions extends PositionSource {
  FakePositions([this.access = LocationAccess.granted]);
  final LocationAccess access;
  final _fixes = StreamController<GeoFix>.broadcast();
  void emit(GeoFix f) => _fixes.add(f);
  @override
  Future<LocationAccess> requestAccess() async => access;
  @override
  Stream<GeoFix> watch() => _fixes.stream;
}

const here = GeoPoint(51.5007292, -0.1246254);
GeoFix fixAt(GeoPoint p) => GeoFix(p, accuracyM: 8, at: DateTime(2026));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DemoWorld world;
  late Identity identity;
  late Uint8List meshKey;
  late Uint8List crewKey;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    identity = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    meshKey = await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
    crewKey = await groupKey();
  });

  Uint8List dmKeyFor(FakeAsync fake, DemoPeer p) {
    Uint8List? key;
    MeshCrypto.dmKey(
      p.privateKey,
      identity.publicKey,
      p.userId,
      identity.userId,
    ).then((k) => key = k);
    fake.flushMicrotasks();
    return key!;
  }

  InnerPlaintext opened(FakeAsync fake, Harness h, int type, Uint8List key) {
    InnerPlaintext? inner;
    openLastSend(h, type, key).then((i) => inner = i);
    fake.flushMicrotasks();
    return inner!;
  }

  test('a pin goes out encrypted, shows a bubble, and is ACKed', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      final ada = h.peerNamed('Ada');
      final dm = h.service.openDirect(h.store.peer(ada.userId)!);
      h.service.sendPin(dm, fixAt(here));
      fake.elapse(const Duration(seconds: 5));

      final m = h.store.conversation(dm)!.messages.single;
      expect(m.location!.kind, LocationKind.pin);
      expect(m.location!.point, here);
      expect(m.status, DeliveryStatus.delivered);

      final inner = opened(fake, h, FrameType.dm, dmKeyFor(fake, ada));
      expect(inner.location!.mode, LocationMode.pin);
      expect(inner.location!.latE7, here.latE7);
      expect(inner.location!.lonE7, here.lonE7);
      expect(inner.location!.accuracy, 8);
    });
  });

  test('live share: one bubble, updates replace older frames, end is sent', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      final ada = h.peerNamed('Ada');
      final dm = h.service.openDirect(h.store.peer(ada.userId)!);
      final start = h.link.now();
      final until = start.add(const Duration(minutes: 60));

      int? bubble;
      h.service
          .sendLive(dm, fixAt(here), until: until)
          .then((r) => bubble = r.$1);
      fake.elapse(const Duration(seconds: 5));
      expect(bubble, isNotNull);

      final moved = Geo.offset(here, northM: 50);
      h.service.sendLive(dm, fixAt(moved), until: until, bubbleId: bubble);
      fake.elapse(const Duration(seconds: 5));

      final msgs = h.store.conversation(dm)!.messages;
      expect(msgs, hasLength(1), reason: 'updates must not add bubbles');
      expect(msgs.single.location!.point, moved);
      expect(msgs.single.status, DeliveryStatus.delivered);

      final key = dmKeyFor(fake, ada);
      final update = opened(fake, h, FrameType.dm, key);
      expect(update.location!.mode, LocationMode.live);
      expect(update.location!.minutesLeft, 60);
      final dms = h.link.sent.where((s) => s.type == FrameType.dm).toList();
      expect(dms, hasLength(2));
      expect(dms[0].msgId, bubble);
      expect(dms[1].msgId, isNot(bubble), reason: 'each update is a new frame');

      h.service.endLive(dm, bubble!);
      fake.elapse(const Duration(seconds: 5));
      expect(
        opened(fake, h, FrameType.dm, key).location!.mode,
        LocationMode.liveEnd,
      );
      expect(msgs.single.location!.ended, isTrue);
      expect(msgs.single.location!.isActive(h.link.now()), isFalse);
      // Nothing left retrying, nothing marked failed.
      fake.elapse(const Duration(minutes: 3));
      expect(msgs.single.status, DeliveryStatus.delivered);
    });
  });

  test('SOS goes to everyone with TTL 7 and someone answers you', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      h.service.sendSos(active: true, fix: fixAt(here), note: 'help');
      fake.elapse(const Duration(seconds: 10));

      final send = h.link.sent.lastWhere((s) => s.type == FrameType.roomMsg);
      expect(send.ttl, ChatService.sosTtl);
      final inner = opened(fake, h, FrameType.roomMsg, meshKey);
      expect(inner.sos!.active, isTrue);
      expect(inner.sos!.latE7, here.latE7);
      expect(inner.text, 'help');

      final mesh = h.store.conversation(ChatService.meshRoomId)!.messages;
      expect(mesh.single.location!.kind, LocationKind.sos);
      final kofi = h.store.conversation('dm:${h.peerNamed('Kofi').userId}')!;
      expect(kofi.messages.single.text, contains('on my way'));
    });
  });

  test('SOS without a fix says "position unknown"', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      h.service.sendSos(active: true);
      fake.elapse(const Duration(seconds: 1));
      final inner = opened(fake, h, FrameType.roomMsg, meshKey);
      expect(inner.sos!.hasPosition, isFalse);
    });
  });

  test('incoming SOS alerts once, repeats update in place, cancel clears', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      h.link.simulateSos();
      fake.elapse(const Duration(seconds: 1));
      h.link.simulateSos(); // a repeat
      fake.elapse(const Duration(seconds: 1));

      expect(h.events.where((e) => e.kind == ChatEventKind.sos), hasLength(1));
      final sos = h.store.activeSos;
      expect(sos.single.name, 'Mia');
      expect(sos.single.location.note, contains('ankle'));
      final mesh = h.store.conversation(ChatService.meshRoomId)!.messages;
      expect(mesh.where((m) => m.location != null), hasLength(1));
      expect(h.store.locationOf(h.peerNamed('Mia').userId), isNotNull);

      h.link.simulateSosSafe();
      fake.elapse(const Duration(seconds: 1));
      expect(h.store.activeSos, isEmpty);
      expect(h.link.sosRunning, isFalse);
    });
  });

  test('a dismissed SOS stays hidden through repeats', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      h.link.simulateSos();
      fake.elapse(const Duration(seconds: 1));
      h.store.dismissSos(h.store.activeSos.single.message.msgId);
      h.link.simulateSos();
      fake.elapse(const Duration(seconds: 1));
      expect(h.store.activeSos, isEmpty);
      expect(h.events.where((e) => e.kind == ChatEventKind.sos), hasLength(1));
    });
  });

  test('"I see it" stops the alarm; the banner stays; repeats stay quiet', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      h.link.simulateSos();
      fake.elapse(const Duration(seconds: 1));
      final msgId = h.store.activeSos.single.message.msgId;
      expect(h.store.unacknowledgedSos, hasLength(1));

      h.store.acknowledgeSos(msgId);
      expect(h.store.unacknowledgedSos, isEmpty);
      expect(h.store.activeSos, hasLength(1)); // still findable
      expect(h.store.isSosAcknowledged(msgId), isTrue);

      h.link.simulateSos(); // a repeat of the same SOS
      fake.elapse(const Duration(seconds: 1));
      expect(h.store.unacknowledgedSos, isEmpty);

      // Hiding the banner also counts as seeing it.
      h.link.simulateSosSafe();
      fake.elapse(const Duration(seconds: 1));
      h.link.simulateSos(); // a new SOS from Mia
      fake.elapse(const Duration(seconds: 1));
      final next = h.store.activeSos.single.message.msgId;
      expect(next, isNot(msgId));
      expect(h.store.unacknowledgedSos, hasLength(1));
      h.store.dismissSos(next);
      expect(h.store.unacknowledgedSos, isEmpty);
    });
  });

  test('acknowledged SOS are remembered across restarts', () async {
    final repo = MemoryChatRepository();
    const me = LocalUser(userId: 1, nickname: 'You');
    ChatStore(me: me, repo: repo).acknowledgeSos(4242);
    await Future<void>.delayed(Duration.zero);
    final b = ChatStore(me: me, repo: repo)..hydrate(await repo.load());
    expect(b.isSosAcknowledged(4242), isTrue);
  });

  test('SOS inside a password room is ignored', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      final mia = h.peerNamed('Mia');
      Uint8List? crewKey;
      MeshCrypto.roomKey(
        DemoWorld.crewRoom,
        DemoWorld.crewPassword,
      ).then((k) => crewKey = k);
      h.service.joinRoom(DemoWorld.crewRoom, DemoWorld.crewPassword);
      fake.elapse(const Duration(seconds: 3));
      final inner = InnerPlaintext.sos(
        sender: mia.userId,
        sentAt: 0,
        sos: const SosBody(),
      ).encode();
      Frame? f;
      // replies_reactions_test.groupFrame builds a room frame for any key.
      _roomFrame(crewKey!, mia, inner).then((x) => f = x);
      fake.flushMicrotasks();
      h.link.hearFrame(f!);
      fake.elapse(const Duration(seconds: 1));
      expect(h.store.activeSos, isEmpty);
    });
  });

  test('incoming live share is one bubble that follows the sender', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      final ada = h.peerNamed('Ada');
      world.anchor = here;
      for (var step = 0; step < 3; step++) {
        world.liveFrame(ada, 0x1A2B, step).then((f) => h.link.hearFrame(f!));
        fake.elapse(const Duration(seconds: 15));
      }
      final dm = h.store.conversation('dm:${ada.userId}')!.messages;
      expect(dm, hasLength(1));
      expect(dm.single.location!.kind, LocationKind.live);
      expect(dm.single.location!.isActive(h.link.now()), isTrue);
      final seen = h.store.locationOf(ada.userId)!;
      expect(
        Geo.distanceM(
          seen.location.point!,
          world.positionOf(ada, step: 2).point,
        ),
        lessThan(0.05),
      );
      expect(
        h.events.where(
          (e) =>
              e.kind == ChatEventKind.incoming &&
              e.conversationId == 'dm:${ada.userId}',
        ),
        hasLength(1),
        reason: 'only the start of a share alerts',
      );

      world
          .liveFrame(ada, 0x1A2B, 3, end: true)
          .then((f) => h.link.hearFrame(f!));
      fake.elapse(const Duration(seconds: 2));
      expect(dm, hasLength(1));
      expect(dm.single.location!.ended, isTrue);
    });
  });

  test(
    'incoming until-stopped share: no end time, ends after 10 min quiet',
    () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        final ada = h.peerNamed('Ada');
        world.anchor = here;
        void hear(int step) {
          world
              .liveFrame(ada, 0x1A2B, step, minutesLeft: 255)
              .then((f) => h.link.hearFrame(f!));
          fake.elapse(const Duration(seconds: 2));
        }

        hear(0);
        final dm = h.store.conversation('dm:${ada.userId}')!.messages;
        final l = dm.single.location!;
        expect(l.untilStopped, isTrue);
        expect(l.isActive(h.link.now()), isTrue);
        // Updates every 2 minutes keep it live for hours.
        for (var step = 1; step <= 90; step++) {
          fake.elapse(const Duration(minutes: 2) - const Duration(seconds: 2));
          hear(step % 5);
        }
        expect(dm, hasLength(1));
        expect(dm.single.location!.isActive(h.link.now()), isTrue);
        // Then silence (out of range / phone off): ended after 10 minutes.
        fake.elapse(const Duration(minutes: 9));
        expect(dm.single.location!.isActive(h.link.now()), isTrue);
        fake.elapse(const Duration(minutes: 2));
        expect(dm.single.location!.isActive(h.link.now()), isFalse);
      });
    },
  );

  group('LocationService', () {
    test('until-stopped share runs for hours, ignores +1 h, ends on Stop', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        joinGroup(fake, h.service);
        final positions = FakePositions();
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: positions,
          headings: NoHeadingSource(),
          now: h.link.now,
        );
        loc.start();
        fake.flushMicrotasks();
        positions.emit(fixAt(here));
        fake.flushMicrotasks();

        loc.startLive(testGroup, untilStopped: true);
        fake.elapse(const Duration(seconds: 1));
        expect(loc.live!.untilStopped, isTrue);
        var inner = opened(fake, h, FrameType.roomMsg, crewKey);
        expect(inner.location!.minutesLeft, 255);
        expect(inner.location!.untilStopped, isTrue);

        fake.elapse(const Duration(hours: 5));
        expect(loc.live, isNotNull, reason: 'no time limit');
        inner = opened(fake, h, FrameType.roomMsg, crewKey);
        expect(inner.location!.mode, LocationMode.live);
        expect(inner.location!.minutesLeft, 255);
        final bubble = h.store
            .conversation(testGroup)!
            .messages
            .lastWhere((m) => m.outgoing)
            .location!;
        expect(bubble.untilStopped, isTrue);
        expect(bubble.isActive(h.link.now()), isTrue);

        final before = loc.live!.until;
        loc.extendLive(); // not offered, and a no-op
        expect(loc.live!.until, before);

        loc.stopLive();
        fake.elapse(const Duration(seconds: 1));
        expect(loc.live, isNull);
        inner = opened(fake, h, FrameType.roomMsg, crewKey);
        expect(inner.location!.mode, LocationMode.liveEnd);
        loc.dispose();
      });
    });

    test('timed shares stay under 255 minutes (255 means until stopped)', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        joinGroup(fake, h.service);
        final positions = FakePositions();
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: positions,
          headings: NoHeadingSource(),
          now: h.link.now,
        );
        loc.start();
        fake.flushMicrotasks();
        positions.emit(fixAt(here));
        fake.flushMicrotasks();
        loc.startLive(testGroup);
        fake.elapse(const Duration(seconds: 1));
        for (var i = 0; i < 6; i++) {
          loc.extendLive();
          fake.flushMicrotasks();
        }
        fake.elapse(const Duration(seconds: 1));
        final inner = opened(fake, h, FrameType.roomMsg, crewKey);
        expect(inner.location!.minutesLeft, 254);
        expect(inner.location!.untilStopped, isFalse);
        loc.stopLive();
        fake.flushMicrotasks();
        loc.dispose();
      });
    });

    test('live share: every 2 min on the move, every 5 min standing still, '
        'and ends itself after 60 min', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        joinGroup(fake, h.service, quiet: true);
        h.link.sent.clear();
        final positions = FakePositions();
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: positions,
          headings: NoHeadingSource(),
          now: h.link.now,
        );
        loc.start();
        fake.flushMicrotasks();
        positions.emit(fixAt(here));
        fake.flushMicrotasks();

        loc.startLive(testGroup);
        fake.elapse(const Duration(seconds: 1));
        expect(loc.live, isNotNull);
        // Distinct frames (each room location frame also goes out a second
        // time, byte for byte, 20 s later: DECISIONS #66).
        int rooms() => h.link.sent
            .where((s) => s.type == FrameType.roomMsg)
            .map((s) => s.msgId)
            .toSet()
            .length;
        expect(rooms(), 1);

        for (var i = 1; i <= 5; i++) {
          positions.emit(
            fixAt(GeoPoint(here.lat + i * 0.0003, here.lon)), // 33 m
          );
          fake.elapse(const Duration(minutes: 2));
        }
        expect(rooms(), 6);
        final sends = h.link.sent
            .where((s) => s.type == FrameType.roomMsg)
            .toList();
        // Updates at 0, 2, … 10 min; repeats 20 s after each but the last.
        expect(sends, hasLength(11));
        for (var i = 0; i < 5; i++) {
          final first = sends[2 * i];
          final again = sends[2 * i + 1];
          expect(again.msgId, first.msgId);
          expect(again.payload, first.payload, reason: 'identical copy');
          expect(again.ttl, first.ttl);
        }

        fake.elapse(const Duration(minutes: 18));
        expect(rooms(), 9, reason: 'standing still for 18 min');

        fake.elapse(const Duration(minutes: 33));
        expect(loc.live, isNull);
        final last = opened(fake, h, FrameType.roomMsg, crewKey);
        expect(last.location!.mode, LocationMode.liveEnd);
        final bubbles = h.store
            .conversation(testGroup)!
            .messages
            .where((m) => m.outgoing);
        expect(bubbles, hasLength(1));
        loc.dispose();
      });
    });

    test('SOS repeats every 60 s; cancel is sent twice', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        final positions = FakePositions();
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: positions,
          headings: NoHeadingSource(),
          now: h.link.now,
        );
        loc.startSos(note: 'by the stage');
        fake.elapse(const Duration(seconds: 1));
        // No fix yet: position unknown. The first fix is sent at once.
        expect(
          opened(fake, h, FrameType.roomMsg, meshKey).sos!.hasPosition,
          isFalse,
        );
        positions.emit(fixAt(here));
        fake.elapse(const Duration(seconds: 1));
        expect(
          opened(fake, h, FrameType.roomMsg, meshKey).sos!.latE7,
          here.latE7,
        );

        int sosFrames() => h.link.sent
            .where(
              (s) => s.type == FrameType.roomMsg && s.ttl == ChatService.sosTtl,
            )
            .length;
        final before = sosFrames();
        fake.elapse(const Duration(minutes: 3));
        expect(sosFrames(), before + 3);
        expect(loc.sos!.sent, greaterThanOrEqualTo(5));

        loc.cancelSos();
        fake.elapse(const Duration(seconds: 1));
        expect(
          opened(fake, h, FrameType.roomMsg, meshKey).sos!.active,
          isFalse,
        );
        final atCancel = sosFrames();
        fake.elapse(const Duration(seconds: 20));
        expect(sosFrames(), atCancel + 1);
        fake.elapse(const Duration(minutes: 5));
        expect(sosFrames(), atCancel + 1, reason: 'no more repeats');
        final mine = h.store
            .conversation(ChatService.meshRoomId)!
            .messages
            .where((m) => m.outgoing && m.location != null);
        expect(mine.single.location!.ended, isTrue);
        loc.dispose();
      });
    });

    test('SOS without a board still shows, and goes out once connected', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: FakePositions(LocationAccess.denied),
          headings: NoHeadingSource(),
          now: h.link.now,
        );
        loc.startSos();
        fake.elapse(const Duration(seconds: 1));
        expect(loc.sos!.lastError, isNotNull);
        expect(loc.sos!.sent, 0);
        h.connect(fake);
        // Sent the moment the board connects (DECISIONS #92)...
        expect(loc.sos!.lastError, isNull);
        expect(loc.sos!.sent, 1);
        // ...and then every minute as usual.
        fake.elapse(const Duration(seconds: 60));
        expect(loc.sos!.sent, 2);
        loc.dispose();
      });
    });

    test('an SOS left on when the app closed resumes; live shares end', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        joinGroup(fake, h.service);
        // Yesterday's session: an SOS that was never cancelled + a live share.
        h.service.sendSos(active: true, fix: fixAt(here), note: 'stuck');
        h.service.sendLive(
          testGroup,
          fixAt(here),
          until: h.link.now().add(const Duration(hours: 1)),
        );
        fake.elapse(const Duration(seconds: 2));
        Conversation saved(String id) {
          final c = h.store.conversation(id)!;
          return c.copyWithoutMessages()..messages.addAll(
            c.messages.where((m) => m.outgoing).map((m) => m.copy()),
          );
        }

        final sosBubble = saved(ChatService.meshRoomId).messages.single;

        // "Restart": a fresh store hydrated from what was saved.
        final h2 = Harness(fake, world, identity)..connect(fake);
        h2.store.hydrate(
          StoredData(
            conversations: [saved(ChatService.meshRoomId), saved(testGroup)],
            peers: const [],
            settings: const {},
          ),
        );
        final live = h2.store
            .conversation(testGroup)!
            .messages
            .firstWhere((m) => m.location!.kind == LocationKind.live);
        expect(live.location!.ended, isTrue);

        final loc = LocationService(
          service: h2.service,
          store: h2.store,
          positions: FakePositions(),
          headings: NoHeadingSource(),
          now: h2.link.now,
        );
        // Both harnesses seed Random(3); draw two ids so h2's next id isn't
        // the same as the old bubble's by coincidence.
        h2.service.announceNow();
        h2.service.announceNow();
        loc.resumeSos();
        fake.elapse(const Duration(seconds: 1));
        expect(loc.sos, isNotNull);
        expect(loc.sos!.bubbleId, sosBubble.msgId);
        expect(loc.sos!.note, 'stuck');
        final sent = h2.link.sent.where((s) => s.ttl == ChatService.sosTtl);
        expect(sent, isNotEmpty);
        expect(
          sent.first.msgId,
          isNot(sosBubble.msgId),
          reason: 'a fresh msg_id, or receivers drop it as a duplicate',
        );
        fake.elapse(const Duration(minutes: 2));
        expect(loc.sos!.sent, 3);
        final mine = h2.store
            .conversation(ChatService.meshRoomId)!
            .messages
            .where((m) => m.outgoing && m.location?.kind == LocationKind.sos);
        expect(mine, hasLength(1), reason: 'no second SOS bubble');
        loc.dispose();
      });
    });

    test('no GPS: sharing explains why', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        joinGroup(fake, h.service);
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: FakePositions(LocationAccess.denied),
          headings: NoHeadingSource(),
          now: h.link.now,
        );
        String? error;
        loc.sendPin(testGroup).then((e) => error = e);
        fake.flushMicrotasks();
        expect(error, 'Allow location access first');
        loc.dispose();
      });
    });

    test('approximate pin: snapped to the ~1 km grid, accuracy 255', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        joinGroup(fake, h.service);
        final positions = FakePositions();
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: positions,
          headings: NoHeadingSource(),
          now: h.link.now,
        );
        loc.start();
        fake.flushMicrotasks();
        positions.emit(fixAt(here));
        fake.flushMicrotasks();
        loc.sendPin(testGroup, approximate: true);
        fake.elapse(const Duration(seconds: 1));

        final inner = opened(fake, h, FrameType.roomMsg, crewKey);
        final sent = GeoPoint.fromE7(
          inner.location!.latE7,
          inner.location!.lonE7,
        );
        expect(sent.lat, closeTo(51.50, 1e-6));
        expect(sent, isNot(here));
        expect(Geo.distanceM(sent, here), lessThan(1000));
        expect(inner.location!.accuracy, 255);
        final bubble = h.store
            .conversation(testGroup)!
            .messages
            .last;
        expect(bubble.location!.approximate, isTrue);
        expect(bubble.location!.point, sent, reason: 'exact spot not kept');
        loc.dispose();
      });
    });

    test('history limit deletes old positions but keeps the bubbles', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity)..connect(fake);
        joinGroup(fake, h.service);
        final positions = FakePositions();
        final loc = LocationService(
          service: h.service,
          store: h.store,
          positions: positions,
          headings: NoHeadingSource(),
          now: h.link.now,
          history: LocationHistory.hour,
        );
        loc.start();
        fake.flushMicrotasks();
        positions.emit(fixAt(here));
        fake.flushMicrotasks();
        loc.sendPin(testGroup);
        loc.startLive(testGroup);
        fake.elapse(const Duration(seconds: 1));
        loc.startHistoryCleanup();
        List<SharedLocation> mine() => h.store
            .conversation(testGroup)!
            .messages
            .where((m) => m.outgoing && m.location != null)
            .map((m) => m.location!)
            .toList();
        expect(mine().where((l) => l.removed), isEmpty);

        fake.elapse(const Duration(minutes: 61));
        final pin = mine().firstWhere((l) => l.kind == LocationKind.pin);
        expect(pin.removed, isTrue);
        expect(pin.point, isNull);
        // The live share was still running an hour in (it's updated every
        // 2 min), so it keeps its position.
        final live = mine().firstWhere((l) => l.kind == LocationKind.live);
        expect(live.removed, isFalse);
        expect(mine(), hasLength(2), reason: 'bubbles stay');
        loc.dispose();
      });
    });
  });

  test('likely-within grows with time for running shares only', () {
    final t0 = DateTime(2026, 12, 6, 12);
    final live = SharedLocation(
      kind: LocationKind.live,
      updatedAt: t0,
      point: here,
      accuracyM: 10,
      liveUntil: t0.add(const Duration(hours: 1)),
    );
    expect(live.likelyWithinM(t0), 10);
    expect(
      live.likelyWithinM(t0.add(const Duration(minutes: 5))),
      closeTo(10 + 300 * SharedLocation.walkingMps, 0.01),
    );
    expect(
      live.likelyWithinM(t0.add(const Duration(minutes: 59))),
      10 + SharedLocation.maxDriftM,
    );
    final pin = SharedLocation(
      kind: LocationKind.pin,
      updatedAt: t0,
      point: here,
      accuracyM: 10,
    );
    expect(pin.likelyWithinM(t0.add(const Duration(hours: 2))), 10);
  });

  test('room location frames go out twice; DM ones once', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      joinGroup(fake, h.service, quiet: true);
      h.link.sent.clear();
      h.service.sendPin(testGroup, fixAt(here));
      final ada = h.peerNamed('Ada');
      final dm = h.service.openDirect(h.store.peer(ada.userId)!);
      h.service.sendPin(dm, fixAt(here));
      fake.elapse(const Duration(seconds: 5));
      List<int> rooms() => h.link.sent
          .where((s) => s.type == FrameType.roomMsg)
          .map((s) => s.msgId)
          .toList();
      expect(rooms(), hasLength(1));
      fake.elapse(const Duration(seconds: 20));
      expect(rooms(), hasLength(2));
      expect(rooms().toSet(), hasLength(1), reason: 'same msg_id');
      expect(
        h.link.sent.where((s) => s.type == FrameType.dm),
        hasLength(1),
        reason: 'DMs are ACKed instead',
      );
      // Text messages aren't repeated.
      h.service.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 30));
      expect(rooms(), hasLength(3));
    });
  });
}

Future<Frame> _roomFrame(Uint8List key, DemoPeer p, Uint8List inner) async {
  final nonce = Uint8List.fromList(List.generate(12, (i) => i + 7));
  final shell = Frame(
    type: FrameType.roomMsg,
    ttl: 1,
    src: p.nodeId,
    dst: broadcastId,
    msgId: 0x5050,
    payload: Uint8List(2 + 12 + inner.length + 16),
  );
  final ct = await MeshCrypto.seal(key, nonce, inner, shell.associatedData());
  return Frame(
    type: shell.type,
    ttl: shell.ttl,
    src: shell.src,
    dst: shell.dst,
    msgId: shell.msgId,
    payload: RoomMsgPayload(
      roomTag: MeshCrypto.roomTag(key),
      nonce: nonce,
      ciphertext: ct,
    ).encode(),
  );
}
