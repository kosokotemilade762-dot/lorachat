// Marks on the map for a group (PROTOCOL.md §3.6.5, DECISIONS #122).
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
import 'package:lorachat/storage/secret_store.dart';

import 'chat_features_test.dart' show CrewHarness, crew, roomFrame;
import 'location_test.dart' show here;

PlaceBody place(
  int id, {
  required int by,
  required int at,
  bool there = true,
  int type = 1,
  String name = '',
}) => PlaceBody(
  id: id,
  by: by,
  at: at,
  latE7: here.latE7,
  lonE7: here.lonE7,
  type: type,
  here: there,
  name: name,
);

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

  void crewTest(String name, void Function(CrewHarness c) body) => test(
    name,
    () => fakeAsync((fake) {
      final c = CrewHarness(fake, world, me, crewKey, meshKey);
      body(c);
      c.h.service.dispose();
    }),
  );

  PlaceChange change(CrewHarness c, Future<PlaceChange> action) {
    PlaceChange? r;
    action.then((x) => r = x);
    c.fake.flushMicrotasks();
    return r!;
  }

  /// [p] removes [x], as their phone sends it.
  void remove(CrewHarness c, DemoPeer p, Place x) {
    final gone = x.changed(here: false, by: p.userId, now: c.now);
    c.hear(p, gone, sentAt: gone.at);
  }

  String lastLine(CrewHarness c) => c.room.messages.last.text;

  crewTest('A1: marking sends it twice; the group sees what, where, who', (c) {
    final r = change(
      c,
      c.h.service.markPlace(crew, here, PlaceType.bathroom, name: ' By B '),
    );
    expect(r, (error: null, sent: true));
    final sent = c.lastSent();
    final p = sent.ext! as PlaceBody;
    expect([p.kind, p.name, p.here], [PlaceType.bathroom, 'By B', true]);
    expect([p.by, p.at], [me.userId, sent.sentAt]);
    expect(p.point, here);
    expect(c.h.store.places.single.place.id, p.id);
    expect(c.h.store.places.single.groupName, '#crew');
    expect(lastLine(c), 'You marked By B on the map');
    final id = c.h.link.sent
        .lastWhere((s) => s.type == FrameType.roomMsg)
        .msgId;
    c.fake.elapse(const Duration(seconds: 25));
    expect(c.h.link.sent.where((s) => s.msgId == id), hasLength(2));

    final ada = c.h.peerNamed('Ada');
    final unread = c.room.unread; // Kofi and Mia chat meanwhile
    c.hear(ada, place(7, by: ada.userId, at: c.now, type: 2));
    expect(c.h.store.places, hasLength(2));
    expect(c.h.store.place(crew, 7)!.place.label, 'Water');
    expect(lastLine(c), 'Ada marked Water on the map');
    expect(c.room.unread, unread, reason: 'a quiet line, not a message');
  });

  crewTest('A1: not in #mesh, neither ours nor theirs', (c) {
    final r = change(
      c,
      c.h.service.markPlace(ChatService.meshRoomId, here, PlaceType.food),
    );
    expect(r.error, isNotNull);
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, place(7, by: ada.userId, at: c.now), mesh: true);
    expect(c.h.store.places, isEmpty);
    expect(c.h.service.placeGroups.map((g) => g.id), [crew]);
  });

  crewTest('A2: anyone removes it, anyone puts it back', (c) {
    final s = c.h.service;
    change(c, s.markPlace(crew, here, PlaceType.food));
    final mine = c.h.store.places.single.place;
    final ada = c.h.peerNamed('Ada');
    remove(c, ada, mine);
    expect(c.h.store.places, isEmpty);
    expect(c.h.store.removedPlaces.single.place.id, mine.id);
    expect(lastLine(c), 'Ada removed Food from the map');

    expect(change(c, s.restorePlace(crew, mine.id)).error, isNull);
    final back = c.lastSent().ext! as PlaceBody;
    expect([back.id, back.here, back.by], [mine.id, true, me.userId]);
    expect(back.point, mine.point);
    expect(back.at, greaterThan(mine.at + 1), reason: 'newer than the removal');
    expect(lastLine(c), 'You put Food back on the map');

    c.hear(ada, place(9, by: ada.userId, at: c.now));
    expect(change(c, s.removePlace(crew, 9)).error, isNull);
    expect((c.lastSent().ext! as PlaceBody).here, isFalse);
    expect(c.h.store.places.map((p) => p.place.id), [mine.id]);
  });

  crewTest('a late copy of the mark does not undo the removal', (c) {
    final ada = c.h.peerNamed('Ada');
    final kofi = c.h.peerNamed('Kofi');
    final mark = place(7, by: ada.userId, at: c.now - 60);
    c.hear(ada, mark, sentAt: mark.at);
    remove(c, kofi, mark);
    c.hear(ada, mark, sentAt: mark.at);
    expect(c.h.store.places, isEmpty);
    // And one we never saw at all leaves no line in the chat.
    final lines = c.room.messages.length;
    c.hear(kofi, place(8, by: kofi.userId, at: c.now, there: false));
    expect(c.room.messages, hasLength(lines));
  });

  test('A3: every order of changes ends the same', () {
    final versions = [
      place(1, by: 5, at: 100),
      place(1, by: 6, at: 101, there: false),
      place(1, by: 7, at: 101),
      place(1, by: 5, at: 101, there: false),
      place(2, by: 5, at: 90),
    ];
    final random = Random(4);
    for (var i = 0; i < 50; i++) {
      final store = ChatStore(me: const LocalUser(userId: 1, nickname: 'Me'))
        ..ensureRoom(crew, '#crew', 1);
      for (final v in versions.toList()..shuffle(random)) {
        store.applyPlace(crew, v);
      }
      expect(store.places.map((p) => p.place.toString()), [
        versions[2].toString(),
        versions[4].toString(),
      ]);
    }
  });

  crewTest('a date far ahead is ignored: it would win for years', (c) {
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, place(7, by: ada.userId, at: c.now + 301));
    expect(c.h.store.places, isEmpty);
    c.hear(ada, place(7, by: ada.userId, at: c.now + 299));
    expect(c.h.store.places, hasLength(1));
    // Removing it still wins, although our clock is behind.
    change(c, c.h.service.removePlace(crew, 7));
    expect(c.h.store.places, isEmpty);
  });

  crewTest("someone you blocked: their places don't show", (c) {
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, place(7, by: ada.userId, at: c.now));
    c.h.store.setBlocked(ada.userId, true);
    expect(c.h.store.places, isEmpty);
    c.hear(ada, place(8, by: ada.userId, at: c.now));
    c.h.store.setBlocked(ada.userId, false);
    expect(c.h.store.places.map((p) => p.place.id), [7]);
  });

  crewTest('A6: with no board it is on your own map', (c) {
    c.h.link.disconnect();
    c.fake.elapse(const Duration(seconds: 1));
    final r = change(c, c.h.service.markPlace(crew, here, PlaceType.exit));
    expect(r, (error: null, sent: false));
    expect(c.h.store.places, hasLength(1));
  });

  crewTest('an old question gets no answer, a new one does', (c) {
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, place(7, by: ada.userId, at: c.now));
    int answers() => c.h.link.sent
        .where((s) => s.type == FrameType.roomMsg)
        .length;
    final before = answers();
    c.hear(ada, const PlacesReqBody([]), sentAt: c.now - 301);
    c.fake.elapse(const Duration(seconds: 20));
    expect(answers(), before);
    c.hear(ada, const PlacesReqBody([]));
    c.fake.elapse(const Duration(seconds: 20));
    expect(answers(), before + 1);
    expect((c.lastSent().ext! as PlaceBody).by, ada.userId);
  });

  crewTest('A6: marked while the board is gone: goes out as it was', (c) {
    c.h.link.disconnect();
    c.fake.elapse(const Duration(seconds: 1));
    change(c, c.h.service.markPlace(crew, here, PlaceType.exit));
    final p = c.h.store.places.single.place;
    c.fake.elapse(const Duration(minutes: 1));
    c.h.link.sent.clear();
    c.h.connect(c.fake);
    final sent = c.lastSent();
    expect(sent.ext!.toString(), p.toString());
    expect(sent.sentAt, p.at, reason: 'so the group sees it as news');
  });

  crewTest('A6: a board that does not take it: saved, and it says so', (c) {
    c.h.link.failWrites = true;
    final r = change(c, c.h.service.markPlace(crew, here, PlaceType.exit));
    expect(r, (error: null, sent: false));
    expect(c.h.store.places, hasLength(1));
  });

  crewTest('A5: a refused answer is tried again, and gives up in the end', (c) {
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, place(7, by: ada.userId, at: c.now));
    c.hear(ada, place(8, by: ada.userId, at: c.now));
    int answers() => c.h.link.sent
        .where((s) => s.type == FrameType.roomMsg)
        .length;
    final before = answers();
    c.hear(ada, const PlacesReqBody([]));
    c.h.link.failWrites = true;
    c.fake.elapse(const Duration(seconds: 15));
    c.h.link.failWrites = false;
    c.fake.elapse(const Duration(seconds: 25));
    expect(answers(), before + 2, reason: 'both, once each');

    c.hear(ada, const PlacesReqBody([]));
    c.h.link.failWrites = true;
    c.fake.elapse(const Duration(minutes: 1));
    c.h.link.failWrites = false;
    c.fake.elapse(const Duration(minutes: 1));
    expect(answers(), before + 2);
  });

  crewTest('A5: what the board kept does not stop an answer', (c) {
    final ada = c.h.peerNamed('Ada');
    final p = place(7, by: ada.userId, at: c.now);
    c.hear(ada, p);
    int answers() => c.h.link.sent
        .where((s) => s.type == FrameType.roomMsg)
        .length;
    final before = answers();
    c.hear(ada, const PlacesReqBody([]));
    roomFrame(
      crewKey,
      ada,
      InnerPlaintext.extended(sender: ada.userId, sentAt: p.at, ext: p)
          .encode(),
    ).then((f) => c.h.link.storedFrame(f, 300));
    c.fake.elapse(const Duration(seconds: 20));
    expect(answers(), before + 1);
  });

  crewTest('A6: a refused change goes out by itself later', (c) {
    c.h.link.failWrites = true;
    change(c, c.h.service.markPlace(crew, here, PlaceType.exit));
    c.fake.elapse(const Duration(seconds: 10));
    c.h.link
      ..failWrites = false
      ..sent.clear();
    c.fake.elapse(const Duration(seconds: 40));
    expect((c.lastSent().ext! as PlaceBody).kind, PlaceType.exit);
  });

  crewTest('full, partly with places you do not see', (c) {
    final ada = c.h.peerNamed('Ada');
    for (var i = 1; i <= maxPlaces; i++) {
      c.hear(ada, place(i, by: ada.userId, at: c.now));
    }
    c.h.store.setBlocked(ada.userId, true);
    expect(
      change(c, c.h.service.markPlace(crew, here, PlaceType.food)).error,
      '#crew already has 30 places, some from people you blocked. '
      'Remove one first.',
    );
  });

  crewTest('A9: 30 places at most, and names of 24 bytes', (c) {
    final s = c.h.service;
    for (var i = 0; i < maxPlaces; i++) {
      expect(change(c, s.markPlace(crew, here, PlaceType.other)).error, isNull);
    }
    expect(
      change(c, s.markPlace(crew, here, PlaceType.other)).error,
      '#crew already has 30 places. Remove one first.',
    );
    final one = c.h.store.places.first.place.id;
    change(c, s.removePlace(crew, one));
    expect(
      change(c, s.markPlace(crew, here, PlaceType.other, name: 'n' * 25)).error,
      'That name is too long',
    );
    change(c, s.markPlace(crew, here, PlaceType.other));
    expect(change(c, s.restorePlace(crew, one)).error, contains('30 places'));

    // Two people adding at once can go over it: the oldest goes everywhere.
    final ada = c.h.peerNamed('Ada');
    c.hear(ada, place(7, by: ada.userId, at: c.now + 1));
    expect(c.h.store.places, hasLength(maxPlaces));
    expect(c.h.store.place(crew, 7), isNotNull);
    c.hear(ada, place(8, by: ada.userId, at: 5), sentAt: 5);
    expect(c.h.store.place(crew, 8), isNull);
  });

  test('A4: saved with the group', () {
    final c = Conversation.room(id: crew, title: '#crew', roomTag: 1);
    final all = [
      place(1, by: 5, at: 100, name: 'Tent ⛺'),
      place(2, by: 6, at: 101, there: false, type: 200),
      PlaceBody(
        id: 3,
        by: 5,
        at: 102,
        latE7: -1,
        lonE7: -2,
        type: PlaceType.meetUp.code,
        here: true,
        meetAt: 1767003600,
      ),
    ];
    for (final p in all) {
      c.places[p.id] = p;
    }
    final d = Conversation.room(id: crew, title: '#crew', roomTag: 1)
      ..applyExtra(c.encodeExtra());
    expect(
      d.places.values.map((p) => p.toString()),
      all.map((p) => p.toString()),
    );
    expect(d.places[3]!.meetTime!.millisecondsSinceEpoch, 1767003600000);
  });
}
