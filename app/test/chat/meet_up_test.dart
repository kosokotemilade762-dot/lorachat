// Meet-ups on the map: the alert and the reminder (docs/design/places.md, A7).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/notify/message_notifier.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import 'chat_features_test.dart' show CrewHarness, crew;
import 'location_test.dart' show here;
import 'replies_reactions_test.dart' show FakeSink;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DemoWorld world;
  late Identity me;
  late Uint8List crewKey;
  late Uint8List meshKey;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    me = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    crewKey = await MeshCrypto.roomKey(
      DemoWorld.crewRoom,
      DemoWorld.crewPassword,
    );
    meshKey = await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
  });

  void meetTest(
    String name,
    void Function(CrewHarness c, FakeSink sink, MessageNotifier n) body,
  ) => test(
    name,
    () => fakeAsync((fake) {
      final c = CrewHarness(fake, world, me, crewKey, meshKey);
      final sink = FakeSink();
      final n = MessageNotifier(
        store: c.h.store,
        service: c.h.service,
        sink: sink,
        now: c.h.link.now,
      )..start();
      fake.flushMicrotasks();
      body(c, sink, n);
      n.dispose();
      c.h.service.dispose();
    }),
  );

  /// Ada's meet-up, [inMin] minutes from now (null: no time).
  PlaceBody meetUp(CrewHarness c, int id, int? inMin, {String name = ''}) =>
      PlaceBody(
        id: id,
        by: c.h.peerNamed('Ada').userId,
        at: c.now,
        latE7: here.latE7,
        lonE7: here.lonE7,
        type: PlaceType.meetUp.code,
        here: true,
        meetAt: inMin == null ? 0 : c.now + inMin * 60,
        name: name,
      );

  int events(CrewHarness c) =>
      c.h.events.where((e) => e.kind == ChatEventKind.meetUp).length;

  meetTest('alerts once, and plans a reminder 10 minutes before', (c, sink, _) {
    final ada = c.h.peerNamed('Ada');
    final p = meetUp(c, 7, 60, name: 'Main gate');
    final time = p.meetText(c.h.link.now())!;
    c.hear(ada, p);
    c.hear(ada, p, sentAt: p.at);
    expect(sink.shown.single.title, '#crew');
    expect(sink.shown.single.body, 'Ada set a meet-up: Main gate, $time');
    expect(c.room.messages.last.text, sink.shown.single.body);
    expect(events(c), 1);

    final (alert, at) = sink.planned.single;
    expect(at, p.meetTime!.subtract(const Duration(minutes: 10)));
    expect(alert.title, 'Meet-up in 10 minutes');
    expect(alert.body, '#crew: Main gate, $time');
    // Other changes don't plan it again.
    c.hearText(ada, 'hi');
    expect(sink.planned, hasLength(1));

    final gone = p.changed(here: false, by: ada.userId, now: c.now);
    c.hear(ada, gone, sentAt: gone.at);
    expect(sink.cancelled, contains(alert.id));
    expect(events(c), 1);
  });

  meetTest('your own: no alert, but a reminder', (c, sink, _) {
    final when = c.h.link.now().add(const Duration(hours: 2));
    c.h.service.markPlace(crew, here, PlaceType.meetUp, meetAt: when);
    c.fake.flushMicrotasks();
    expect(sink.shown, isEmpty);
    expect(sink.planned.single.$1.body, startsWith('#crew: see the map, '));
    final sent = c.lastSent().ext! as PlaceBody;
    expect(sent.meetTime!.difference(when).inSeconds, 0);
  });

  meetTest('soon, now and over', (c, sink, _) {
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, meetUp(c, 1, 5));
    expect([sink.shown.length, sink.planned.length], [1, 0]);
    c.hear(ada, meetUp(c, 2, null));
    expect([sink.shown.length, sink.planned.length], [2, 0]);
    expect(c.room.messages.last.text, 'Ada set a meet-up');
    c.hear(ada, meetUp(c, 3, -5));
    expect(events(c), 2, reason: 'it was 5 minutes ago');
    // Any other place is only a line in the chat.
    c.hear(
      ada,
      PlaceBody(
        id: 4,
        by: ada.userId,
        at: c.now,
        latE7: 0,
        lonE7: 0,
        type: PlaceType.water.code,
        here: true,
        meetAt: c.now + 3600,
      ),
    );
    expect([events(c), sink.planned.length], [2, 0]);
  });

  meetTest('a copy for someone who missed it still alerts in time', (
    c,
    sink,
    _,
  ) {
    final p = meetUp(c, 7, 60);
    c.fake.elapse(const Duration(minutes: 20));
    c.hear(c.h.peerNamed('Kofi'), p);
    // The crew chatted in those 20 minutes too.
    final alert = sink.shown.singleWhere((a) => a.body.contains('meet-up'));
    expect(alert.body, startsWith('Ada set a meet-up, '));
    expect(sink.planned, hasLength(1));
  });

  meetTest('muted, notifications off, hidden text', (c, sink, n) {
    final ada = c.h.peerNamed('Ada');
    c.h.store.setMuted(crew, Conversation.mutedForever);
    c.hear(ada, meetUp(c, 1, 60, name: 'Main gate'));
    expect([sink.shown.length, sink.planned.length], [0, 0]);
    // Muted only until before the reminder: it still comes.
    c.h.store.setMuted(crew, c.h.link.now().add(const Duration(minutes: 45)));
    expect(sink.planned, hasLength(1));
    c.h.store.setMuted(crew, null);
    expect(sink.planned, hasLength(1));
    n.hideText = true;
    expect(sink.planned.last.$1.body, '#crew');
    c.hear(ada, meetUp(c, 2, 90, name: 'Main gate'));
    expect(sink.shown.single.body, 'New meet-up from Ada');
    sink.cancelled.clear();
    n.enabled = false;
    expect(sink.cancelled, hasLength(2));
  });

  meetTest('a reminder that has shown is left alone', (c, sink, _) {
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, meetUp(c, 7, 60));
    c.fake.elapse(const Duration(minutes: 51));
    c.hearText(ada, 'on my way');
    expect(sink.cancelled, isEmpty);
    expect(sink.planned, hasLength(1));
    // Unless it's called off: then it is wrong, or still to come.
    c.h.service.removePlace(crew, 7);
    c.fake.flushMicrotasks();
    expect(sink.cancelled, [sink.planned.single.$1.id]);
  });

  meetTest('removed just before the app closed: cancelled at the next start', (
    c,
    _,
    n,
  ) {
    final p = meetUp(c, 7, 60);
    c.h.store.applyPlace(crew, p.changed(here: false, by: p.by, now: c.now));
    n.dispose();
    final sink = FakeSink();
    final next = MessageNotifier(
      store: c.h.store,
      service: c.h.service,
      sink: sink,
      now: c.h.link.now,
    )..start();
    c.fake.flushMicrotasks();
    expect(sink.cancelled, [MessageNotifier.reminderId(crew, 7)]);
    next.dispose();
  });

  test('what the time says', () {
    PlaceBody at(DateTime t) => PlaceBody(
      id: 1,
      by: 1,
      at: 1,
      latE7: 0,
      lonE7: 0,
      type: PlaceType.meetUp.code,
      here: true,
      meetAt: t.millisecondsSinceEpoch ~/ 1000,
    );
    final now = DateTime(2026, 12, 30, 23, 50);
    expect(at(DateTime(2026, 12, 30, 9, 5)).meetText(now), '09:05');
    expect(at(DateTime(2026, 12, 31, 0, 15)).meetText(now), 'tomorrow at 00:15');
    expect(at(DateTime(2026, 12, 29, 21)).meetText(now), 'yesterday at 21:00');
    expect(at(DateTime(2026, 12, 20, 21)).meetText(now), '2026-12-20 at 21:00');
  });
}
