// Pictures over Bluetooth (docs/design/missed-messages.md part E).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/phone_mesh_link_test.dart' show App, FakeAir;
import '../support/group.dart';
import '../support/lora_air.dart';

const _names = ['Ada', 'Kofi', 'Mia'];

void main() {
  late DemoWorld world;
  late List<Identity> ids;
  final thumb = Thumbnail(bytes: demoThumbnail, width: 64, height: 48);

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < _names.length; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(20 + i)),
    ];
    await groupKey();
  });

  List<App> phones(FakeAsync fake, {Set<String> apart = const {}}) {
    final air = FakeAir();
    if (apart.isNotEmpty) air.tooFar.add(apart);
    final all = [
      for (final (i, n) in _names.indexed) App(fake, air, n, ids[i], world),
    ];
    for (final a in all) {
      a.link.setUsePhones(true);
    }
    fake.elapse(const Duration(minutes: 1));
    return all;
  }

  String? send(FakeAsync fake, App from, String chat) {
    String? error = 'not finished';
    from.chat.sendImage(chat, thumb).then((e) => error = e);
    fake.elapse(const Duration(seconds: 2));
    return error;
  }

  /// [to] taps the picture from [from]; gives it back once loaded.
  Uint8List? load(FakeAsync fake, App to, App from) {
    final m = to.withApp(from).single;
    to.chat.loadImage('dm:${from.userId}', m.msgId);
    fake.elapse(const Duration(seconds: 30));
    return m.image!.state == ImageState.complete ? m.image!.bytes : null;
  }

  Set<int> overLora(App a) => {
    for (final s in a.board.writes.whereType<BleSend>()) s.type,
  };
  const pictures = {
    FrameType.imgOffer,
    FrameType.imgChunk,
    FrameType.imgReq,
  };

  test('to a linked phone, no boards', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = phones(fake);
      expect(send(fake, ada, ada.dm(kofi)), isNull);
      expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);
      expect(load(fake, kofi, ada), demoThumbnail);
      expect(mia.withApp(ada), isEmpty);
    });
  });

  test('E4: through a phone in between', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = phones(fake, apart: {'Ada', 'Mia'});
      expect(send(fake, ada, ada.dm(mia)), isNull);
      expect(load(fake, mia, ada), demoThumbnail);
      expect(kofi.withApp(ada), isEmpty);
    });
  });

  test('both boards work: next to each other it costs no airtime', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final lora = LoraAir();
      final [ada, kofi] = [
        for (var i = 0; i < 2; i++) App(fake, air, _names[i], ids[i], world),
      ];
      lora
        ..give(ada, 0x0A0A)
        ..give(kofi, 0x0B0B);
      fake.elapse(const Duration(minutes: 1));
      expect(send(fake, ada, ada.dm(kofi)), isNull);
      expect(load(fake, kofi, ada), demoThumbnail);
      for (final a in [ada, kofi]) {
        expect(overLora(a).intersection(pictures), isEmpty);
      }

      // Out of Bluetooth range: over LoRa, as before.
      air.part('Ada', 'Kofi');
      fake.elapse(const Duration(seconds: 5));
      expect(send(fake, ada, ada.dm(kofi)), isNull);
      expect(overLora(ada), contains(FrameType.imgOffer));
      final m = kofi.withApp(ada).last;
      kofi.chat.loadImage('dm:${ada.userId}', m.msgId);
      fake.elapse(const Duration(seconds: 60));
      expect(m.image!.bytes, demoThumbnail);
    });
  });

  test("a bridge doesn't carry pictures, and it says so", () {
    fakeAsync((fake) {
      final air = FakeAir();
      final lora = LoraAir();
      final [one, two, three] = [
        for (var i = 0; i < 3; i++) App(fake, air, _names[i], ids[i], world),
      ];
      air.tooFar.addAll([
        {'Ada', 'Mia'},
        {'Kofi', 'Mia'},
      ]);
      lora
        ..give(two, 0x0202)
        ..give(three, 0x0303);
      one.link.setUsePhones(true);
      fake.elapse(const Duration(minutes: 2));
      expect(one.phones.reaches(three.userId), isTrue);
      expect(send(fake, one, one.dm(three)), 'Get closer to Mia to send a picture');
      expect(one.withApp(three), isEmpty);
    });
  });

  test('E6: no pictures in a group', () {
    fakeAsync((fake) {
      final [ada, _, _] = phones(fake);
      joinGroup(fake, ada.chat);
      expect(send(fake, ada, testGroup), contains('direct messages'));
    });
  });
}
