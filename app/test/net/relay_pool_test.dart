import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/net/nostr_event.dart';
import 'package:lorachat/net/relay_pool.dart';

import '../support/fake_relays.dart';

final _rng = Random(5);
Uint8List _bytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _rng.nextInt(256)));

void main() {
  final box = Uint8List.fromList(List.filled(32, 7));
  final boxHex = '07' * 32;

  NostrEvent note(DateTime at) => NostrEvent.make(
    box: box,
    content: base64Encode(_bytes(233)),
    at: at.millisecondsSinceEpoch ~/ 1000,
    keepS: 3600,
    secret: _bytes(32)..[0] = 1,
    aux: _bytes(32),
  );

  ({RelayPool pool, List<NostrEvent> got}) phone(
    FakeAsync fake,
    FakeRelays net,
    String name,
  ) {
    final got = <NostrEvent>[];
    final pool = RelayPool(
      open: net.forPhone(name),
      onEvent: got.add,
      onChanged: () {},
      now: fake.getClock(DateTime(2027)).now,
      random: Random(1),
    );
    return (pool: pool, got: got);
  }

  test('three relays at once; a note arrives once, also later', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      final a = phone(fake, net, 'a'), b = phone(fake, net, 'b');
      a.pool.start();
      b.pool.start();
      b.pool.listen('x', [boxHex], DateTime(2026, 12, 31));
      fake.elapse(const Duration(seconds: 1));
      expect(a.pool.connected, RelayPool.atOnce);

      bool? ok;
      a.pool.publish(note(DateTime(2027))).then((v) => ok = v);
      fake.elapse(const Duration(seconds: 1));
      expect(ok, isTrue);
      expect(b.got, hasLength(1));
      expect(net.notes, hasLength(1));

      // Somebody who comes later gets it from the relay.
      final c = phone(fake, net, 'c');
      c.pool
        ..start()
        ..listen('x', [boxHex], DateTime(2026, 12, 31));
      fake.elapse(const Duration(seconds: 1));
      expect(c.got.single.content, b.got.single.content);
      for (final p in [a, b, c]) {
        p.pool.dispose();
      }
      fake.elapse(const Duration(minutes: 5));
      expect(fake.pendingTimers, isEmpty);
    });
  });

  test('a dead relay is replaced by the next of the list', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      net.all['wss://nos.lol']!.down = true;
      final a = phone(fake, net, 'a')..pool.start();
      fake.elapse(const Duration(seconds: 2));
      expect(a.pool.connected, 3);
      expect(net.all['wss://nostr.mom']!.sockets, hasLength(1));
      net.all['wss://relay.primal.net']!.down = true;
      fake.elapse(const Duration(seconds: 2));
      expect(a.pool.connected, 3);
      expect(net.all['wss://offchain.pub']!.sockets, hasLength(1));
      // Two phones with other relays still have one in common.
      net.all['wss://nos.lol']!.down = false;
      net.all['wss://relay.primal.net']!.down = false;
      final b = phone(fake, net, 'b')
        ..pool.start()
        ..pool.listen('x', [boxHex], DateTime(2026, 12, 31));
      fake.elapse(const Duration(seconds: 1));
      a.pool.publish(note(DateTime(2027)));
      fake.elapse(const Duration(seconds: 1));
      expect(b.got, hasLength(1));
      a.pool.dispose();
      b.pool.dispose();
    });
  });

  test('relays that refuse make room for others, and nothing is lost', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      for (final url in RelayPool.defaultRelays.take(3)) {
        net.all[url]!.refuses = true;
      }
      final a = phone(fake, net, 'a')..pool.start();
      fake.elapse(const Duration(seconds: 1));
      bool? ok;
      a.pool.publish(note(DateTime(2027))).then((v) => ok = v);
      fake.elapse(const Duration(seconds: 3));
      expect(ok, isTrue);
      expect(net.all['wss://nostr.mom']!.events, hasLength(1));
      a.pool.dispose();
    });
  });

  test('the same note twice at once: both get the answer', () {
    fakeAsync((fake) {
      final a = phone(fake, FakeRelays(), 'a')..pool.start();
      fake.elapse(const Duration(seconds: 1));
      final n = note(DateTime(2027));
      final got = <bool>[];
      a.pool.publish(n).then(got.add);
      a.pool.publish(n).then(got.add);
      fake.elapse(const Duration(seconds: 1));
      expect(got, [true, true]);
      a.pool.dispose();
    });
  });

  test('the same note twice, and no answer: both hear no', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      final a = phone(fake, net, 'a')..pool.start();
      fake.elapse(const Duration(seconds: 1));
      for (final r in net.all.values) {
        r.silent = true;
      }
      final n = note(DateTime(2027));
      final got = <bool>[];
      a.pool.publish(n).then(got.add);
      a.pool.publish(n).then(got.add);
      fake.elapse(const Duration(minutes: 2));
      expect(got, [false, false]);
      a.pool.dispose();
    });
  });

  test('a note under a wrong mailbox does not hide the real one', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      final a = phone(fake, net, 'a')
        ..pool.start()
        ..pool.listen('x', [boxHex], DateTime(2026, 12, 31));
      fake.elapse(const Duration(seconds: 1));
      final real = note(DateTime(2027));
      net.all['wss://nos.lol']!.sockets.single.flood({
        ...real.json,
        'tags': [
          ['t', 'ab' * 32],
        ],
      });
      fake.elapse(const Duration(seconds: 1));
      final b = phone(fake, net, 'b')..pool.start();
      fake.elapse(const Duration(seconds: 1));
      b.pool.publish(real);
      fake.elapse(const Duration(seconds: 1));
      expect(a.got.map((e) => e.box), ['ab' * 32, boxHex]);
      a.pool.dispose();
      b.pool.dispose();
    });
  });

  /// One relay and nobody to take its place, asked for a day's notes.
  ({RelayPool pool, FakeRelay relay, int Function() since}) lonely(
    FakeAsync fake,
  ) {
    final net = FakeRelays();
    for (final url in RelayPool.defaultRelays.skip(1)) {
      net.all[url]!.down = true;
    }
    final relay = net.all['wss://nos.lol']!;
    final a = phone(fake, net, 'a')
      ..pool.start()
      ..pool.listen('x', [boxHex], DateTime(2026, 12, 31));
    fake.elapse(const Duration(seconds: 2));
    int since() {
      final asked = relay.sockets.single.said.lastWhere((m) => m[1] == 'x');
      return (asked[2]! as Map)['since'] as int;
    }

    return (pool: a.pool, relay: relay, since: since);
  }

  test('back after a break: asks only for what came since', () {
    fakeAsync((fake) {
      final (:pool, :relay, :since) = lonely(fake);
      final first = since();
      fake.elapse(const Duration(hours: 3));
      pool.knock(); // alive until here
      fake.elapse(const Duration(seconds: 2));
      relay.down = true;
      fake.elapse(const Duration(seconds: 1));
      relay.down = false;
      fake.elapse(const Duration(minutes: 3));
      // Midnight of the 31st was asked first; now 10 minutes before 3:00.
      expect(since() - first, closeTo(24 * 3600 + 3 * 3600 - 600, 5));
      pool.dispose();
    });
  });

  test('asleep for hours: the sleep counts as not read', () {
    fakeAsync((fake) {
      final (:pool, :relay, :since) = lonely(fake);
      final first = since();
      expect(pool.readUntil, isNotNull);
      relay.sockets.single.deaf = true;
      fake.elapse(const Duration(hours: 2));
      expect(pool.readUntil!.isBefore(DateTime(2027, 1, 1, 0, 1)), isTrue);
      pool.hurry();
      fake.elapse(const Duration(seconds: 15));
      expect(since() - first, lessThan(24 * 3600));
      pool.dispose();
    });
  });

  test('a relay leaves halfway: the others do not count as everything', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      final slow = net.all['wss://nos.lol']!..silent = true;
      final a = phone(fake, net, 'a')
        ..pool.start()
        ..pool.listen('x', [boxHex], DateTime(2026, 12, 31));
      fake.elapse(const Duration(seconds: 2));
      expect(a.pool.readUntil, isNull);
      slow.down = true;
      fake.elapse(const Duration(seconds: 30));
      expect(a.pool.readUntil, isNull, reason: 'it may have more');
      // But not for ever.
      fake.elapse(const Duration(minutes: 11));
      expect(a.pool.readUntil, isNotNull);
      a.pool.dispose();
    });
  });

  test('cut off before it had handed out everything: asks it all again', () {
    fakeAsync((fake) {
      final (:pool, :relay, :since) = lonely(fake);
      final first = since();
      fake.elapse(const Duration(hours: 1));
      relay.down = true;
      fake.elapse(const Duration(seconds: 1));
      relay
        ..down = false
        ..silent = true;
      fake.elapse(const Duration(minutes: 3));
      relay.down = true;
      fake.elapse(const Duration(seconds: 1));
      relay
        ..down = false
        ..silent = false;
      fake.elapse(const Duration(minutes: 3));
      // Not later than where the first connection had got to.
      expect(since() - first, lessThan(24 * 3600));
      pool.dispose();
    });
  });

  test('woken up with a dead connection: replaced within seconds', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      final a = phone(fake, net, 'a')..pool.start();
      fake.elapse(const Duration(minutes: 2));
      final dead = net.all['wss://nos.lol']!.sockets.single..deaf = true;
      a.pool.hurry();
      fake.elapse(const Duration(seconds: 9));
      expect(a.pool.connected, 3);
      expect(net.all['wss://nos.lol']!.sockets, isNot(contains(dead)));
      a.pool.dispose();
      fake.elapse(const Duration(seconds: 6));
      expect(fake.pendingTimers, isEmpty);
    });
  });

  test('refused everywhere, and no internet: says no', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      for (final r in net.all.values) {
        r.refuses = true;
      }
      final a = phone(fake, net, 'a')..pool.start();
      fake.elapse(const Duration(seconds: 1));
      bool? ok;
      a.pool.publish(note(DateTime(2027))).then((v) => ok = v);
      fake.elapse(const Duration(seconds: 25));
      expect(ok, isFalse);
      net.setOnline('a', false);
      fake.elapse(const Duration(seconds: 1));
      expect(a.pool.online, isFalse);
      ok = null;
      a.pool.publish(note(DateTime(2027))).then((v) => ok = v);
      fake.elapse(Duration.zero);
      expect(ok, isFalse);
      net.setOnline('a', true);
      fake.elapse(const Duration(minutes: 3));
      expect(a.pool.online, isTrue);
      a.pool.dispose();
    });
  });

  test('a flood from one relay is cut off', () {
    fakeAsync((fake) {
      final net = FakeRelays();
      final a = phone(fake, net, 'a')
        ..pool.start()
        ..pool.listen('x', [boxHex], DateTime(2026, 12, 31));
      fake.elapse(const Duration(seconds: 1));
      final bad = net.all['wss://nos.lol']!.sockets.single;
      for (var i = 0; i < RelayPool.burst + 500; i++) {
        bad.flood({
          ...note0.json,
          'id': i.toRadixString(16).padLeft(64, '0'),
          'content': base64Encode(
            Uint8List(233)..buffer.asByteData().setUint32(0, i),
          ),
          'tags': [
            ['t', boxHex],
          ],
        });
      }
      fake.elapse(const Duration(seconds: 1));
      expect(a.got.length, lessThan(RelayPool.burst + 50));
      // The others still work.
      final b = phone(fake, net, 'b')..pool.start();
      net.all['wss://nos.lol']!.down = true;
      fake.elapse(const Duration(seconds: 1));
      final before = a.got.length;
      b.pool.publish(note(DateTime(2027)));
      fake.elapse(const Duration(seconds: 1));
      expect(a.got.length, before + 1);
      a.pool.dispose();
      b.pool.dispose();
    });
  });

  test('junk from a relay is ignored', () {
    final good = note(DateTime(2027)).json;
    expect(NostrEvent.read(good)?.box, boxHex);
    for (final (key, bad) in <(String, Object?)>[
      ('id', 'zz'),
      ('id', null),
      ('kind', 1),
      ('content', 'short'),
      ('content', 7),
      ('tags', 'x'),
      ('tags', [
        ['t', 'not a box'],
      ]),
      ('tags', [7, <Object>[]]),
    ]) {
      expect(NostrEvent.read({...good, key: bad}), isNull, reason: '$key $bad');
    }
    expect(NostrEvent.read([1, 2]), isNull);
    expect(NostrEvent.read(null), isNull);
  });
}

final note0 = NostrEvent.make(
  box: Uint8List(32),
  content: base64Encode(Uint8List(233)),
  at: 1,
  keepS: 1,
  secret: Uint8List(32)..[0] = 1,
  aux: Uint8List(32),
);
