// Attacks from the security review (docs/DECISIONS.md #108-#111): what a
// stranger with a radio, or a member of a group, can send. Each frame here is
// one they could really make or record.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/chat/room_invite.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/crypto/verify_code.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/storage/sqlite_chat_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'chat_service_test.dart' show Harness;

const adaBoard = 0x0ADA;
const evilBoard = 0x0BAD;
const crew = 'room:#crew';
const here = GeoPoint(51.5, -0.12);

/// Someone with their own keys, sending whatever they like to [h].
class Person {
  Person(this.h, this.id, this.signKey, {Identity? signer})
    : signer = signer ?? id;
  final Harness h;
  final Identity id;

  /// Whose signature goes on it: a liar can use their own.
  final Identity signer;
  final Uint8List signKey;
  static int _msg = 5000;

  int get now => h.link.now().millisecondsSinceEpoch ~/ 1000;

  T _wait<T>(FakeAsync fake, Future<T> f) {
    late T out;
    f.then((v) => out = v);
    fake.flushMicrotasks();
    return out;
  }

  Frame _frame(int type, Uint8List payload, int src, int dst) => Frame(
    type: type,
    ttl: 2,
    src: src,
    dst: dst,
    msgId: _msg++,
    payload: payload,
  );

  Frame announce(
    FakeAsync fake, {
    String name = 'Ada',
    int board = adaBoard,
    int? src,
    bool signed = true,
    int? at,
  }) {
    AnnounceProof? proof;
    if (signed) {
      final part = AnnouncePayload.signedPart(
        publicKey: id.publicKey,
        signKey: signKey,
        at: at ?? now,
        node: board,
        nickname: name,
      );
      proof = AnnounceProof(
        signKey: signKey,
        at: at ?? now,
        node: board,
        signature: _wait(fake, signer.sign(part)),
      );
    }
    return _frame(
      FrameType.announce,
      AnnouncePayload(
        publicKey: id.publicKey,
        nickname: name,
        proof: proof,
      ).encode(),
      src ?? board,
      broadcastId,
    );
  }

  Frame _sealed(
    FakeAsync fake,
    Uint8List key,
    Uint8List plain,
    int src,
    int dst,
    Uint8List Function(Uint8List nonce, Uint8List ct) payload,
    int type,
  ) {
    final nonce = Uint8List(nonceLength)..[0] = _msg & 0xFF;
    final f = _frame(
      type,
      payload(nonce, Uint8List(plain.length + macTagLength)),
      src,
      dst,
    );
    final ct = _wait(
      fake,
      MeshCrypto.seal(key, nonce, plain, f.associatedData()),
    );
    return Frame(
      type: type,
      ttl: f.ttl,
      src: src,
      dst: dst,
      msgId: f.msgId,
      payload: payload(nonce, ct),
    );
  }

  Frame room(
    FakeAsync fake,
    InnerPlaintext inner, {
    String conv = ChatService.meshRoomId,
    int src = adaBoard,
    bool sign = false,
  }) {
    final c = h.store.conversation(conv)!;
    final key = h.keys.room(c.title)!;
    var plain = inner.encode();
    if (sign) {
      final part = InnerPlaintext.signedPart(MeshCrypto.sha256(key), plain);
      plain = InnerPlaintext.withSignature(
        plain,
        _wait(fake, signer.sign(part)),
      );
    }
    return _sealed(
      fake,
      key,
      plain,
      src,
      broadcastId,
      (n, ct) => RoomMsgPayload(
        roomTag: c.roomTag!,
        nonce: n,
        ciphertext: ct,
      ).encode(),
      FrameType.roomMsg,
    );
  }

  Frame dm(FakeAsync fake, InnerPlaintext inner, {int src = adaBoard}) {
    final me = h.identity;
    final key = _wait(
      fake,
      MeshCrypto.dmKey(id.privateKey, me.publicKey, id.userId, me.userId),
    );
    return _sealed(
      fake,
      key,
      inner.encode(),
      src,
      h.link.nodeInfo!.nodeId,
      (n, ct) =>
          DmPayload(toUser: me.userId, nonce: n, ciphertext: ct).encode(),
      FrameType.dm,
    );
  }

  InnerPlaintext text(String t) =>
      InnerPlaintext(sender: id.userId, sentAt: now, text: t);

  InnerPlaintext sos({bool active = true, String note = ''}) =>
      InnerPlaintext.sos(
        sender: id.userId,
        sentAt: now,
        sos: SosBody(latE7: here.latE7, lonE7: here.lonE7, active: active),
        note: note,
      );

  InnerPlaintext live(double northM) {
    final p = Geo.offset(here, northM: northM);
    return InnerPlaintext.location(
      sender: id.userId,
      sentAt: now,
      location: LocationBody(
        latE7: p.latE7,
        lonE7: p.lonE7,
        mode: LocationMode.live,
        minutesLeft: 60,
      ),
    );
  }
}

void main() {
  late DemoWorld world;
  late Identity me, adaId, evilId;
  final signKeys = <Identity, Uint8List>{};

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    Future<Identity> who(int seed) =>
        IdentityStore(MemorySecretStore()).loadOrCreate(random: Random(seed));
    me = await who(9);
    adaId = await who(20);
    evilId = await who(21);
    for (final i in [me, adaId, evilId]) {
      signKeys[i] = await i.signKey();
    }
    await MeshCrypto.roomKey('#crew', 'backstage');
    await MeshCrypto.roomKey('#crew', 'other');
    await MeshCrypto.roomKey('#open', '');
  });

  void attack(
    String name,
    void Function(FakeAsync fake, Harness h, Person ada, Person evil) body,
  ) => test(name, () {
    fakeAsync((fake) {
      final h = Harness(fake, world, me)..connect(fake);
      body(
        fake,
        h,
        Person(h, adaId, signKeys[adaId]!),
        Person(h, evilId, signKeys[evilId]!),
      );
    });
  });

  /// A recording sent again. An ANNOUNCE isn't sealed, so a new msg_id gets it
  /// past the filters for copies. The rest only opens as it was sent.
  Frame reframed(Frame f, {int? src}) => f.type != FrameType.announce
      ? f
      : Frame(
          type: f.type,
          ttl: 3,
          src: src ?? f.src,
          dst: f.dst,
          msgId: Person._msg++,
          payload: f.payload,
        );

  void hear(FakeAsync fake, Harness h, Frame f) {
    h.link.hearFrame(f);
    fake.elapse(const Duration(seconds: 1));
  }

  Peer peerOf(Harness h, Person p) => h.store.peer(p.id.userId)!;

  group('announces', () {
    attack('ours are signed on connecting, then one in three', (fake, h, _, _) {
      bool signed(int i) =>
          AnnouncePayload.decode(
            h.link.sent
                .where((s) => s.type == FrameType.announce)
                .elementAt(i)
                .payload,
          ).proof !=
          null;
      expect(signed(0), isTrue);
      h.link.sent.clear();
      fake.elapse(const Duration(hours: 3));
      final n = h.link.sent.where((s) => s.type == FrameType.announce).length;
      final count = [for (var i = 0; i < n; i++) signed(i)].where((x) => x);
      expect(n, greaterThan(8));
      expect(count.length / n, closeTo(1 / 3, 0.15));
    });

    attack('sent on from another board, one changes nothing', (
      fake,
      h,
      ada,
      _,
    ) {
      final real = ada.announce(fake);
      hear(fake, h, real);
      expect(peerOf(h, ada).nodeId, adaBoard);
      final seen = peerOf(h, ada).lastSeen;
      fake.elapse(const Duration(minutes: 1));
      // As it was, and in the short form with another name.
      hear(fake, h, reframed(real, src: evilBoard));
      hear(
        fake,
        h,
        ada.announce(fake, name: 'Bob', src: evilBoard, signed: false),
      );
      expect(peerOf(h, ada).lastSeen, seen);
      hear(fake, h, ada.announce(fake, name: 'Bob', signed: false));
      expect(peerOf(h, ada).nodeId, adaBoard);
      expect(peerOf(h, ada).nickname, 'Ada');
    });

    attack('a contact without a signing key keeps name and board', (
      fake,
      h,
      ada,
      _,
    ) {
      hear(fake, h, ada.announce(fake, signed: false));
      h.store.setVerified(ada.id.userId, true);
      hear(
        fake,
        h,
        ada.announce(fake, name: 'Bob', src: evilBoard, signed: false),
      );
      hear(fake, h, ada.announce(fake, name: 'Bob', signed: false));
      expect(peerOf(h, ada).nodeId, adaBoard);
      expect(peerOf(h, ada).nickname, 'Ada');
    });

    attack('signed ones change name and board; recordings do not', (
      fake,
      h,
      ada,
      evil,
    ) {
      final old = ada.announce(fake);
      hear(fake, h, old);
      fake.elapse(const Duration(minutes: 20));
      hear(fake, h, ada.announce(fake, name: 'Ada B', board: 0x0ADB));
      expect(peerOf(h, ada).nickname, 'Ada B');
      expect(peerOf(h, ada).nodeId, 0x0ADB);
      fake.elapse(const Duration(minutes: 20)); // the board forgot it
      hear(fake, h, reframed(old));
      expect(peerOf(h, ada).nickname, 'Ada B');
      expect(peerOf(h, ada).nodeId, 0x0ADB);
      // Ada's key with somebody else's signature.
      final fakeOne = Person(
        h,
        adaId,
        evil.signKey,
      ).announce(fake, name: 'Evil', board: evilBoard);
      hear(fake, h, fakeOne);
      expect(peerOf(h, ada).nickname, 'Ada B');
      // Ada's newest one with only the name changed.
      final good = AnnouncePayload.decode(
        ada.announce(fake, name: 'Ada B', board: 0x0ADB).payload,
      );
      final changed = AnnouncePayload(
        publicKey: good.publicKey,
        nickname: 'Evil',
        proof: good.proof,
      ).encode();
      hear(
        fake,
        h,
        Frame(
          type: FrameType.announce,
          ttl: 2,
          src: 0x0ADB,
          dst: broadcastId,
          msgId: 77,
          payload: changed,
        ),
      );
      expect(peerOf(h, ada).nickname, 'Ada B');
    });

    attack('a scanned code decides whose signing key it is', (fake, h, ada, _) {
      hear(fake, h, ada.announce(fake));
      peerOf(h, ada).signKey = Uint8List(32); // somebody got in first
      final code = VerifyCode.encode(
        ada.id.publicKey,
        signKey: ada.signKey,
        profileCode: Uint8List(8),
      );
      // Not by itself: a code isn't signed, so anybody can make one.
      expect(h.service.verifyScanned(code), VerifyOutcome.otherSignKey);
      expect(peerOf(h, ada).signKey, Uint8List(32));
      expect(peerOf(h, ada).verified, isFalse);
      expect(
        h.service.verifyScanned(code, replaceSignKey: true),
        VerifyOutcome.verified,
      );
      expect(peerOf(h, ada).signKey, ada.signKey);
      expect(h.service.verifyScanned(code), VerifyOutcome.alreadyContact);
    });

    attack('a forged code changes no signing key without asking', (
      fake,
      h,
      ada,
      evil,
    ) {
      String code(Uint8List signKey) => VerifyCode.encode(
        ada.id.publicKey,
        signKey: signKey,
        profileCode: Uint8List(8),
      );
      // Before we heard her, too.
      expect(
        h.service.verifyScanned(code(ada.signKey)),
        VerifyOutcome.savedForLater,
      );
      expect(
        h.service.verifyScanned(code(evil.signKey)),
        VerifyOutcome.otherSignKey,
      );
      hear(fake, h, ada.announce(fake));
      expect(peerOf(h, ada).signKey, ada.signKey);
      final before = peerOf(h, ada).profileCode;
      expect(
        h.service.verifyScanned(code(evil.signKey)),
        VerifyOutcome.otherSignKey,
      );
      expect(peerOf(h, ada).signKey, ada.signKey);
      expect(peerOf(h, ada).profileCode, before);
    });

    attack('a second signing key for a contact is reported, once', (
      fake,
      h,
      ada,
      evil,
    ) {
      final liar = Person(h, adaId, evil.signKey, signer: evilId);
      hear(fake, h, ada.announce(fake));
      hear(fake, h, liar.announce(fake, name: 'Eva', board: evilBoard));
      expect(h.store.hasKeyDoubt(ada.id.userId), isFalse, reason: 'a stranger');
      h.store.setVerified(ada.id.userId, true);
      for (var i = 0; i < 2; i++) {
        hear(fake, h, liar.announce(fake, name: 'Eva', board: evilBoard));
      }
      expect(h.store.hasKeyDoubt(ada.id.userId), isTrue);
      expect(
        h.events.where((e) => e.kind == ChatEventKind.keyChanged),
        hasLength(1),
      );
      expect(peerOf(h, ada).signKey, ada.signKey);
      expect(peerOf(h, ada).nickname, 'Ada');
      expect(peerOf(h, ada).nodeId, adaBoard);
      h.store.dismissKeyDoubt(ada.id.userId);
      hear(fake, h, liar.announce(fake, name: 'Eva', board: evilBoard));
      expect(h.store.hasKeyDoubt(ada.id.userId), isFalse);
    });

    attack('thousands of made-up people do not fill the phone', (
      fake,
      h,
      ada,
      _,
    ) {
      hear(fake, h, ada.announce(fake));
      h.store.setVerified(ada.id.userId, true);
      for (var i = 0; i < 400; i++) {
        final key = Uint8List(32)..buffer.asByteData().setUint32(0, i + 1);
        h.link.hearFrame(
          Frame(
            type: FrameType.announce,
            ttl: 2,
            src: 0x4000 + i,
            dst: broadcastId,
            msgId: 90000 + i,
            payload: AnnouncePayload(publicKey: key, nickname: 'x$i').encode(),
          ),
        );
      }
      fake.elapse(const Duration(seconds: 1));
      expect(h.store.peers.length, lessThan(210));
      expect(h.store.peer(ada.id.userId), isNotNull);
    });
  });

  group('direct messages', () {
    attack('from a new board: read, answered there, and remembered', (
      fake,
      h,
      ada,
      _,
    ) {
      hear(fake, h, ada.announce(fake));
      fake.elapse(const Duration(minutes: 1));
      hear(fake, h, ada.dm(fake, ada.text('one')));
      final missed = ada.dm(fake, ada.text('missed'));
      fake.elapse(const Duration(minutes: 1));
      h.link.sent.clear();
      hear(fake, h, ada.dm(fake, ada.text('two'), src: 0x0ADB));
      final dm = h.store.conversation('dm:${ada.id.userId}')!;
      expect(dm.messages.map((m) => m.text), ['one', 'two']);
      expect(
        h.link.sent.where((s) => s.type == FrameType.dmAck).single.dst,
        0x0ADB,
      );
      expect(peerOf(h, ada).nodeId, 0x0ADB);
      hear(fake, h, missed); // sent before that: doesn't move them back
      expect(peerOf(h, ada).nodeId, 0x0ADB);
    });

    attack('an old live position sent again does not move them', (
      fake,
      h,
      ada,
      _,
    ) {
      hear(fake, h, ada.announce(fake));
      final old = ada.dm(fake, ada.live(0));
      hear(fake, h, old);
      final second = ada.dm(fake, ada.live(300));
      fake.elapse(const Duration(minutes: 15));
      hear(fake, h, ada.dm(fake, ada.live(900)));
      hear(fake, h, old);
      hear(fake, h, second); // one we had missed
      final l = h.store.locationOf(ada.id.userId)!.location;
      expect(Geo.distanceM(here, l.point!), closeTo(900, 1));
    });

    attack('a recorded position never looks new', (fake, h, ada, _) {
      hear(fake, h, ada.announce(fake));
      final missed = ada.dm(fake, ada.live(300));
      final then = h.link.now();
      fake.elapse(const Duration(minutes: 40));
      hear(fake, h, missed);
      final l = h.store.locationOf(ada.id.userId)!.location;
      expect(l.updatedAt.difference(then).inSeconds.abs(), lessThan(3));
    });
  });

  group('SOS', () {
    attack('"I\'m safe" from someone else changes nothing', (
      fake,
      h,
      ada,
      evil,
    ) {
      hear(fake, h, ada.announce(fake));
      hear(fake, h, ada.room(fake, ada.sos(), sign: true));
      SharedLocation sos() => h.store.activeSos.single.location;
      expect(sos().proof, SosProof.confirmed);
      fake.elapse(const Duration(seconds: 5));
      final safe = ada.sos(active: false);
      hear(fake, h, evil.room(fake, safe, src: evilBoard));
      hear(fake, h, evil.room(fake, safe, src: evilBoard, sign: true));
      hear(fake, h, evil.room(fake, ada.sos(note: 'other place')));
      expect(sos().note, isEmpty);
      fake.elapse(const Duration(seconds: 5));
      hear(fake, h, ada.room(fake, ada.sos(active: false), sign: true));
      expect(h.store.activeSos, isEmpty);
    });

    attack('someone who announced as Ada first cannot hide her SOS', (
      fake,
      h,
      ada,
      evil,
    ) {
      final liar = Person(h, adaId, evil.signKey, signer: evilId);
      List<SosProof> on() => [
        for (final p in h.store.activeSos) p.location.proof,
      ];
      hear(fake, h, liar.announce(fake, board: evilBoard));
      hear(fake, h, liar.room(fake, liar.sos(), src: evilBoard, sign: true));
      expect(on(), [SosProof.confirmed]);
      h.store.acknowledgeSos(h.store.activeSos.single.message.msgId);

      // The real Ada: her SOS, and the announce that goes out with it.
      hear(fake, h, ada.room(fake, ada.sos(note: 'real'), sign: true));
      hear(fake, h, ada.announce(fake));
      expect(on(), unorderedEquals([SosProof.confirmed, SosProof.disputed]));
      final real = h.store.unacknowledgedSos.single;
      expect(real.location.note, 'real');

      // The liar, or anybody without a key, can't end or move hers.
      hear(
        fake,
        h,
        liar.room(
          fake,
          liar.sos(active: false),
          src: evilBoard,
          sign: true,
        ),
      );
      hear(fake, h, evil.room(fake, ada.sos(active: false), src: evilBoard));
      expect(on(), [SosProof.disputed]);
      expect(h.store.activeSos.single.location.note, 'real');
      // Repeats update it; no second alarm.
      hear(fake, h, ada.room(fake, ada.sos(note: 'gate C'), sign: true));
      expect(h.store.activeSos.single.location.note, 'gate C');

      // Her code settles it, also for the one that is on.
      final code = VerifyCode.encode(
        ada.id.publicKey,
        signKey: ada.signKey,
        profileCode: Uint8List(8),
      );
      h.service.verifyScanned(code, replaceSignKey: true);
      expect(on(), [SosProof.confirmed]);
      hear(fake, h, ada.room(fake, ada.sos(active: false), sign: true));
      expect(on(), isEmpty);
    });

    attack('scanning a code never confirms what a third key signed', (
      fake,
      h,
      ada,
      evil,
    ) {
      final liar = Person(h, ada.id, evil.signKey, signer: evil.id);
      hear(fake, h, ada.announce(fake));
      hear(fake, h, liar.announce(fake, board: evilBoard));
      hear(fake, h, liar.room(fake, liar.sos(), src: evilBoard, sign: true));
      expect(h.store.activeSos.single.location.proof, SosProof.disputed);
      // The scan shows a key that signed neither.
      final code = VerifyCode.encode(
        ada.id.publicKey,
        signKey: signKeys[me]!,
        profileCode: Uint8List(8),
      );
      h.store.addRivalKey(ada.id.userId, signKeys[me]!);
      h.service.verifyScanned(code, replaceSignKey: true);
      expect(h.store.activeSos.single.location.proof, SosProof.disputed);
    });

    attack('a third key cannot end a disputed SOS', (fake, h, ada, evil) {
      final second = Person(h, ada.id, evil.signKey, signer: evil.id);
      final third = Person(h, ada.id, signKeys[me]!, signer: me);
      hear(fake, h, ada.announce(fake));
      hear(fake, h, second.announce(fake, board: evilBoard));
      hear(fake, h, second.room(fake, second.sos(), src: evilBoard, sign: true));
      hear(fake, h, third.announce(fake, board: evilBoard));
      hear(
        fake,
        h,
        third.room(fake, third.sos(active: false), src: evilBoard, sign: true),
      );
      expect(h.store.activeSos.single.location.proof, SosProof.disputed);
      // Nor take it over: its own is another one.
      hear(fake, h, third.room(fake, third.sos(), src: evilBoard, sign: true));
      expect(h.store.activeSos, hasLength(2));
      final saved = h.store.activeSos.map(
        (p) => SharedLocation.fromJson(p.location.toJson())!.signedBy,
      );
      expect(saved, unorderedEquals([evil.signKey, signKeys[me]]));
    });

    attack('a copy from the second a disputed SOS ended stays quiet', (
      fake,
      h,
      ada,
      evil,
    ) {
      final second = Person(h, ada.id, evil.signKey, signer: evil.id);
      hear(fake, h, ada.announce(fake));
      hear(fake, h, second.announce(fake, board: evilBoard));
      // Made in the same second.
      Frame made({required bool on}) => second.room(
        fake,
        second.sos(active: on),
        src: evilBoard,
        sign: true,
      );
      final start = made(on: true), end = made(on: false);
      hear(fake, h, start);
      hear(fake, h, end);
      hear(fake, h, evil.room(fake, ada.sos(), src: evilBoard));
      h.store.acknowledgeSos(h.store.activeSos.single.message.msgId);
      hear(fake, h, reframed(start));
      expect(h.store.unacknowledgedSos, isEmpty);
      expect(h.store.activeSos.single.location.proof, SosProof.none);
    });

    attack('an unsigned copy does not keep a disputed SOS on', (
      fake,
      h,
      ada,
      evil,
    ) {
      final second = Person(h, ada.id, evil.signKey, signer: evil.id);
      hear(fake, h, ada.announce(fake));
      hear(fake, h, second.announce(fake, board: evilBoard));
      hear(fake, h, second.room(fake, second.sos(), src: evilBoard, sign: true));
      hear(fake, h, evil.room(fake, ada.sos(), src: evilBoard));
      expect(h.store.activeSos, hasLength(2));
      hear(
        fake,
        h,
        second.room(
          fake,
          second.sos(active: false),
          src: evilBoard,
          sign: true,
        ),
      );
      expect(
        h.store.activeSos.map((p) => p.location.proof),
        [SosProof.none],
      );
    });

    attack('before we know their key, "I\'m safe" waits for proof', (
      fake,
      h,
      ada,
      evil,
    ) {
      hear(fake, h, ada.room(fake, ada.sos(), sign: true));
      SharedLocation sos() => h.store.activeSos.single.location;
      expect(sos().proof, SosProof.unknown);
      expect(h.store.unacknowledgedSos, hasLength(1), reason: 'it does alarm');
      fake.elapse(const Duration(seconds: 5));
      hear(fake, h, evil.room(fake, ada.sos(active: false), src: evilBoard));
      expect(sos().safeClaimed, isTrue);
      // The real one, and then their announce: now it counts.
      hear(fake, h, ada.room(fake, ada.sos(active: false), sign: true));
      expect(h.store.activeSos, hasLength(1));
      hear(fake, h, ada.announce(fake));
      expect(h.store.activeSos, isEmpty);
    });

    attack('their announce right after the SOS confirms it', (fake, h, ada, _) {
      hear(fake, h, ada.room(fake, ada.sos(), sign: true));
      hear(fake, h, ada.announce(fake));
      expect(h.store.activeSos.single.location.proof, SosProof.confirmed);
      expect(h.events.where((e) => e.kind == ChatEventKind.sos), hasLength(1));
    });

    attack('putting away a fake one does not silence the real one', (
      fake,
      h,
      ada,
      evil,
    ) {
      hear(fake, h, ada.announce(fake));
      hear(fake, h, evil.room(fake, ada.sos(), src: evilBoard));
      final fakeSos = h.store.unacknowledgedSos.single;
      expect(fakeSos.location.proof, SosProof.none);
      h.store.dismissSos(fakeSos.message.msgId);
      expect(h.store.unacknowledgedSos, isEmpty);
      fake.elapse(const Duration(seconds: 5));
      hear(fake, h, ada.room(fake, ada.sos(), sign: true));
      expect(
        h.store.unacknowledgedSos.single.location.proof,
        SosProof.confirmed,
      );
    });

    attack('a later date does not shut out the real one', (fake, h, ada, evil) {
      hear(fake, h, ada.announce(fake));
      InnerPlaintext end(int inS) => InnerPlaintext.sos(
        sender: ada.id.userId,
        sentAt: ada.now + inS,
        sos: const SosBody(active: false),
      );
      final slow = ada.room(fake, ada.sos(), sign: true);
      fake.elapse(const Duration(seconds: 5));
      hear(fake, h, evil.room(fake, end(0), src: evilBoard));
      hear(fake, h, slow); // over relays: sent before that, heard after
      expect(h.store.activeSos, hasLength(1));
      hear(fake, h, ada.room(fake, ada.sos(active: false), sign: true));
      hear(fake, h, evil.room(fake, end(86400), src: evilBoard));
      fake.elapse(const Duration(seconds: 5));
      hear(fake, h, ada.room(fake, ada.sos(), sign: true));
      expect(h.store.activeSos, hasLength(1));
    });

    attack('a recorded SOS stays over', (fake, h, ada, _) {
      hear(fake, h, ada.announce(fake));
      final recorded = ada.room(fake, ada.sos(), sign: true);
      hear(fake, h, recorded);
      fake.elapse(const Duration(minutes: 1));
      final end = ada.room(fake, ada.sos(active: false), sign: true);
      hear(fake, h, end);
      fake.elapse(const Duration(minutes: 15));
      hear(fake, h, recorded);
      expect(h.store.activeSos, isEmpty);
      // The recorded end doesn't stop the next one either.
      hear(fake, h, ada.room(fake, ada.sos(), sign: true));
      hear(fake, h, end);
      expect(h.store.activeSos, hasLength(1));
    });

    attack('a copy from the very second it ended does not start it again', (
      fake,
      h,
      ada,
      _,
    ) {
      hear(fake, h, ada.announce(fake));
      final start = ada.room(fake, ada.sos(), sign: true);
      final end = ada.room(fake, ada.sos(active: false), sign: true);
      hear(fake, h, start);
      hear(fake, h, end);
      expect(h.store.activeSos, isEmpty);
      hear(fake, h, reframed(start));
      expect(h.store.activeSos, isEmpty);
      expect(h.events.where((e) => e.kind == ChatEventKind.sos), hasLength(1));
      // One that heard the end first.
      final next = ada.room(fake, ada.sos(), sign: true);
      hear(fake, h, ada.room(fake, ada.sos(active: false), sign: true));
      hear(fake, h, next);
      expect(h.store.activeSos, isEmpty);
    });

    attack('made-up people do not make us forget what is over', (
      fake,
      h,
      ada,
      evil,
    ) {
      hear(fake, h, ada.announce(fake));
      h.service.joinRoom('crew', 'backstage');
      final recorded = ada.room(fake, ada.sos(), sign: true);
      final old = ada.room(fake, ada.live(0), conv: crew);
      hear(fake, h, recorded);
      hear(fake, h, old);
      fake.elapse(const Duration(minutes: 1));
      hear(fake, h, ada.room(fake, ada.sos(active: false), sign: true));
      hear(fake, h, ada.room(fake, ada.live(500), conv: crew));
      for (var i = 0; i < 450; i++) {
        h.link.hearFrame(
          evil.room(
            fake,
            // Only an SOS still counts in #mesh.
            InnerPlaintext.sos(
              sender: 0x1000 + i,
              sentAt: evil.now,
              sos: SosBody(latE7: here.latE7, lonE7: here.lonE7, active: true),
            ),
            src: evilBoard,
          ),
        );
        fake.flushMicrotasks();
      }
      fake.elapse(const Duration(seconds: 1));
      expect(
        h.store.conversation(ChatService.meshRoomId)!.messages.length,
        greaterThan(400),
      );
      hear(fake, h, reframed(recorded));
      hear(fake, h, reframed(old));
      expect(
        h.store.activeSos.where(
          (p) => p.message.senderUserId == ada.id.userId,
        ),
        isEmpty,
      );
      final l = h.store.liveShare(crew, ada.id.userId, h.link.now())!;
      expect(Geo.distanceM(here, l.point!), closeTo(500, 1));
    });

    attack('a signed "I\'m safe" without a time ends no dated SOS', (
      fake,
      h,
      ada,
      _,
    ) {
      hear(fake, h, ada.announce(fake));
      final old = InnerPlaintext.sos(
        sender: ada.id.userId,
        sentAt: 0,
        sos: const SosBody(active: false),
      );
      hear(fake, h, ada.room(fake, ada.sos(), sign: true));
      hear(fake, h, ada.room(fake, old, sign: true));
      expect(h.store.activeSos, hasLength(1));
    });

    test('also after closing the app', () async {
      final repo = MemoryChatRepository();
      late Frame recorded;
      fakeAsync((fake) {
        final h = Harness(fake, world, me, repo: repo)..connect(fake);
        final ada = Person(h, adaId, signKeys[adaId]!);
        hear(fake, h, ada.announce(fake));
        recorded = ada.room(fake, ada.sos(), sign: true);
        hear(fake, h, recorded);
        fake.elapse(const Duration(minutes: 1));
        hear(fake, h, ada.room(fake, ada.sos(active: false), sign: true));
      });
      final saved = await repo.load();
      fakeAsync((fake) {
        final h = Harness(fake, world, me, repo: repo);
        h.store.hydrate(saved);
        h.connect(fake);
        fake.elapse(const Duration(minutes: 20));
        hear(fake, h, recorded);
        expect(h.store.activeSos, isEmpty);
        expect(h.store.peer(adaId.userId)!.signKey, signKeys[adaId]);
      });
    });

    attack('ours is signed, and the longest note still fits', (fake, h, _, _) {
      h.link.sent.clear();
      h.service.sendSos(active: true, note: '[Medical] ${'é' * 60}');
      fake.elapse(const Duration(seconds: 1));
      final f = h.link.sent.firstWhere((s) => s.type == FrameType.roomMsg);
      expect(f.payload.length, lessThanOrEqualTo(187));
      final own = h.store.unfinishedOwnSos!.$2.location!.note;
      expect(utf8.encode(own).length, lessThanOrEqualTo(62));
      expect(own, startsWith('[Medical] é'));
      // And a signed announce with it, for whoever doesn't know our key.
      final a = h.link.sent.firstWhere((s) => s.type == FrameType.announce);
      expect(AnnouncePayload.decode(a.payload).proof, isNotNull);
    });
  });

  group('rooms', () {
    attack('a member writing as Ada from another board is marked', (
      fake,
      h,
      ada,
      evil,
    ) {
      h.service.joinRoom('crew', 'backstage');
      hear(fake, h, ada.announce(fake));
      hear(fake, h, ada.room(fake, ada.text('mine'), conv: crew));
      hear(
        fake,
        h,
        evil.room(fake, ada.text('not mine'), conv: crew, src: evilBoard),
      );
      final msgs = h.store.conversation(crew)!.messages;
      expect(msgs.map((m) => (m.text, m.otherBoard)), [
        ('mine', false),
        ('not mine', true),
      ]);
      // It can't quietly react or move her on the map.
      hear(
        fake,
        h,
        evil.room(
          fake,
          InnerPlaintext.reaction(
            sender: ada.id.userId,
            sentAt: ada.now,
            reactsTo: msgs.first.msgId,
            reaction: 3,
          ),
          conv: crew,
          src: evilBoard,
        ),
      );
      hear(fake, h, evil.room(fake, ada.live(0), conv: crew, src: evilBoard));
      expect(msgs.first.reactions, isEmpty);
      expect(h.store.locationOf(ada.id.userId), isNull);
    });

    attack('an invite that would replace a room says so first', (
      fake,
      h,
      _,
      _,
    ) {
      h.service.joinRoom('crew', 'backstage');
      fake.elapse(const Duration(seconds: 1));
      final mine = h.keys.room('#crew')!;
      expect(h.service.replacedBy('#crew', mine), isNull);
      final evilInvite = RoomInvite(
        name: '#crew',
        key: Uint8List(32),
        protectedRoom: true,
      );
      expect(h.service.replacedBy(evilInvite.name, evilInvite.key)?.id, crew);
      Conversation? typed;
      h.service.replacedByTyped('Crew', 'other').then((c) => typed = c);
      fake.flushMicrotasks();
      expect(typed?.id, crew);

      // An invite can call a group with a key of its own open.
      h.service.joinInvite(
        RoomInvite(name: '#open', key: Uint8List(32), protectedRoom: false),
      );
      fake.flushMicrotasks();
      typed = null;
      h.service.replacedByTyped('open', '').then((c) => typed = c);
      fake.flushMicrotasks();
      expect(typed?.id, 'room:#open');
    });
  });

  test('SQLite keeps what was proved, and forgets a stranger', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('lorachat_sec');
    Future<SqliteChatRepository> open() => SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: '${dir.path}/lorachat.db',
    );
    Peer peer(int id, {Uint8List? signKey}) => Peer(
      userId: id,
      nickname: 'P$id',
      nodeId: 1,
      publicKey: Uint8List(32),
      lastSeen: DateTime(2026),
      signKey: signKey,
      provenAt: signKey == null ? 0 : 77,
    );
    var repo = await open();
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    await repo.upsertPeer(peer(2, signKey: key));
    await repo.upsertPeer(peer(3));
    await repo.deletePeer(3);
    await repo.upsertConversation(
      Conversation.direct(id: 'dm:2', title: 'P2', peerUserId: 2),
    );
    await repo.upsertMessage(
      'dm:2',
      ChatMessage(
        msgId: 1,
        text: 'SOS',
        outgoing: false,
        at: DateTime(2026),
        senderUserId: 2,
        senderName: 'P2',
        otherBoard: true,
        location: SharedLocation(
          kind: LocationKind.sos,
          updatedAt: DateTime(2026),
          proof: SosProof.confirmed,
          safeClaimed: true,
        ),
      ),
    );
    await repo.close();
    repo = await open();
    final d = await repo.load();
    final p = d.peers.single;
    expect([p.userId, p.signKey, p.provenAt], [2, key, 77]);
    final m = d.conversations.single.messages.single;
    expect(
      [m.otherBoard, m.location!.proof, m.location!.safeClaimed],
      [true, SosProof.confirmed, true],
    );
    await repo.close();
    await dir.delete(recursive: true);
  });
}
