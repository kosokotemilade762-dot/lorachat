// Profiles: only people who scanned your QR get yours (DECISIONS #93).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/crypto/verify_code.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/profile/avatar_code.dart';
import 'package:lorachat/profile/profile_service.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/image_payloads.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import 'chat_service_test.dart' show Harness;
import 'replies_reactions_test.dart' show openLastSend;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DemoWorld world;
  late Identity me;

  setUp(() async {
    world = await DemoWorld.create(
      random: Random(1),
      ackLossRate: 0,
      imageLossRate: 0,
    );
    me = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
  });

  void profileTest(
    String name,
    void Function(FakeAsync fake, Harness h, ProfileService p) body,
  ) => test(
    name,
    () => fakeAsync((fake) {
      final h = Harness(fake, world, me)..connect(fake);
      final p = ProfileService(
        store: h.store,
        service: h.service,
        random: Random(5),
      )..load(const {});
      body(fake, h, p);
      h.service.dispose();
    }),
  );

  Uint8List keyOf(FakeAsync fake, DemoPeer p) {
    Uint8List? key;
    MeshCrypto.dmKey(p.privateKey, me.publicKey, p.userId, me.userId)
        .then((k) => key = k);
    fake.flushMicrotasks();
    return key!;
  }

  var next = 0x9000;
  void hearDm(FakeAsync fake, Harness h, DemoPeer p, ExtBody ext) {
    final key = keyOf(fake, p);
    final inner = InnerPlaintext.extended(
      sender: p.userId,
      sentAt: 1,
      ext: ext,
    ).encode();
    final nonce = Uint8List.fromList(List.generate(12, (i) => next + i));
    final shell = Frame(
      type: FrameType.dm,
      ttl: 1,
      src: p.nodeId,
      dst: h.link.nodeInfo!.nodeId,
      msgId: next++,
      payload: Uint8List(4 + 12 + inner.length + 16),
    );
    MeshCrypto.seal(key, nonce, inner, shell.associatedData()).then(
      (ct) => h.link.hearFrame(
        Frame(
          type: shell.type,
          ttl: shell.ttl,
          src: shell.src,
          dst: shell.dst,
          msgId: shell.msgId,
          payload: DmPayload(
            toUser: me.userId,
            nonce: nonce,
            ciphertext: ct,
          ).encode(),
        ),
      ),
    );
    fake.flushMicrotasks();
  }

  List<ExtBody> profilesSent(FakeAsync fake, Harness h, DemoPeer p) {
    final key = keyOf(fake, p);
    final out = <ExtBody>[];
    final all = List.of(h.link.sent);
    final seen = <int>{};
    for (final s in all) {
      if (s.type != FrameType.dm || !seen.add(s.msgId)) continue;
      h.link.sent
        ..clear()
        ..add(s);
      openLastSend(h, FrameType.dm, key).then((i) {
        if (i.ext is ProfileBody) out.add(i.ext!);
      });
      fake.flushMicrotasks();
    }
    h.link.sent
      ..clear()
      ..addAll(all);
    return out;
  }

  test('an avatar is 4 bytes; unknown numbers still draw', () {
    const a = AvatarCode(character: 3, color: 9, face: 7, accessory: 1);
    expect(AvatarCode.of(a.code), a);
    final wild = AvatarCode.of(0xFFFFFFFF);
    expect(wild.character, lessThan(AvatarCode.characters.length));
    expect(AvatarCode.fromUserId(7), AvatarCode.fromUserId(7));
    final looks = {for (var i = 0; i < 50; i++) AvatarCode.fromUserId(i).code};
    expect(looks.length, greaterThan(35), reason: 'people look different');
  });

  test('both QR versions read; a broken one does not', () {
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final code = Uint8List.fromList(List.generate(8, (i) => 200 + i));
    expect(VerifyCode.read(VerifyCode.encode(key))!.profileCode, isNull);
    final v2 = VerifyCode.encode(key, profileCode: code);
    expect(VerifyCode.read(v2)!.publicKey, key);
    expect(VerifyCode.read(v2)!.profileCode, code);
    expect(VerifyCode.read(v2.substring(0, v2.length - 1)), isNull);
  });

  profileTest('scanning Ada gets her profile and picture, once', (fake, h, p) {
    final ada = h.peerNamed('Ada');
    expect(p.pictureOf(ada.userId), isNull);
    expect(
      h.service.verifyScanned(
        VerifyCode.encode(ada.publicKey, profileCode: ada.profileCode),
      ),
      VerifyOutcome.verified,
    );
    fake.elapse(const Duration(minutes: 1));
    final peer = h.store.peer(ada.userId)!;
    expect(peer.bio, contains('synths'));
    expect(p.pictureOf(ada.userId), demoThumbnail);
    expect(peer.picHave, peer.pic);
    expect(h.store.activeConversations, isNotEmpty);
    expect(
      h.store.conversation('dm:${ada.userId}')!.messages.where(
        (m) => m.image != null,
      ),
      isEmpty,
      reason: 'a profile picture is not a chat message',
    );
    // Everything is here: hearing her again asks for nothing.
    h.link.sent.clear();
    p.service.onPeerHeard!(peer);
    fake.elapse(const Duration(minutes: 1));
    expect(h.link.sent.where((s) => s.type == FrameType.dm), isEmpty);
  });

  profileTest('yours goes only to who has your code', (fake, h, p) {
    final kofi = h.peerNamed('Kofi');
    p
      ..setBio('Front row')
      ..setPicture(
        Thumbnail(bytes: demoThumbnail, width: 64, height: 48),
      );
    h.link.sent.clear();
    hearDm(fake, h, kofi, ProfileReqBody(code: Uint8List(8), wantPic: true));
    fake.elapse(const Duration(seconds: 5));
    expect(profilesSent(fake, h, kofi), isEmpty);
    expect(h.link.sent.where((s) => s.type == FrameType.imgOffer), isEmpty);

    final code = h.service.profileCode!;
    hearDm(fake, h, kofi, ProfileReqBody(code: code, wantPic: true));
    fake.elapse(const Duration(seconds: 5));
    final sent = profilesSent(fake, h, kofi).single as ProfileBody;
    expect([sent.bio, sent.version, sent.pic], ['Front row', p.version, 1]);
    expect(h.link.sent.where((s) => s.type == FrameType.imgOffer), isNotEmpty);
    expect(h.store.peer(kofi.userId)!.scannedMe, isTrue);
  });

  profileTest('updates: at most hourly, never to blocked, none after reset', (
    fake,
    h,
    p,
  ) {
    final kofi = h.peerNamed('Kofi');
    hearDm(fake, h, kofi, ProfileReqBody(code: h.service.profileCode!));
    fake.elapse(const Duration(seconds: 10));
    final peer = h.store.peer(kofi.userId)!;
    expect(peer.sentVersion, p.version, reason: 'Kofi confirmed it');

    int count() => profilesSent(fake, h, kofi).length;
    void heard() {
      p.service.onPeerHeard!(peer);
      fake.elapse(const Duration(seconds: 10));
    }

    expect(count(), 1);
    p.setBio('new');
    heard();
    expect(count(), 1, reason: 'too soon');
    fake.elapse(const Duration(hours: 1));
    h.link.sent.clear();
    peer.sentAt = h.link.now().subtract(const Duration(hours: 1));
    peer.sentVersion = 0;
    heard();
    expect(count(), 1);
    h.link.sent.clear();

    p.setBio('newer');
    peer.sentAt = h.link.now().subtract(const Duration(hours: 2));
    h.store.setBlocked(kofi.userId, true);
    heard();
    expect(count(), 0);
    h.store.setBlocked(kofi.userId, false);

    final old = h.service.profileCode!;
    p.resetCode();
    expect(h.service.profileCode, isNot(old));
    heard();
    expect(count(), 0);
    hearDm(fake, h, kofi, ProfileReqBody(code: old));
    fake.elapse(const Duration(seconds: 5));
    expect(count(), 0);
  });

  profileTest('a profile from someone you never scanned is dropped', (
    fake,
    h,
    p,
  ) {
    final mia = h.peerNamed('Mia');
    hearDm(
      fake,
      h,
      mia,
      const ProfileBody(version: 3, avatar: 0x01020304, bio: 'spam'),
    );
    expect(h.store.peer(mia.userId)!.bio, isEmpty);
    expect(h.store.peer(mia.userId)!.avatar, isNull);
    expect(imageMimeProfile, 2);
  });

  profileTest('an old profile sent again changes nothing', (fake, h, p) {
    final mia = h.peerNamed('Mia');
    final code = VerifyCode.encode(mia.publicKey, profileCode: mia.profileCode);
    h.service.verifyScanned(code);
    fake.elapse(const Duration(minutes: 1));
    final peer = h.store.peer(mia.userId)!..profileVersion = 4;
    void hear(int version, String bio) => hearDm(
      fake,
      h,
      mia,
      ProfileBody(version: version, avatar: 1, bio: bio),
    );
    hear(5, 'new');
    hear(3, 'old');
    expect([peer.profileVersion, peer.bio], [5, 'new']);
    // The count starts over after 65535.
    peer.profileVersion = 0xFFFF;
    hear(1, 'newest');
    hear(0xFFFF, 'before');
    expect([peer.profileVersion, peer.bio], [1, 'newest']);
    // So does a new phone with a new code.
    peer.profileVersion = 9;
    h.service.verifyScanned(
      VerifyCode.encode(mia.publicKey, profileCode: Uint8List(8)),
    );
    hear(1, 'started over');
    expect(peer.bio, 'started over');
  });

  profileTest('only the picture we asked for counts', (fake, h, p) {
    final ada = h.peerNamed('Ada');
    h.service.verifyScanned(
      VerifyCode.encode(ada.publicKey, profileCode: ada.profileCode),
    );
    fake.elapse(const Duration(minutes: 1));
    final peer = h.store.peer(ada.userId)!;
    final wants = h.service.wantsProfileFrom!;
    final now = h.link.now();
    expect(peer.picHave, peer.pic);
    expect(wants(peer, now), isFalse, reason: 'we have it');
    peer.pic++; // she has a new one
    expect(wants(peer, now), isTrue);
    expect(wants(peer, now.subtract(const Duration(days: 1))), isFalse);
  });

  profileTest('your profile is saved', (fake, h, p) {
    const a = AvatarCode(character: 1, color: 2, face: 3, accessory: 4);
    p
      ..setAvatar(a)
      ..setBio('hey');
    fake.flushMicrotasks();
    Map<String, String>? saved;
    h.store.repo.load().then((d) => saved = d.settings);
    fake.flushMicrotasks();
    final q = ProfileService(store: h.store, service: h.service)..load(saved!);
    expect([q.avatar, q.bio, q.version], [a, 'hey', p.version]);
  });
}
