// Phones pass messages on to each other (PROTOCOL.md §7.6, DECISIONS #107).
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_mesh_link.dart';
import 'package:lorachat/link/phone_transport.dart';
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../chat/location_test.dart' show FakePositions, fixAt, here;
import '../support/group.dart';
import 'phone_mesh_link_test.dart' show App, FakeAir, FakePhone;

const _board = DiscoveredBoard(id: 'b', name: 'LoRaChat-1A2B', rssi: -50);
const _far = 0x7777;
const _settle = Duration(seconds: 30);

/// A phone we play by hand: it says HELLO and shows what it is sent.
class HandPhone {
  HandPhone(this.air, String name, this.userId) : radio = FakePhone(air, name) {
    radio.events.listen((e) {
      if (e is PhoneOpened) {
        link = e.linkId;
        say(PhoneHello(userId));
      }
      if (e is! PhoneData) return;
      final whole = _join.add(e.chunk);
      final m = whole == null ? null : PhoneMessage.decode(whole);
      if (m is! PhoneFrame) return;
      final f = Frame.decode(m.raw);
      if (f.src == _far) got.add(f); // not what the hub says itself
    });
  }
  final FakeAir air;
  final FakePhone radio;
  final int userId;
  final got = <Frame>[];
  final _join = PhoneJoiner();
  final _split = PhoneSplitter();
  String link = '';

  void say(PhoneMessage m) {
    for (final c in _split.split(m.encode(), 182)) {
      unawaited(radio.write(link, c));
    }
  }

  void frame({
    int msgId = 1,
    int ttl = maxTtl,
    int type = FrameType.roomMsg,
    int dst = broadcastId,
    int flags = 0,
    int? toUser,
    int src = _far,
  }) => say(
    PhoneFrame(
      Frame(
        type: type,
        flags: flags,
        ttl: ttl,
        src: src,
        dst: dst,
        msgId: msgId,
        payload: toUser == null
            ? Uint8List.fromList([1, 2, 3])
            : DmPayload(
                toUser: toUser,
                nonce: Uint8List(nonceLength),
                ciphertext: Uint8List(20),
              ).encode(),
      ).encode(),
    ),
  );
}

void main() {
  late DemoWorld world;
  late List<Identity> ids;
  const names = ['Ada', 'Ben', 'Cleo', 'Dan', 'Eve'];

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < names.length; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(40 + i)),
    ];
    await groupKey();
  });

  /// People in Bluetooth mode, each in range of only those in [links].
  List<App> layout(FakeAsync fake, int n, Set<(int, int)> links) {
    final air = FakeAir();
    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        if (!links.contains((i, j))) air.tooFar.add({names[i], names[j]});
      }
    }
    final all = [
      for (var i = 0; i < n; i++) App(fake, air, names[i], ids[i], world),
    ];
    for (final a in all) {
      joinGroup(fake, a.chat);
      a.link.setUsePhones(true);
    }
    fake.elapse(_settle);
    return all;
  }

  List<App> line(FakeAsync fake, int n) =>
      layout(fake, n, {for (var i = 0; i < n - 1; i++) (i, i + 1)});

  List<String> texts(App a, [String chat = testGroup]) =>
      a.store.conversation(chat)?.messages.map((m) => m.text).toList() ??
      const [];

  test('A and C out of range, B between: DMs and #mesh arrive via B', () {
    fakeAsync((fake) {
      final [a, b, c] = line(fake, 3);
      expect([a, b, c].map((x) => x.phones.nearby), [1, 2, 1]);
      expect(a.phones.reaches(c.userId), isTrue);
      for (var i = 0; i < 20; i++) {
        a.chat.sendText(a.dm(c), 'a$i');
        c.chat.sendText(c.dm(a), 'c$i');
        fake.elapse(const Duration(seconds: 2));
      }
      a.chat.sendText(testGroup, 'hello all');
      fake.elapse(const Duration(minutes: 2));
      for (final (me, other, mine, theirs) in [
        (a, c, 'a', 'c'),
        (c, a, 'c', 'a'),
      ]) {
        final chat = me.withApp(other);
        expect(
          chat.where((m) => m.outgoing).map((m) => m.status),
          everyElement(DeliveryStatus.delivered),
          reason: mine,
        );
        expect(chat.where((m) => !m.outgoing).map((m) => m.text), [
          for (var i = 0; i < 20; i++) '$theirs$i',
        ]);
      }
      expect(texts(b), ['hello all']);
      expect(texts(c), ['hello all']);
      // B carried the DMs but has no part in them.
      expect(b.withApp(a), isEmpty);
      expect(b.withApp(c), isEmpty);
    });
  });

  test('signal strength is only shown for the phone itself', () {
    fakeAsync((fake) {
      final [a, _, c] = line(fake, 3);
      a.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 5));
      expect(c.store.conversation(testGroup)!.messages.single.rssi, isNull);
      expect(c.store.peer(a.userId)!.rssi, isNull);
    });
  });

  test('four hops: the two ends find each other', () {
    fakeAsync((fake) {
      final [a, _, _, _, e] = line(fake, 5);
      a.chat.sendText(a.dm(e), 'far');
      fake.elapse(const Duration(seconds: 20));
      expect(e.withApp(a).single.text, 'far');
      expect(a.withApp(e).single.status, DeliveryStatus.delivered);
    });
  });

  test('a ring: another phone relaying first leaves nobody out', () {
    fakeAsync((fake) {
      // A-B, A-D, B-D, B-C: D and B both hear A; only B can reach C.
      final [a, b, c, d] = layout(fake, 4, {(0, 1), (0, 3), (1, 3), (1, 2)});
      for (var i = 0; i < 20; i++) {
        a.chat.sendText(testGroup, 'm$i');
        fake.elapse(const Duration(seconds: 1));
      }
      fake.elapse(const Duration(seconds: 5));
      final all = [for (var i = 0; i < 20; i++) 'm$i'];
      expect([texts(b), texts(c), texts(d)], everyElement(all));
    });
  });

  test('from phones only sealed envelopes go on to LoRa, if you help', () {
    fakeAsync((fake) {
      final [a, b, c] = line(fake, 3);
      b.link.real.connect(_board);
      fake.elapse(_settle);
      expect(b.link.usingPhones, isFalse);
      final before = b.board.writes.whereType<BleSend>().length;
      a.chat.sendText(testGroup, 'hi');
      a.chat.sendText(a.dm(c), 'you');
      fake.elapse(const Duration(seconds: 10));
      expect(texts(c), ['hi'], reason: 'B still helps with a working board');
      expect(a.withApp(c).single.status, DeliveryStatus.delivered);
      List<BleSend> sent(int from) => b.board.writes
          .whereType<BleSend>()
          .skip(from)
          .where((m) => m.type != FrameType.announce)
          .toList();
      expect(sent(before), isNotEmpty);
      expect(sent(before).map((m) => m.type).toSet(), {FrameType.bridged});

      b.link.bridge!.enabled = false;
      final off = b.board.writes.whereType<BleSend>().length;
      a.chat.sendText(testGroup, 'again');
      fake.elapse(const Duration(seconds: 10));
      expect(texts(c), ['hi', 'again']);
      expect(sent(off), isEmpty);
    });
  });

  test('a location shared with C moves on C and shows nothing on B', () {
    fakeAsync((fake) {
      final [a, b, c] = line(fake, 3);
      final gps = FakePositions();
      final loc = LocationService(
        service: a.chat,
        store: a.store,
        positions: gps,
        headings: NoHeadingSource(),
        now: a.link.now,
      )..start();
      fake.flushMicrotasks();
      gps.emit(fixAt(here));
      loc.startLive(a.dm(c));
      fake.elapse(const Duration(seconds: 30));
      final seen = c.store.locationOf(a.userId)!.location;
      expect(
        c.link.now().difference(seen.updatedAt),
        lessThan(const Duration(seconds: 15)),
      );
      expect(b.store.peopleLocations, isEmpty);
      loc.startSos();
      fake.elapse(const Duration(seconds: 5));
      expect(c.store.activeSos, hasLength(1));
      loc.cancelSos();
      fake.elapse(const Duration(seconds: 20));
      expect(c.store.activeSos, isEmpty);
      loc.dispose();
    });
  });

  test('out of reach once the phone between leaves', () {
    fakeAsync((fake) {
      final [a, b, c] = line(fake, 3);
      b.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      expect(a.phones.reaches(c.userId), isFalse);
      a.chat.sendText(a.dm(c), 'later');
      b.radio.inRange = true;
      fake.elapse(const Duration(minutes: 1));
      expect(a.phones.reaches(c.userId), isTrue);
      a.chat.sendText(a.dm(c), 'now');
      fake.elapse(const Duration(seconds: 10));
      expect(a.withApp(c).last.status, DeliveryStatus.delivered);
    });
  });

  test('two ways to someone: losing one keeps them in reach', () {
    fakeAsync((fake) {
      final [a, b, c, _] = layout(fake, 4, {(0, 1), (0, 3), (1, 2), (2, 3)});
      c.chat.sendText(testGroup, 'hi');
      fake.elapse(const Duration(seconds: 2));
      b.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      expect(a.phones.reaches(c.userId), isTrue);
    });
  });

  group('one phone in the middle', () {
    /// Hand-played phones around a [PhoneMeshLink].
    (PhoneMeshLink, List<HandPhone>, List<BleRecv>) hub(FakeAsync fake, int n) {
      final air = FakeAir();
      for (var i = 0; i < n; i++) {
        for (var j = i + 1; j < n; j++) {
          air.tooFar.add({'h$i', 'h$j'});
        }
      }
      final app = App(fake, air, 'Hub', ids[0], world);
      final hands = [
        for (var i = 0; i < n; i++) HandPhone(air, 'h$i', 0x10000 * (i + 5)),
      ];
      final heard = <BleRecv>[];
      app.phones.messages.listen((m) {
        if (m is BleRecv) heard.add(m);
      });
      for (final h in hands) {
        h.radio.start();
      }
      app.link.setUsePhones(true);
      fake.elapse(const Duration(seconds: 5));
      expect(app.phones.nearby, n);
      for (final h in hands) {
        h.radio.stop();
        h.radio.start();
        h.got.clear();
      }
      fake.elapse(const Duration(seconds: 12));
      expect(app.phones.nearby, n);
      for (final h in hands) {
        h.got.clear();
      }
      heard.clear();
      return (app.phones, hands, heard);
    }

    const soon = Duration(seconds: 2);

    test('one TTL less, all else the same, not back to where it came from', () {
      fakeAsync((fake) {
        final (_, [x, y, z], heard) = hub(fake, 3);
        x.frame(ttl: 5, flags: 3);
        fake.elapse(soon);
        expect(x.got, isEmpty);
        for (final h in [y, z]) {
          final f = h.got.single;
          expect([f.ttl, f.flags, f.src, f.msgId], [4, 3, _far, 1]);
          expect(f.payload, [1, 2, 3]);
        }
        expect(heard, hasLength(1));
      });
    });

    test('only what reached another phone counts as passed on', () {
      fakeAsync((fake) {
        final (phones, [x, y], _) = hub(fake, 2);
        final on = <int>[];
        phones.onPassedOn = (f) => on.add(f.msgId);
        final radio = phones.transport as FakePhone;
        x.frame();
        fake.elapse(soon);
        expect(on, [1]);
        radio.failWrites = true;
        x.frame(msgId: 2);
        fake.elapse(soon);
        radio.failWrites = false;
        x
          ..frame(msgId: 3, ttl: 0)
          ..frame(msgId: 4);
        y.frame(msgId: 4); // both have it
        fake.elapse(soon);
        expect(on, [1]);
      });
    });

    test('TTL 0 stays here; pictures go on like the rest', () {
      fakeAsync((fake) {
        final (_, [x, y], _) = hub(fake, 2);
        x
          ..frame(ttl: 0)
          ..frame(msgId: 2, type: FrameType.imgOffer)
          ..frame(msgId: 3, type: FrameType.imgChunk)
          ..frame(msgId: 4, type: FrameType.imgReq);
        fake.elapse(soon);
        expect(y.got.map((f) => f.msgId).toSet(), {2, 3, 4});
      });
    });

    test('a copy from another phone cancels sending it there', () {
      fakeAsync((fake) {
        final (_, [x, y, z], heard) = hub(fake, 3);
        x.frame(ttl: 5);
        y.frame(ttl: 4);
        fake.elapse(soon);
        expect([x.got.length, y.got.length, z.got.length], [0, 0, 1]);
        expect(heard, hasLength(1), reason: 'shown once');
        x.frame(ttl: 5); // much later
        fake.elapse(soon);
        expect(z.got, hasLength(1));
      });
    });

    test('for one linked phone: only there; for me: nowhere', () {
      fakeAsync((fake) {
        final (mesh, [x, y, z], heard) = hub(fake, 3);
        x.frame(dst: phoneIdOf(z.userId));
        fake.elapse(soon);
        expect([y.got.length, z.got.length], [0, 1]);
        expect(heard, isEmpty);
        x.frame(msgId: 2, dst: mesh.phoneId);
        fake.elapse(soon);
        expect([y.got.length, z.got.length], [0, 1]);
        expect(heard, hasLength(1));
      });
    });

    test('two people with one phone id: the user id decides', () {
      fakeAsync((fake) {
        final (mesh, [x, y, z], _) = hub(fake, 3);
        void dm(int msgId, int user) => x.frame(
          msgId: msgId,
          type: FrameType.dm,
          dst: phoneIdOf(user),
          toUser: user,
        );
        dm(1, mesh.userId ^ 1); // somebody further away, not the hub
        fake.elapse(soon);
        expect([y.got.length, z.got.length], [1, 1]);
        dm(2, y.userId + 1); // not y either
        fake.elapse(soon);
        expect([y.got.length, z.got.length], [2, 2]);
        dm(3, y.userId);
        fake.elapse(soon);
        expect([y.got.length, z.got.length], [3, 2]);
      });
    });

    test('someone further away with the phone id of a linked one', () {
      fakeAsync((fake) {
        final (mesh, [x, _], _) = hub(fake, 2);
        final twin = x.userId + 1;
        x.frame(src: phoneIdOf(twin));
        fake.elapse(soon);
        expect(mesh.reaches(twin), isFalse, reason: 'x itself');
        x.frame(src: phoneIdOf(twin), msgId: 2, ttl: maxTtl - 1);
        fake.elapse(soon);
        expect(mesh.reaches(twin), isTrue);
      });
    });

    test('a copy that comes while the link is busy still cancels', () {
      fakeAsync((fake) {
        final (_, [x, y], _) = hub(fake, 2);
        final radio = x.air.phones.firstWhere((p) => p.name == 'Hub');
        radio.stuck = Completer();
        x.frame();
        fake.elapse(const Duration(seconds: 1));
        x.frame(msgId: 2);
        fake.elapse(const Duration(seconds: 1));
        y.frame(msgId: 2, ttl: 5);
        fake.elapse(const Duration(seconds: 1));
        radio.stuck!.complete();
        radio.stuck = null;
        fake.elapse(soon);
        expect(y.got.map((f) => f.msgId), [1]);
      });
    });

    test('one phone cannot flood the others', () {
      fakeAsync((fake) {
        final (_, [x, y], _) = hub(fake, 2);
        for (var i = 0; i < 200; i++) {
          x.frame(msgId: 10 + i);
          fake.elapse(const Duration(milliseconds: 20));
        }
        fake.elapse(soon);
        expect(
          y.got.length,
          inInclusiveRange(
            PhoneMeshLink.relayBurst,
            PhoneMeshLink.relayBurst + 4 * PhoneMeshLink.relaysPerSecond + 1,
          ),
        );
        fake.elapse(const Duration(seconds: 10));
        y.got.clear();
        x.frame(msgId: 9);
        fake.elapse(soon);
        expect(y.got, hasLength(1), reason: 'back to normal');
      });
    });
  });
}
