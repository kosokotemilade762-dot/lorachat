// Pictures over Bluetooth (docs/design/missed-messages.md part E).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/link/phone_transport.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/chat_repository.dart';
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
  Uint8List? load(FakeAsync fake, App to, App from, {bool last = false}) {
    final all = to.withApp(from);
    final m = last ? all.last : all.single;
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

  /// Sends [photo] with its preview.
  void sendFull(FakeAsync fake, App from, App to, Uint8List photo) {
    from.chat.sendImage(
      from.dm(to),
      thumb,
      photo: (bytes: photo, width: 1024, height: 768),
    );
    fake.elapse(const Duration(seconds: 3));
  }

  /// Starts like a WebP of 1024 x 768.
  Uint8List picture(int size) =>
      Uint8List.fromList(List.generate(size, (i) => i * 13 & 0xFF))
        ..setAll(0, 'RIFF'.codeUnits)
        ..setAll(8, 'WEBPVP8X'.codeUnits)
        ..setAll(24, [0xFF, 3, 0, 0xFF, 2, 0]);

  SharedPhoto? photoOf(App to, App from) =>
      to.withApp(from).lastOrNull?.image?.photo;

  Uint8List? saved(FakeAsync fake, App to, App from) {
    Uint8List? out;
    to.store
        .loadPhoto('dm:${from.userId}', to.withApp(from).last)
        .then((b) => out = b);
    fake.flushMicrotasks();
    return out;
  }

  /// They have written to each other, so photos load by themselves.
  void friends(FakeAsync fake, App a, App b) {
    a.chat.sendText(a.dm(b), 'hi');
    b.chat.sendText(b.dm(a), 'hey');
    fake.elapse(const Duration(seconds: 5));
  }

  test('E1: a photo of 100 KB, linked: by itself, whole, within 30 s', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = phones(fake);
      friends(fake, ada, kofi);
      expect(ada.chat.isNear(kofi.userId), isTrue);
      final photo = picture(100 * 1024);
      sendFull(fake, ada, kofi, photo);
      fake.elapse(const Duration(seconds: 27));
      expect(photoOf(kofi, ada)!.state, PhotoState.complete);
      expect(saved(fake, kofi, ada), photo);
      expect(photoOf(kofi, ada)!.took!.inSeconds, lessThan(30));
      expect(photoOf(ada, kofi)!.told, isTrue);
      expect(mia.withApp(ada), isEmpty);
    });
  });

  test('E2: a text during a photo waits for at most one piece', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      friends(fake, ada, kofi);
      final got = <PhoneMessage>[];
      final joiners = <String, PhoneJoiner>{};
      kofi.radio.events.listen((e) {
        if (e is! PhoneData) return;
        final whole = (joiners[e.linkId] ??= PhoneJoiner()).add(e.chunk);
        final m = whole == null ? null : PhoneMessage.decode(whole);
        if (m != null) got.add(m);
      });
      sendFull(fake, ada, kofi, picture(100 * 1024));
      while (got.whereType<PhotoPiece>().length < 50) {
        fake.elapse(const Duration(milliseconds: 20));
      }
      final before = got.length;
      ada.chat.sendText(ada.dm(kofi), 'quick');
      fake.elapse(const Duration(seconds: 1));
      final next = got.skip(before).toList();
      final text = next.indexWhere(
        (m) => m is PhoneFrame && Frame.decode(m.raw).type == FrameType.dm,
      );
      expect(text, isNonNegative);
      expect(
        next.take(text).whereType<PhotoPiece>().length,
        lessThanOrEqualTo(2), // being written, and next in line
      );
    });
  });

  test('E3: the link drops halfway: it goes on at the next one', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      friends(fake, ada, kofi);
      final photo = picture(100 * 1024);
      sendFull(fake, ada, kofi, photo);
      fake.elapse(const Duration(seconds: 3));
      ada.radio.air.part('Ada', 'Kofi');
      fake.elapse(const Duration(minutes: 2));
      final half = photoOf(kofi, ada)!;
      expect(half.state, isNot(PhotoState.complete));
      expect(half.blocks, isNotEmpty);
      ada.radio.air.meet('Ada', 'Kofi');
      fake.elapse(const Duration(minutes: 1));
      expect(half.state, PhotoState.complete);
      expect(saved(fake, kofi, ada), photo);
    });
  });

  test('E3: and with the app closed in between', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final repo = MemoryChatRepository();
      App open() => App(fake, air, 'Kofi', ids[1], world, repo: repo);
      final ada = App(fake, air, 'Ada', ids[0], world);
      final before = open();
      for (final a in [ada, before]) {
        a.link.setUsePhones(true);
      }
      fake.elapse(const Duration(minutes: 1));
      friends(fake, ada, before);
      final photo = picture(100 * 1024);
      sendFull(fake, ada, before, photo);
      fake.elapse(const Duration(seconds: 3));
      final had = {...photoOf(before, ada)!.blocks};
      expect(had, isNotEmpty);
      before
        ..phones.dispose()
        ..chat.dispose();
      air.part('Ada', 'Kofi');
      air.phones.remove(before.radio);
      fake.elapse(const Duration(minutes: 1));

      final after = open();
      repo.load().then(after.store.hydrate);
      fake.flushMicrotasks();
      expect(photoOf(after, ada)!.state, PhotoState.waiting);
      expect(photoOf(after, ada)!.blocks, containsAll(had));
      after.link.setUsePhones(true);
      air.meet('Ada', 'Kofi');
      fake.elapse(const Duration(minutes: 1));
      expect(photoOf(after, ada)!.state, PhotoState.complete);
      expect(saved(fake, after, ada), photo);
    });
  });

  test('told too early, and then the app closed: she tells him again', () {
    fakeAsync((fake) {
      final air = FakeAir()..tooFar.add({'Ada', 'Kofi'});
      final ada = App(fake, air, 'Ada', ids[0], world);
      final kofi = App(fake, air, 'Kofi', ids[1], world);
      final lora = LoraAir()
        ..give(ada, 0x0A0A)
        ..give(kofi, 0x0B0B);
      fake.elapse(const Duration(minutes: 1));
      friends(fake, ada, kofi);
      final photo = picture(5000);
      sendFull(fake, ada, kofi, photo);
      // As after a restart that lost it.
      kofi.withApp(ada).last.image!.photo = null;
      air.meet('Ada', 'Kofi');
      fake.elapse(const Duration(minutes: 1));
      expect(saved(fake, kofi, ada), photo);
      expect(photoOf(ada, kofi)!.told, isTrue);
      expect(lora.sent, isNotEmpty);
    });
  });

  test('blocked while it loads: no more pieces', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      friends(fake, ada, kofi);
      sendFull(fake, ada, kofi, picture(100 * 1024));
      fake.elapse(const Duration(seconds: 3));
      ada.store.setBlocked(kofi.userId, true);
      fake.elapse(const Duration(seconds: 1));
      final had = photoOf(kofi, ada)!.received;
      fake.elapse(const Duration(minutes: 2));
      expect(photoOf(kofi, ada)!.received, had);
      expect(photoOf(kofi, ada)!.paused, isTrue);
    });
  });

  test('E4: two phones away: the preview, and the photo once linked', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = phones(fake, apart: {'Ada', 'Mia'});
      friends(fake, ada, mia);
      final photo = picture(30000);
      sendFull(fake, ada, mia, photo);
      expect(load(fake, mia, ada, last: true), demoThumbnail);
      expect(photoOf(mia, ada)!.state, PhotoState.waiting);
      expect(kofi.withApp(ada), isEmpty);
      ada.radio.air.meet('Ada', 'Mia');
      fake.elapse(const Duration(minutes: 1));
      expect(photoOf(mia, ada)!.state, PhotoState.complete);
      expect(saved(fake, mia, ada), photo);
    });
  });

  test('sent over LoRa: only the preview, the photo when they meet', () {
    fakeAsync((fake) {
      final air = FakeAir()..tooFar.add({'Ada', 'Kofi'});
      final lora = LoraAir();
      final [ada, kofi] = [
        for (var i = 0; i < 2; i++) App(fake, air, _names[i], ids[i], world),
      ];
      lora
        ..give(ada, 0x0A0A)
        ..give(kofi, 0x0B0B);
      fake.elapse(const Duration(minutes: 1));
      friends(fake, ada, kofi);
      final photo = picture(30000);
      sendFull(fake, ada, kofi, photo);
      fake.elapse(const Duration(minutes: 1));
      expect(photoOf(kofi, ada)!.state, PhotoState.waiting);
      final bytes = [
        for (final s in ada.board.writes.whereType<BleSend>())
          s.payload.length,
      ].fold(0, (a, b) => a + b);
      expect(bytes, lessThan(3000), reason: 'the photo stays off LoRa');
      air.meet('Ada', 'Kofi');
      fake.elapse(const Duration(minutes: 1));
      expect(saved(fake, kofi, ada), photo);
    });
  });

  test('E7: from a stranger only after a tap; from a blocked one never', () {
    fakeAsync((fake) {
      final [ada, kofi, mia] = phones(fake);
      final photo = picture(20000);
      sendFull(fake, ada, kofi, photo);
      fake.elapse(const Duration(minutes: 1));
      expect(photoOf(kofi, ada)!.state, PhotoState.offered);
      kofi.chat.getPhoto('dm:${ada.userId}', kofi.withApp(ada).last.msgId);
      fake.elapse(const Duration(seconds: 30));
      expect(saved(fake, kofi, ada), photo);

      kofi.store.setBlocked(mia.userId, true);
      sendFull(fake, mia, kofi, photo);
      fake.elapse(const Duration(minutes: 1));
      expect(kofi.withApp(mia), isEmpty);
    });
  });

  test('not the photo that was promised: refused', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      friends(fake, ada, kofi);
      final m = (ada..chat.sendImage(ada.dm(kofi), thumb));
      fake.elapse(const Duration(seconds: 3));
      final sent = m.withApp(kofi).last;
      final info = PhotoInfoBody(
        offerMsgId: sent.msgId,
        keySalt: Uint8List(8),
        size: 5000,
        hash: Uint8List(16), // of something else
        width: 10,
        height: 10,
      );
      sent.image!.photo = SharedPhoto(info, PhotoState.complete);
      ada.store.savePhoto('dm:${kofi.userId}', sent, data: picture(5000));
      ada.chat.sendExtTo(ada.store.peer(kofi.userId)!, info);
      fake.elapse(const Duration(seconds: 30));
      expect(photoOf(kofi, ada)!.state, PhotoState.failed);
      expect(saved(fake, kofi, ada), isNull);
    });
  });

  test('something else than a WebP of the size they said: refused', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      friends(fake, ada, kofi);
      final gif = picture(5000)..setAll(0, 'GIF89a'.codeUnits);
      final larger = picture(5000)..[25] = 15; // 4096 wide
      final narrower = picture(5000)..[25] = 1;
      for (final file in [gif, larger, narrower]) {
        sendFull(fake, ada, kofi, file);
        fake.elapse(const Duration(seconds: 30));
        expect(photoOf(kofi, ada)!.state, PhotoState.failed);
        expect(saved(fake, kofi, ada), isNull);
      }
    });
  });

  test('E8: deleted before they heard of the photo: nothing stays', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final repo = MemoryChatRepository();
      final ada = App(fake, air, 'Ada', ids[0], world, repo: repo);
      final kofi = App(fake, air, 'Kofi', ids[1], world);
      for (final a in [ada, kofi]) {
        a.link.setUsePhones(true);
      }
      fake.elapse(const Duration(minutes: 1));
      friends(fake, ada, kofi);
      ada.chat.sendImage(
        ada.dm(kofi),
        thumb,
        photo: (bytes: picture(5000), width: 1024, height: 768),
      );
      while (photoOf(ada, kofi) == null) {
        fake.elapse(const Duration(milliseconds: 1));
      }
      final m = ada.withApp(kofi).last;
      expect(m.image!.photo!.told, isFalse);
      ada.chat.deleteForMe(ada.dm(kofi), [m]);
      fake.elapse(const Duration(seconds: 30));
      StoredData? data;
      repo.load().then((d) => data = d);
      fake.flushMicrotasks();
      expect(data!.photos, isEmpty);
    });
  });

  test('E8: deleting the message deletes the photo', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      friends(fake, ada, kofi);
      sendFull(fake, ada, kofi, picture(20000));
      fake.elapse(const Duration(seconds: 30));
      final m = kofi.withApp(ada).last;
      expect(saved(fake, kofi, ada), isNotNull);
      kofi.chat.deleteForMe('dm:${ada.userId}', [m]);
      Uint8List? left;
      kofi.store.loadPhoto('dm:${ada.userId}', m).then((b) => left = b);
      fake.flushMicrotasks();
      expect(left, isNull);
    });
  });

  test('E8: and so does its timer', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      friends(fake, ada, kofi);
      ada.chat.setTimer(ada.dm(kofi), DisappearTimer.fiveMinutes);
      fake.elapse(const Duration(seconds: 5));
      sendFull(fake, ada, kofi, picture(20000));
      fake.elapse(const Duration(seconds: 30));
      final m = kofi.withApp(ada).last;
      expect(saved(fake, kofi, ada), isNotNull);
      kofi.store.markRead('dm:${ada.userId}', m.at);
      fake.elapse(const Duration(minutes: 7));
      expect(kofi.withApp(ada).where((x) => x.image != null), isEmpty);
      Uint8List? left;
      kofi.store.loadPhoto('dm:${ada.userId}', m).then((b) => left = b);
      fake.flushMicrotasks();
      expect(left, isNull);
    });
  });

  test('after a restart a picture loads on the network it was offered on', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = phones(fake);
      send(fake, ada, ada.dm(kofi));
      final m = kofi.withApp(ada).single;
      expect(m.image!.near, isTrue);
      expect(ChatMessage.decodeExtra(m.encodeExtra()).imageNear, isTrue);

      // One that came over LoRa, with only Bluetooth now.
      final old = ChatMessage(
        msgId: 5,
        text: SharedImage.previewText,
        outgoing: false,
        at: m.at,
        senderUserId: ada.userId,
        senderName: 'Ada',
        status: DeliveryStatus.delivered,
        image: SharedImage(
          offer: m.image!.offer,
          width: 64,
          height: 48,
          size: m.image!.size,
          chunks: m.image!.chunks,
        ),
      );
      kofi.store.addMessage('dm:${ada.userId}', old);
      String? why;
      kofi.chat.loadImage('dm:${ada.userId}', 5).then((e) => why = e);
      fake.flushMicrotasks();
      expect(why, 'Connect a board to load');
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
