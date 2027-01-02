// Image transfer between two phones over a simulated lossy E220 link
// (PROTOCOL.md §3.8.5). Drops frames at random (seeded) in both directions.
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/payload_cipher.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/media/image_transfer.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/image_payloads.dart';

const aliceUser = 0xA11CE000, bobUser = 0xB0B00000;
const aliceNode = 0x0A0A, bobNode = 0x0B0B;

/// Both phones share one DM key (as X25519 + HKDF would give them).
class TestCipher implements PayloadCipher {
  TestCipher(this.peer, this.dmKey);
  final int peer;
  final Uint8List dmKey;
  Uint8List? _key(String id) => id == 'dm:$peer' ? dmKey : null;

  @override
  bool get isDemo => false;
  @override
  Future<Uint8List> seal(
    String keyId,
    Uint8List plaintext, {
    required Uint8List nonce,
    required Uint8List ad,
  }) => MeshCrypto.seal(_key(keyId)!, nonce, plaintext, ad);
  @override
  Future<Uint8List?> open(
    String keyId,
    Uint8List ciphertext, {
    required Uint8List nonce,
    required Uint8List ad,
  }) async => MeshCrypto.open(_key(keyId)!, nonce, ciphertext, ad);
  @override
  Future<Uint8List?> ackMac(String keyId, int ackedMsgId) async =>
      MeshCrypto.ackMac(_key(keyId)!, ackedMsgId);
  @override
  Future<Uint8List?> photoKey(String keyId, Uint8List keySalt) async => null;
  @override
  Future<({Uint8List box, Uint8List seal})?> netKeys(String keyId) async =>
      null;
  @override
  Future<Uint8List?> imageKey(String keyId, Uint8List keySalt) async {
    final k = _key(keyId);
    return k == null ? null : MeshCrypto.imageKey(k, keySalt);
  }

  @override
  Future<Uint8List?> roomAckMac(
    String keyId,
    int acker,
    int src,
    int msgId,
  ) async {
    final k = _key(keyId);
    return k == null ? null : MeshCrypto.roomAckMac(k, acker, src, msgId);
  }

  @override
  Future<Uint8List?> imageReqMac(
    String keyId,
    int imgId,
    Uint8List bitmap,
  ) async {
    final k = _key(keyId);
    return k == null ? null : MeshCrypto.imageReqMac(k, imgId, bitmap);
  }
}

/// One phone + its board. The board sends one frame at a time and leaves a
/// text slot between image frames (PROTOCOL.md §6.2); each frame is lost on
/// the way with probability [loss].
class Side {
  Side(
    this.name,
    this.node,
    this.user,
    this.peerUser,
    Uint8List dmKey, {
    required this.async,
    required this.rng,
    required this.loss,
    required this.airtimeMs,
  }) {
    transfers = ImageTransfers(
      cipher: TestCipher(peerUser, dmKey),
      send: _onSend,
      myUserId: () => user,
      now: () => DateTime(2026).add(async.elapsed),
      random: Random(rng.nextInt(1 << 30)),
    );
    transfers.onStatus(
      BleStatus(
        queueDepth: 0,
        imgQueued: 0,
        radio: 1,
        airRate: 2,
        maxFrame: 200,
        airtimeMs: airtimeMs,
      ),
    );
  }

  final String name;
  final int node, user, peerUser;
  final FakeAsync async;
  final Random rng;
  double loss;
  final int airtimeMs;
  late final ImageTransfers transfers;
  late Side other;
  Duration boardFree = Duration.zero;
  int framesSent = 0, framesLost = 0;

  Duration get frameTime => Duration(milliseconds: airtimeMs + 250);

  Future<void> _onSend(BleSend s) async {
    final start = async.elapsed > boardFree ? async.elapsed : boardFree;
    final done = start + frameTime;
    boardFree = ImageFrameType.contains(s.type) ? done + frameTime : done;
    final lost = rng.nextDouble() < loss;
    framesSent++;
    if (lost) framesLost++;
    final raw = Frame(
      type: s.type,
      ttl: s.ttl,
      src: node,
      dst: s.dst,
      msgId: s.msgId,
      payload: s.payload,
    ).encode();
    Future.delayed(done - async.elapsed, () {
      transfers.onTxDone(BleTxDone(msgId: s.msgId, status: TxStatus.sent));
      if (lost) return;
      final f = Frame.decode(raw);
      if (f.type == FrameType.imgChunk) other.transfers.onChunk(f);
      if (f.type == FrameType.imgReq) other.transfers.onRequest(f);
    });
  }
}

Uint8List randomImage(int n, Random r) =>
    Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));

/// Runs one transfer. Returns (bob's image, time from tap to done, alice, bob).
(IncomingImage, Duration, Side, Side) runTransfer({
  required int seed,
  required double loss,
  required int airtimeMs,
  int size = thumbnailBudget,
}) {
  late (IncomingImage, Duration, Side, Side) result;
  fakeAsync((async) {
    final rng = Random(seed);
    final dmKey = randomImage(32, rng);
    final alice = Side(
      'alice',
      aliceNode,
      aliceUser,
      bobUser,
      dmKey,
      async: async,
      rng: rng,
      loss: loss,
      airtimeMs: airtimeMs,
    );
    final bob = Side(
      'bob',
      bobNode,
      bobUser,
      aliceUser,
      dmKey,
      async: async,
      rng: rng,
      loss: loss,
      airtimeMs: airtimeMs,
    );
    alice.other = bob;
    bob.other = alice;
    final image = randomImage(size, rng);
    Duration? doneAt;
    bob.transfers.onIncomingChanged = (img) {
      // "Incomplete" isn't the end: a late piece can still finish it.
      if (img.state == IncomingImageState.complete) doneAt ??= async.elapsed;
    };

    ImageOfferInner? offer;
    alice.transfers
        .newOffer(
          thumb: Thumbnail(bytes: image, width: 64, height: 48),
          peerUserId: bobUser,
          peerNodeId: bobNode,
          offerMsgId: 0x1234,
          sentAt: 0,
        )
        .then((o) => offer = o);
    async.flushMicrotasks();
    // The offer itself travels as a DM (ACKed and retried by ChatService),
    // so here it simply arrives.
    IncomingImage? img;
    bob.transfers
        .onOffer(
          peerUserId: aliceUser,
          peerNodeId: aliceNode,
          offerMsgId: 0x1234,
          offer: offer!,
        )
        .then((i) => img = i);
    async.flushMicrotasks();
    final tapAt = async.elapsed;
    bob.transfers.load(aliceUser, 0x1234);
    async.elapse(const Duration(minutes: 3));
    expect(img!.state, isNot(IncomingImageState.loading));
    if (img!.state == IncomingImageState.complete) expect(img!.bytes, image);
    result = (img!, (doneAt ?? async.elapsed) - tapAt, alice, bob);
    alice.transfers.dispose();
    bob.transfers.dispose();
  });
  return result;
}

void main() {
  // The owner's acceptance test: random drops at 0 / 10 / 30 % must still
  // complete within the 2-minute window (DECISIONS #67).
  for (final (rateName, airtime) in [('9.6 kbps', 196), ('2.4 kbps', 696)]) {
    for (final loss in [0.0, 0.1, 0.3]) {
      test('900 B thumbnail at $rateName, ${(loss * 100).round()}% loss, '
          '20 runs', () {
        var complete = 0;
        final times = <int>[];
        var maxFrames = 0;
        for (var seed = 1; seed <= 20; seed++) {
          final (img, took, alice, bob) = runTransfer(
            seed: seed,
            loss: loss,
            airtimeMs: airtime,
          );
          if (img.state == IncomingImageState.complete) {
            complete++;
            times.add(took.inMilliseconds);
            expect(took, lessThanOrEqualTo(const Duration(minutes: 2)));
          }
          maxFrames = max(maxFrames, alice.framesSent);
        }
        times.sort();
        // ignore: avoid_print
        print(
          '$rateName loss ${(loss * 100).round()}%: $complete/20 complete, '
          'median ${times.isEmpty ? '-' : times[times.length ~/ 2]} ms, '
          'worst ${times.isEmpty ? '-' : times.last} ms, '
          'most chunk frames from sender $maxFrames',
        );
        expect(complete, 20);
        if (loss == 0) expect(maxFrames, 5); // exactly the 5 chunk frames
      });
    }
  }

  test('3 KB tier (19 chunks) also completes at 10% loss', () {
    for (var seed = 1; seed <= 5; seed++) {
      final (img, _, _, _) = runTransfer(
        seed: seed,
        loss: 0.1,
        airtimeMs: 196,
        size: 3072,
      );
      expect(img.state, IncomingImageState.complete);
      expect(img.chunks, 19);
    }
  });

  test('total loss gives "incomplete" after 2 minutes, then a tap resumes', () {
    fakeAsync((async) {
      final rng = Random(5);
      final dmKey = randomImage(32, rng);
      final alice = Side(
        'alice',
        aliceNode,
        aliceUser,
        bobUser,
        dmKey,
        async: async,
        rng: rng,
        loss: 1.0,
        airtimeMs: 196,
      );
      final bob = Side(
        'bob',
        bobNode,
        bobUser,
        aliceUser,
        dmKey,
        async: async,
        rng: rng,
        loss: 1.0,
        airtimeMs: 196,
      );
      alice.other = bob;
      bob.other = alice;
      final image = randomImage(600, rng);
      ImageOfferInner? offer;
      alice.transfers
          .newOffer(
            thumb: Thumbnail(bytes: image, width: 10, height: 10),
            peerUserId: bobUser,
            peerNodeId: bobNode,
            offerMsgId: 7,
            sentAt: 0,
          )
          .then((o) => offer = o);
      async.flushMicrotasks();
      bob.transfers.onOffer(
        peerUserId: aliceUser,
        peerNodeId: aliceNode,
        offerMsgId: 7,
        offer: offer!,
      );
      async.flushMicrotasks();
      final img = bob.transfers.incoming(aliceUser, 7)!;
      expect(img.state, IncomingImageState.offered);
      bob.transfers.load(aliceUser, 7);
      async.elapse(const Duration(seconds: 119));
      expect(img.state, IncomingImageState.loading);
      expect(img.requestsSent, greaterThan(3)); // kept asking
      async.elapse(const Duration(seconds: 2));
      expect(img.state, IncomingImageState.incomplete);
      final asked = bob.framesSent;
      async.elapse(const Duration(minutes: 5));
      expect(bob.framesSent, asked); // stopped asking

      // The link comes back; the user taps again.
      alice.loss = 0;
      bob.loss = 0;
      bob.transfers.load(aliceUser, 7);
      async.elapse(const Duration(seconds: 30));
      expect(img.state, IncomingImageState.complete);
      expect(img.bytes, image);
      // The "done" request reached Alice: she forgot the image.
      expect(alice.transfers.outgoing(bobUser, 7), isNull);
      alice.transfers.dispose();
      bob.transfers.dispose();
    });
  });

  test('a request with a bad MAC or for someone else is ignored', () {
    fakeAsync((async) {
      final rng = Random(9);
      final dmKey = randomImage(32, rng);
      final alice = Side(
        'alice',
        aliceNode,
        aliceUser,
        bobUser,
        dmKey,
        async: async,
        rng: rng,
        loss: 0,
        airtimeMs: 196,
      );
      alice.transfers.newOffer(
        thumb: Thumbnail(bytes: randomImage(500, rng), width: 8, height: 8),
        peerUserId: bobUser,
        peerNodeId: bobNode,
        offerMsgId: 1,
        sentAt: 0,
      );
      async.flushMicrotasks();
      final o = alice.transfers.outgoing(bobUser, 1)!;
      Frame req(int toUser, List<int> mac) => Frame(
        type: FrameType.imgReq,
        ttl: 3,
        src: 0x6666,
        dst: aliceNode,
        msgId: 5,
        payload: ImgReqPayload(
          toUser: toUser,
          imgId: o.imgId,
          bitmap: imageBitmap([1, 2], o.chunks),
          mac: Uint8List.fromList(mac),
        ).encode(),
      );
      alice.transfers.onRequest(req(aliceUser, List.filled(8, 0)));
      alice.transfers.onRequest(req(0x12345678, List.filled(8, 0)));
      async.elapse(const Duration(seconds: 10));
      expect(alice.framesSent, 0);
      alice.transfers.dispose();
    });
  });

  test('a full board queue makes the sender back off and retry', () {
    fakeAsync((async) {
      final sent = <BleSend>[];
      final rng = Random(3);
      final dmKey = randomImage(32, rng);
      final t = ImageTransfers(
        cipher: TestCipher(bobUser, dmKey),
        send: (s) async => sent.add(s),
        myUserId: () => aliceUser,
        now: () => DateTime(2026).add(async.elapsed),
        random: rng,
      );
      t.newOffer(
        thumb: Thumbnail(bytes: randomImage(700, rng), width: 8, height: 8),
        peerUserId: bobUser,
        peerNodeId: bobNode,
        offerMsgId: 1,
        sentAt: 0,
      );
      async.flushMicrotasks();
      final o = t.outgoing(bobUser, 1)!;
      final bm = imageBitmap([1, 2, 3, 4], o.chunks);
      MeshCrypto.imageReqMac(dmKey, o.imgId, bm).then((mac) {
        t.onRequest(
          Frame(
            type: FrameType.imgReq,
            ttl: 3,
            src: bobNode,
            dst: aliceNode,
            msgId: 9,
            payload: ImgReqPayload(
              toUser: aliceUser,
              imgId: o.imgId,
              bitmap: bm,
              mac: mac,
            ).encode(),
          ),
        );
      });
      async.flushMicrotasks();
      expect(sent.length, 2); // at most 2 in flight
      // The board refuses the first one: it's queued again, not lost.
      t.onTxDone(BleTxDone(msgId: sent[0].msgId, status: TxStatus.queueFull));
      expect(sent.length, 2);
      async.elapse(const Duration(seconds: 1));
      expect(sent.length, 3);
      expect(ImgChunkPayload.decode(sent[2].payload).idx, 1);
      // Every chunk eventually goes out once TX_DONEs come back.
      for (var i = 1; i < 10 && sent.length < 5; i++) {
        t.onTxDone(BleTxDone(msgId: sent.last.msgId, status: TxStatus.sent));
        t.onTxDone(
          BleTxDone(msgId: sent[sent.length - 2].msgId, status: TxStatus.sent),
        );
      }
      final idx = sent
          .map((s) => ImgChunkPayload.decode(s.payload).idx)
          .toSet();
      expect(idx, {1, 2, 3, 4});
      t.dispose();
    });
  });

  test('the sender forgets an image 10 minutes after the last request', () {
    fakeAsync((async) {
      final rng = Random(4);
      final t = ImageTransfers(
        cipher: TestCipher(bobUser, randomImage(32, rng)),
        send: (_) async {},
        myUserId: () => aliceUser,
        now: () => DateTime(2026).add(async.elapsed),
        random: rng,
      );
      t.newOffer(
        thumb: Thumbnail(bytes: randomImage(500, rng), width: 8, height: 8),
        peerUserId: bobUser,
        peerNodeId: bobNode,
        offerMsgId: 1,
        sentAt: 0,
      );
      async.elapse(const Duration(minutes: 9));
      expect(t.outgoing(bobUser, 1), isNotNull);
      async.elapse(const Duration(minutes: 2));
      expect(t.outgoing(bobUser, 1), isNull);
      t.dispose();
    });
  });

  test('a tiny image arrives whole inside the offer', () {
    fakeAsync((async) {
      final rng = Random(6);
      final dmKey = randomImage(32, rng);
      final sent = <BleSend>[];
      ImageTransfers mk(int me, int peer) => ImageTransfers(
        cipher: TestCipher(peer, dmKey),
        send: (s) async => sent.add(s),
        myUserId: () => me,
        now: () => DateTime(2026).add(async.elapsed),
        random: rng,
      );
      final a = mk(aliceUser, bobUser), b = mk(bobUser, aliceUser);
      final image = randomImage(100, rng);
      ImageOfferInner? offer;
      a
          .newOffer(
            thumb: Thumbnail(bytes: image, width: 4, height: 4),
            peerUserId: bobUser,
            peerNodeId: bobNode,
            offerMsgId: 2,
            sentAt: 0,
          )
          .then((o) => offer = o);
      async.flushMicrotasks();
      expect(offer!.chunks, 1);
      b.onOffer(
        peerUserId: aliceUser,
        peerNodeId: aliceNode,
        offerMsgId: 2,
        offer: offer!,
      );
      async.flushMicrotasks();
      final img = b.incoming(aliceUser, 2)!;
      expect(img.state, IncomingImageState.complete);
      expect(img.bytes, image);
      expect(sent, isEmpty); // nothing to ask for, no "done" needed
      a.dispose();
      b.dispose();
    });
  });
}
