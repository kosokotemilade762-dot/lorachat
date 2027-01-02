// Against the real internet relays, by hand (.github/workflows/relays.yml):
// do they still take, hand out and keep our notes?
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/key_ring.dart';
import 'package:lorachat/crypto/mesh_cipher.dart';
import 'package:lorachat/net/internet_link.dart';
import 'package:lorachat/net/relay_pool.dart';
import 'package:lorachat/net/relay_socket.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/storage/secret_store.dart';

void main() {
  final rng = Random.secure();
  Uint8List bytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));

  // As many mailboxes as a busy phone has: relays limit those too.
  final strangers = [for (var i = 0; i < 40; i++) (1000 + i, bytes(32))];
  late Uint8List room;

  Future<({InternetLink link, List<Frame> got})> phone(
    Identity me,
    Identity friend,
    List<String> relays,
  ) async {
    final keys = KeyRing(me, MemorySecretStore());
    await keys.addRoom('#live', room);
    final known = {for (final (id, key) in strangers) id: key};
    final link = InternetLink(
      cipher: MeshCipher(
        keys,
        peerPublicKey: (u) => u == friend.userId ? friend.publicKey : known[u],
      ),
      userId: me.userId,
      open: RelaySocket.opener!,
      relays: relays,
    );
    final got = <Frame>[];
    link.notes.listen((n) => got.add(n.frame));
    link
      ..boxes = (() => [
        const NetBox.room('room:#live', 1),
        NetBox.dm(friend.userId),
        for (final (id, _) in strangers) NetBox.dm(id),
      ])
      ..start();
    return (link: link, got: got);
  }

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 100 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  Frame frame(int type, int dst) => Frame(
    type: type,
    ttl: 0,
    src: 7,
    dst: dst,
    msgId: rng.nextInt(0x7FFFFFFF),
    payload: bytes(100),
  );

  for (final relays in [
    for (final url in RelayPool.defaultRelays) [url],
    RelayPool.defaultRelays,
  ]) {
    test(relays.length == 1 ? relays.single : 'all together', () async {
      room = bytes(32); // what the last test left isn't for this one
      final ada = await IdentityStore(MemorySecretStore()).loadOrCreate();
      final sam = await IdentityStore(MemorySecretStore()).loadOrCreate();
      final a = await phone(ada, sam, relays);
      final b = await phone(sam, ada, relays);
      await until(() => a.link.online && b.link.online);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(b.link.online, isTrue, reason: 'connected');

      final dm = frame(FrameType.dm, 9), text = frame(FrameType.roomMsg, 0xFFFF);
      final clock = Stopwatch()..start();
      expect(await a.link.put(NetBox.dm(sam.userId), dm), isTrue);
      await until(() => b.got.isNotEmpty);
      printOnFailure('took ${clock.elapsedMilliseconds} ms');
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
      expect(await a.link.put(const NetBox.room('room:#live', 1), text), isTrue);
      await until(() => b.got.length == 2);
      expect(b.got.map((f) => f.msgId), [dm.msgId, text.msgId]);

      // Somebody who comes later.
      b.link.stop();
      final late = await phone(sam, ada, relays);
      await until(() => late.got.length == 2);
      expect(
        late.got.map((f) => f.msgId),
        unorderedEquals([dm.msgId, text.msgId]),
      );
      a.link.stop();
      late.link.stop();
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
