import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/link/board_name.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../chat/chat_service_test.dart' show Harness;

void main() {
  late DemoWorld world;
  late Identity identity;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    identity = await IdentityStore(
      MemorySecretStore(),
    ).loadOrCreate(random: Random(9));
  });

  test('first phone names the board; others see it but cannot rename it', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      final link = h.link;
      expect(link.nodeName, isNotNull);
      expect(link.nodeName!.name, isEmpty);
      expect(link.nodeName!.owner, 0);
      expect(canNameBoard(link, 1111), isTrue);

      BoardNameResult? r;
      setBoardName(link, 1111, "  Temi's board  ").then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(r, BoardNameResult.saved);
      expect(link.nodeName!.name, "Temi's board");
      expect(link.boardLabel, "Temi's board");
      expect(canNameBoard(link, 2222), isFalse);

      setBoardName(link, 2222, 'Mine now').then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(r, BoardNameResult.notOwner);
      expect(link.nodeName!.name, "Temi's board");

      // Long names are cut to 20 bytes before they're sent.
      setBoardName(link, 1111, 'A really long board name').then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(link.nodeName!.name, 'A really long board');
    });
  });

  test('older firmware never answers: noAnswer after the timeout', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      h.link.ignoreSetName = true;
      BoardNameResult? r;
      setBoardName(h.link, 1111, 'x').then((v) => r = v);
      fake.elapse(boardNameTimeout + const Duration(milliseconds: 10));
      expect(r, BoardNameResult.noAnswer);
    });
  });

  test('BleSetName refuses owner 0 and names over 20 bytes', () {
    expect(
      () => const BleSetName(owner: 0, name: 'x').encode(),
      throwsArgumentError,
    );
    expect(
      () => const BleSetName(owner: 1, name: 'abcdefghijklmnopqrstu').encode(),
      throwsArgumentError,
    );
  });

  test('passkey lock: owner only; NODE_SECURITY shows it', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity)..connect(fake);
      final link = h.link;
      expect(link.nodeSecurity?.passkeyOn, isFalse);

      BoardNameResult? r;
      setBoardPasskey(link, 1111, 123456).then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(r, BoardNameResult.notOwner, reason: 'nobody owns it yet');

      setBoardName(link, 1111, 'Mine').then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(ownsBoard(link, 1111), isTrue);
      expect(ownsBoard(link, 2222), isFalse);

      setBoardPasskey(link, 2222, 123456).then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(r, BoardNameResult.notOwner);
      setBoardPasskey(link, 1111, 123456).then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(r, BoardNameResult.saved);
      expect(link.nodeSecurity?.passkeyOn, isTrue);
      setBoardPasskey(link, 1111, passkeyOff).then((v) => r = v);
      fake.elapse(const Duration(milliseconds: 100));
      expect(link.nodeSecurity?.passkeyOn, isFalse);
    });
  });
}
