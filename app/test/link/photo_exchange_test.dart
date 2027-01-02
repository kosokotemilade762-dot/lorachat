// Full photos over one link, both ends by hand
// (docs/design/missed-messages.md part E, PROTOCOL.md §7.9).
import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/link/photo_exchange.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';

const _ada = 1, _kofi = 2, _offer = 77;

/// Ada has a photo of [size] bytes, Kofi wants it.
class _Pair {
  _Pair(this.fake, {int size = 20000}) {
    photo = Uint8List.fromList(List.generate(size, (i) => i * 31 & 0xFF));
    info = PhotoInfoBody(
      offerMsgId: _offer,
      keySalt: Uint8List(8),
      size: size,
      hash: MeshCrypto.sha256(photo).sublist(0, 16),
      width: 10,
      height: 10,
    );
    final now = fake.getClock(DateTime(2026, 12, 30)).now;
    PhotoExchange side(int me) => PhotoExchange(
      now: now,
      send: (user, m, {skip}) async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (me == _kofi) await busy;
        if (!up || (skip?.call() ?? false)) return false;
        sent.add(m);
        if (!lost(m)) (user == _ada ? ada : kofi).onMessage(me, m);
        return true;
      },
      keyFor: (_, _) async => me == _kofi ? kofiKey : Uint8List(32),
      next: (_) => me == _kofi && !done ? (info: info, blocks: saved) : null,
      onLinkedTo: (_) {},
      onProgress: (_, _, n) => progress.add(n),
      onBlock: (_, _, block, data) async {
        if (diskFull) throw StateError('disk full');
        saved.add(block);
        blocks[block] = data;
        if (!wanted) done = true;
        return wanted;
      },
      onDone: (_, _, t) async {
        if (diskFull) throw StateError('disk full');
        done = true;
        took = t;
      },
      serve: (_, id) async =>
          id == _offer ? (bytes: photo, keySalt: Uint8List(8)) : null,
      offers: (_, _) => offered,
      onPaused: (_, _) => paused++,
      onTaken: (_, _) => taken++,
    );
    ada = side(_ada);
    kofi = side(_kofi);
  }
  final FakeAsync fake;
  late final Uint8List photo;
  late final PhotoInfoBody info;
  late final PhotoExchange ada, kofi;
  Uint8List kofiKey = Uint8List(32);
  bool up = true, done = false, wanted = true;
  bool offered = true, diskFull = false;
  Future<void>? busy; // for what Kofi sends
  int paused = 0;
  Duration? took;
  int taken = 0;
  bool Function(PhoneMessage m) lost = (_) => false;
  final sent = <PhoneMessage>[];
  final saved = <int>{};
  final blocks = <int, Uint8List>{};
  final progress = <int>[];

  void link() {
    up = true;
    ada.onLinked(_kofi);
    kofi.onLinked(_ada);
  }

  void cut() {
    up = false;
    ada.onClosed(_kofi);
    kofi.onClosed(_ada);
  }

  List<int> get pieces =>
      sent.whereType<PhotoPiece>().map((p) => p.index).toList();
  Uint8List get got => Uint8List.fromList([
    for (final b in blocks.keys.toList()..sort()) ...blocks[b]!,
  ]);
}

void main() {
  void both(String name, void Function(_Pair p, FakeAsync fake) body) =>
      test(name, () {
        fakeAsync((fake) {
          final p = _Pair(fake);
          body(p, fake);
          p
            ..ada.dispose()
            ..kofi.dispose();
        });
      });

  both('it arrives whole, each piece once, and she hears it is done', (p, fake) {
    p.link();
    fake.elapse(const Duration(seconds: 10));
    expect([p.done, p.taken], [true, 1]);
    expect(p.got, p.photo);
    expect(p.pieces, [for (var i = 0; i < photoPieces(20000); i++) i]);
    expect(p.progress.last, photoPieces(20000));
    expect(p.took!.inSeconds, inInclusiveRange(1, 9));
  });

  both('lost pieces are asked for again, only those', (p, fake) {
    final once = {5, 40, 111};
    p.lost = (m) => m is PhotoPiece && once.remove(m.index);
    p.link();
    fake.elapse(const Duration(seconds: 60));
    expect(p.got, p.photo);
    expect(p.pieces, hasLength(photoPieces(20000) + 3));
  });

  both('E3: cut off halfway, it goes on with what is missing', (p, fake) {
    p.link();
    while (p.saved.length < 2) {
      fake.elapse(const Duration(milliseconds: 20));
    }
    p.cut();
    fake.elapse(const Duration(minutes: 5));
    expect(p.done, isFalse);
    p.sent.clear();
    p.link();
    fake.elapse(const Duration(seconds: 10));
    expect(p.got, p.photo);
    expect(p.pieces.first, 64);
    expect(p.took, isNull, reason: 'not in one go');
  });

  both('somebody without the key gets nothing', (p, fake) {
    p.kofiKey = Uint8List(32)..[0] = 1;
    p.link();
    fake.elapse(const Duration(minutes: 1));
    expect(p.sent.whereType<PhotoGet>(), isNotEmpty);
    expect(p.pieces, isEmpty);
    // And it stops asking after a few tries.
    p.sent.clear();
    fake.elapse(const Duration(minutes: 10));
    expect(p.sent, isEmpty);
  });

  both('no longer hers to give (deleted, or he is blocked): it stops', (p, fake) {
    p.link();
    while (p.saved.isEmpty) {
      fake.elapse(const Duration(milliseconds: 20));
    }
    p.offered = false;
    final before = p.pieces.length;
    fake.elapse(const Duration(minutes: 2));
    expect(p.pieces.length, lessThanOrEqualTo(before + 1));
    expect(p.paused, 1);
  });

  both('waiting for a free moment is not a stall', (p, fake) {
    final free = Completer<void>();
    p.busy = free.future;
    p.link();
    fake.elapse(const Duration(minutes: 1));
    free.complete();
    p.busy = null;
    fake.elapse(const Duration(seconds: 10));
    expect(p.got, p.photo);
    expect(p.paused, 0);
    expect(p.sent.whereType<PhotoGet>().map((g) => g.first).toSet(),
        hasLength(p.sent.whereType<PhotoGet>().length - 1)); // the last: done
  });

  both('a block that could not be saved comes again', (p, fake) {
    p.diskFull = true;
    p.link();
    fake.elapse(const Duration(seconds: 5));
    expect(p.saved, isEmpty);
    p.diskFull = false;
    fake.elapse(const Duration(seconds: 30));
    expect(p.got, p.photo);
  });

  both('could not be finished: the next one is not held up', (p, fake) {
    p.saved.addAll([0, 1, 2, 3]); // all of it, from before
    p.diskFull = true;
    p.link();
    fake.elapse(const Duration(seconds: 5));
    expect([p.done, p.paused], [false, 1]); // so it can be tapped
    p.diskFull = false;
    p.kofi.poke(_ada);
    fake.elapse(const Duration(seconds: 5));
    expect(p.done, isTrue);
  });

  both('not wanted any more: it says so and stops', (p, fake) {
    p.wanted = false;
    p.link();
    while (p.saved.isEmpty) {
      fake.elapse(const Duration(milliseconds: 20));
    }
    fake.elapse(const Duration(seconds: 5));
    expect(p.taken, 1);
    expect(p.pieces.length, lessThanOrEqualTo(33));
  });
}
