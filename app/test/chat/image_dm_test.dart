import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/image_payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../support/group.dart';
import 'chat_service_test.dart' show Harness;

/// Thumbnails in DMs, end to end through ChatService, the demo board and
/// demo people with their own keys (PROTOCOL.md §3.8).
void main() {
  late Identity identity;

  setUp(() async {
    identity = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
  });

  Future<DemoWorld> world({double imageLoss = 0}) => DemoWorld.create(
    random: Random(1),
    ackLossRate: 0,
    imageLossRate: imageLoss,
  );

  // A 700-byte "image": offer + 4 chunk frames.
  final thumb = Thumbnail(
    bytes: Uint8List.fromList(List.generate(700, (i) => i * 7 & 0xFF)),
    width: 64,
    height: 48,
  );

  test(
    'sending: offer is ACKed, the chunks asked for go out, peer says done',
    () async {
      final w = await world();
      fakeAsync((fake) {
        final h = Harness(fake, w, identity);
        h.connect(fake);
        final ada = h.store.peer(h.peerNamed('Ada').userId)!;
        final conv = h.service.openDirect(ada);
        String? error = 'pending';
        h.service.sendImage(conv, thumb).then((e) => error = e);
        fake.flushMicrotasks();
        expect(error, isNull);
        final msg = h.store.conversation(conv)!.messages.single;
        expect(msg.image!.state, ImageState.complete); // your own: always whole
        expect(msg.image!.chunks, 5);
        expect(msg.text, SharedImage.previewText);

        final offers = h.link.sent.where((s) => s.type == FrameType.imgOffer);
        expect(offers, hasLength(1));
        expect(offers.single.msgId, msg.msgId);
        expect(offers.single.dst, ada.nodeId);

        fake.elapse(const Duration(seconds: 30));
        expect(msg.status, DeliveryStatus.delivered); // DM_ACK for the offer
        final chunks = h.link.sent.where((s) => s.type == FrameType.imgChunk);
        expect(
          chunks.map((s) => ImgChunkPayload.decode(s.payload).idx).toSet(),
          {1, 2, 3, 4},
        );
        expect(msg.image!.chunksSent, 4);
        // Ada got it all and said "done": the sender forgot the image.
        expect(h.service.images.outgoing(ada.userId, msg.msgId), isNull);
        h.service.dispose();
      });
    },
  );

  test(
    'receiving: tap to load, lost chunks are asked for again, image arrives',
    () async {
      final w = await world(imageLoss: 0.5);
      fakeAsync((fake) {
        final h = Harness(fake, w, identity);
        h.connect(fake);
        final adaPeer = h.peerNamed('Ada');
        h.link.simulateImageLater(delay: const Duration(seconds: 1));
        fake.elapse(const Duration(seconds: 3));
        final conv = 'dm:${adaPeer.userId}';
        final msg = h.store.conversation(conv)!.messages.single;
        final img = msg.image!;
        expect(img.state, ImageState.offered);
        expect([img.width, img.height, img.size, img.chunks], [64, 48, 306, 3]);
        expect(h.events.map((e) => e.kind), contains(ChatEventKind.incoming));
        // The offer was ACKed like a DM.
        expect(h.link.sent.where((s) => s.type == FrameType.dmAck), isNotEmpty);

        h.service.loadImage(conv, msg.msgId);
        fake.flushMicrotasks();
        expect(img.state, ImageState.loading);
        fake.elapse(const Duration(seconds: 90));
        expect(img.state, ImageState.complete);
        expect(img.bytes, demoThumbnail);
        final reqs = h.link.sent.where((s) => s.type == FrameType.imgReq);
        // At least the first request and the final "done".
        expect(reqs.length, greaterThanOrEqualTo(2));
        expect(ImgReqPayload.decode(reqs.last.payload).isDone, isTrue);
        h.service.dispose();
      });
    },
  );

  test('loading after a restart uses the saved offer', () async {
    final w = await world();
    fakeAsync((fake) {
      final h = Harness(fake, w, identity);
      h.connect(fake);
      final adaPeer = h.peerNamed('Ada');
      h.link.simulateImageLater(delay: const Duration(seconds: 1));
      fake.elapse(const Duration(seconds: 3));
      final conv = 'dm:${adaPeer.userId}';
      final saved = h.store.conversation(conv)!.messages.single.copy();

      // A fresh app: same keys and board, the message comes from the database.
      final store2 = ChatStore(
        me: LocalUser(userId: identity.userId, nickname: 'You'),
      );
      for (final p in h.store.peers) {
        store2.upsertPeer(p);
      }
      h.service.dispose();
      final service2 = ChatService(
        link: h.link,
        store: store2,
        cipher: h.service.cipher,
        keys: h.keys,
        random: Random(4),
      );
      store2.ensureDirect(store2.peer(adaPeer.userId)!);
      store2.addMessage(conv, saved);
      service2.loadImage(conv, saved.msgId);
      fake.elapse(const Duration(seconds: 60));
      final img = store2.conversation(conv)!.messages.single.image!;
      expect(img.state, ImageState.complete);
      expect(img.bytes, demoThumbnail);
      service2.dispose();
    });
  });

  test('thumbnails are DM-only, and need a board', () async {
    final w = await world();
    fakeAsync((fake) {
      final h = Harness(fake, w, identity);
      String? error;
      final ada = Peer(
        userId: h.peerNamed('Ada').userId,
        nickname: 'Ada',
        nodeId: 0x2E11,
        publicKey: h.peerNamed('Ada').publicKey,
        lastSeen: DateTime(2026),
      );
      h.store.upsertPeer(ada);
      final conv = h.service.openDirect(ada);
      h.service.sendImage(conv, thumb).then((e) => error = e);
      fake.flushMicrotasks();
      expect(error, 'Connect a board to send');
      h.connect(fake);
      joinGroup(fake, h.service);
      h.service.sendImage(testGroup, thumb).then((e) => error = e);
      fake.flushMicrotasks();
      expect(error, 'Thumbnails can only be sent in direct messages');
      h.service.dispose();
    });
  });

  test(
    'board STATUS is asked for on connect, and the air rate can be set',
    () async {
      final w = await world();
      fakeAsync((fake) {
        final h = Harness(fake, w, identity);
        h.connect(fake);
        final s = h.service.boardStatus.value!;
        expect(s.airRate, AirRate.kbps2_4);
        expect(s.airtimeMs, 696);
        h.service.setAirRate(AirRate.kbps9_6);
        fake.flushMicrotasks();
        expect(h.service.boardStatus.value!.airRate, AirRate.kbps9_6);
        expect(h.service.images.frameTime.inMilliseconds, 196 + 250);
        h.service.dispose();
      });
    },
  );
}
