// Private SOS to a group, SOS types, and who has seen it (DECISIONS #92).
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
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import 'chat_features_test.dart' show CrewHarness, crew;
import 'location_test.dart' show FakePositions, fixAt, here;
import 'replies_reactions_test.dart' show openLastSend;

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

  void crewTest(
    String name,
    void Function(CrewHarness c, LocationService loc) body,
  ) => test(
    name,
    () => fakeAsync((fake) {
      final c = CrewHarness(fake, world, me, crewKey, meshKey);
      final positions = FakePositions();
      final loc = LocationService(
        service: c.h.service,
        store: c.h.store,
        positions: positions,
        headings: NoHeadingSource(),
        now: c.h.link.now,
      );
      loc.start();
      fake.flushMicrotasks();
      positions.emit(fixAt(here));
      fake.flushMicrotasks();
      body(c, loc);
      loc.dispose();
      c.h.service.dispose();
    }),
  );

  int sosFrames(CrewHarness c) => c.h.link.sent
      .where((s) => s.type == FrameType.roomMsg && s.ttl == ChatService.sosTtl)
      .length;

  test('the type tag round-trips and older apps see plain text', () {
    for (final t in SosType.values) {
      expect(SosType.parse(SosType.tag(t, 'ankle')), (t, 'ankle'));
      expect(SosType.parse(SosType.tag(t, '')), (t, ''));
      if (t != SosType.none) {
        expect('[${t.label}] '.length, lessThanOrEqualTo(SosType.maxTagBytes));
      }
    }
    expect(SosType.tag(SosType.medical, 'ankle'), '[Medical] ankle');
    expect(SosType.parse('[Party] here'), (SosType.none, '[Party] here'));
  });

  crewTest('a public SOS goes out first, its type follows', (c, loc) {
    loc.startSos();
    c.fake.elapse(const Duration(seconds: 1));
    final before = sosFrames(c);
    expect(before, 1);
    loc.setSosType(SosType.medical);
    c.fake.elapse(const Duration(seconds: 1));
    expect(sosFrames(c), 2);
    InnerPlaintext? sent;
    openLastSend(c.h, FrameType.roomMsg, meshKey).then((i) => sent = i);
    c.fake.flushMicrotasks();
    expect(sent!.sos!.active, isTrue);
    expect(sent!.text, '[Medical]');
  });

  crewTest('private SOS: only the room, repeats, seen list, cancel', (c, loc) {
    loc.startSos(groupId: crew);
    c.fake.elapse(const Duration(seconds: 1));
    var body = c.lastSent().ext! as GroupSosBody;
    final id = body.sosId;
    expect([body.sos.active, body.sos.latE7], [true, here.latE7]);
    expect(
      c.h.store
          .conversation(ChatService.meshRoomId)!
          .messages
          .where((m) => m.location?.kind == LocationKind.sos),
      isEmpty,
    );
    loc
      ..setSosType(SosType.lost, groupId: crew)
      ..setSosNote('gate C', groupId: crew);
    c.fake.elapse(const Duration(minutes: 2));
    body = c.lastSent().ext! as GroupSosBody;
    expect([body.sosId, body.type, body.note], [id, 2, 'gate C']);

    // Both demo members tapped "I see it".
    final mine = c.room.messages.singleWhere((m) => m.location != null);
    expect(mine.location!.seenBy, hasLength(2));
    c.hear(c.h.peerNamed('Mia'), SosSeenBody(toUser: 12345, sosId: id));
    expect(mine.location!.seenBy, hasLength(2), reason: 'for someone else');

    // A public one can run next to it; another group can't.
    loc.startSos();
    c.fake.elapse(const Duration(seconds: 1));
    expect([loc.sos, loc.groupSos], everyElement(isNotNull));
    String? error;
    loc.startSos(groupId: 'room:#other').then((e) => error = e);
    c.fake.flushMicrotasks();
    expect(error, contains('still on'));

    loc.cancelSos(groupId: crew);
    c.fake.elapse(const Duration(seconds: 1));
    expect(loc.sos, isNotNull, reason: 'the public one stays on');
    body = c.lastSent().ext! as GroupSosBody;
    expect([body.sosId, body.sos.active], [id, false]);
    expect(mine.location!.ended, isTrue);
  });

  crewTest('no board: nobody was alerted, sent as soon as it connects', (
    c,
    loc,
  ) {
    c.h.link.disconnect();
    c.fake.elapse(const Duration(seconds: 1));
    loc.startSos(groupId: crew);
    c.fake.elapse(const Duration(seconds: 1));
    expect([loc.groupSos!.sent, loc.groupSos!.lastError], [0, isNotNull]);
    c.h.connect(c.fake);
    expect([loc.groupSos!.sent, loc.groupSos!.lastError], [1, isNull]);

    // Safe while the board is away: the all-clear waits for it.
    c.h.link.disconnect();
    c.fake.elapse(const Duration(seconds: 1));
    loc.cancelSos(groupId: crew);
    c.fake.elapse(const Duration(minutes: 1));
    final before = sosFrames(c);
    c.h.connect(c.fake);
    c.fake.elapse(const Duration(minutes: 1));
    expect(sosFrames(c), before + 2);
    expect((c.lastSent().ext! as GroupSosBody).sos.active, isFalse);
  });

  crewTest('incoming: alarms once, follows them, "I see it" is sent twice', (
    c,
    loc,
  ) {
    final mia = c.h.peerNamed('Mia');
    c.h.store
      ..setMuted(crew, Conversation.mutedForever)
      ..setBlocked(mia.userId, true); // still gets through
    GroupSosBody sos({bool active = true, int id = 9}) => GroupSosBody(
      sosId: id,
      sos: SosBody(
        latE7: here.latE7,
        lonE7: here.lonE7,
        accuracy: 5,
        active: active,
      ),
      type: SosType.unsafe.index,
      note: 'help',
    );
    c.hear(mia, sos());
    c.hear(mia, sos());
    final p = c.h.store.unacknowledgedSos.single;
    expect([p.location.sosType, p.location.plainNote], [SosType.unsafe, 'help']);
    expect(c.h.events.where((e) => e.kind == ChatEventKind.sos), hasLength(1));

    c.h.link.sent.clear();
    c.h.store.acknowledgeSos(p.message.msgId);
    expect(c.h.store.unacknowledgedSos, isEmpty);
    c.fake.elapse(const Duration(seconds: 9));
    final seen = c.lastSent().ext! as SosSeenBody;
    expect([seen.toUser, seen.sosId], [mia.userId, 9]);
    c.fake.elapse(const Duration(seconds: 30));
    expect(
      c.h.link.sent.where((s) => s.type == FrameType.roomMsg),
      hasLength(2),
    );

    c.hear(mia, sos(active: false));
    expect(c.h.store.activeSos, isEmpty);
    c.hear(mia, sos()); // a late copy
    expect(c.h.store.activeSos, isEmpty);
    c.hear(mia, sos(id: 10)); // a new one
    expect(c.h.store.unacknowledgedSos, hasLength(1));
  });

  crewTest('a private SOS in #mesh is ignored', (c, loc) {
    c.hear(
      c.h.peerNamed('Mia'),
      const GroupSosBody(sosId: 1, sos: SosBody()),
      mesh: true,
    );
    expect(c.h.store.activeSos, isEmpty);
  });
}
