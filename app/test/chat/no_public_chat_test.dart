// No public chat: only an SOS goes to everyone
// (docs/design/missed-messages.md part A, DECISIONS #125).
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

import 'chat_service_test.dart' show Harness;
import 'location_test.dart' show fixAt, here;
import 'replies_reactions_test.dart' show groupFrame;

const _public = ChatService.meshRoomId;

void main() {
  late DemoWorld world;
  late Identity me;
  late Uint8List publicKey;
  late int openTag;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    me = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    publicKey = await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
    openTag = MeshCrypto.roomTag(await MeshCrypto.roomKey('#old', ''));
  });

  test('A1: nothing but an SOS can be sent to everyone', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, me)..connect(fake);
      h.link.simulateSos();
      fake.elapse(const Duration(seconds: 1));
      final sos = h.store.conversation(_public)!.messages.single;
      int sent() =>
          h.link.sent.where((s) => s.type == FrameType.roomMsg).length;
      final s = h.service;
      final until = h.link.now().add(const Duration(hours: 1));
      final answers = <String?>[];
      s.sendText(_public, 'hi all').then(answers.add);
      s.react(_public, sos.msgId, 1).then(answers.add);
      s.sendPin(_public, fixAt(here)).then(answers.add);
      s
          .sendLive(_public, fixAt(here), until: until)
          .then((r) => answers.add(r.$2));
      s.pinMessage(_public, sos.msgId, true).then(answers.add);
      s.setTimer(_public, DisappearTimer.hour).then(answers.add);
      s.askToFind(_public, sos.senderUserId).then(answers.add);
      fake.elapse(const Duration(seconds: 1));
      expect(answers, List.filled(7, 'Only an SOS goes to everyone'));
      expect(sent(), 0);
      expect(h.store.conversation(_public)!.messages, [sos]);
      expect(sos.reactions, isEmpty);

      s.sendSos(active: true, fix: fixAt(here));
      fake.elapse(const Duration(seconds: 1));
      expect(sent(), 1);
      h.link.disconnect();
      s.dispose();
    });
  });

  test('A1: a text does not wait for the board either', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, me)..connect(fake);
      h.link.simulateSignalLoss();
      fake.flushMicrotasks();
      String? error;
      h.service.sendText(_public, 'later').then((e) => error = e);
      fake.flushMicrotasks();
      expect(error, 'Only an SOS goes to everyone');
      expect(h.store.conversation(_public)!.messages, isEmpty);
      h.service.dispose();
    });
  });

  test('A4: public texts from older apps: not shown, no receipt; an SOS is', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, me)..connect(fake);
      final ada = h.peerNamed('Ada');
      final at = h.link.now().millisecondsSinceEpoch ~/ 1000;
      final before = h.events.length;
      for (final inner in [
        InnerPlaintext(sender: ada.userId, sentAt: at, text: 'hi all'),
        InnerPlaintext.location(
          sender: ada.userId,
          sentAt: at,
          location: LocationBody(
            latE7: here.latE7,
            lonE7: here.lonE7,
            mode: LocationMode.pin,
          ),
        ),
        InnerPlaintext.extended(
          sender: ada.userId,
          sentAt: at,
          ext: const PollBody(question: 'Encore?', choices: ['yes', 'no']),
        ),
      ]) {
        groupFrame(publicKey, ada, inner.encode()).then(
          (f) => h.link.hearFrame(
            Frame(
              type: f.type,
              ttl: 3, // straight from her board: a text would get a receipt
              src: f.src,
              dst: f.dst,
              msgId: f.msgId,
              payload: f.payload,
            ),
          ),
        );
        fake.elapse(const Duration(seconds: 10));
      }
      expect(h.store.conversation(_public)!.messages, isEmpty);
      expect(h.store.locationOf(ada.userId), isNull);
      expect(h.events.length, before);
      expect(h.link.sent.where((s) => s.type == FrameType.roomAck), isEmpty);

      h.link.simulateSos();
      fake.elapse(const Duration(seconds: 1));
      expect(h.store.unacknowledgedSos, hasLength(1));
      h.link.disconnect();
      h.service.dispose();
    });
  });

  test('new groups need a password; one from before keeps working', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, me);
      final answers = <(String?, String?)>[];
      void join(String name, String password) {
        h.service.joinRoom(name, password).then(answers.add);
        fake.flushMicrotasks();
      }

      join('crew', '');
      expect(answers.last.$2, contains('password'));
      expect(h.store.conversation('room:#crew'), isNull);
      join('crew', 'backstage');
      join('crew', ''); // would open it to everyone
      expect(answers.last.$2, contains('password'));
      expect(h.store.conversation('room:#crew')!.protectedRoom, isTrue);

      h.store.ensureRoom('room:#old', '#old', openTag, joined: true);
      join('old', '');
      expect(answers.last, ('room:#old', null));
      h.service.dispose();
    });
  });

  test('its name on the screens is Public SOS', () {
    final hidden = Conversation.room(
      id: _public,
      title: MeshCrypto.meshRoomName,
      roomTag: 1,
    );
    expect([hidden.isPublicSos, hidden.name], [true, 'Public SOS']);
    final crew = Conversation.room(id: 'room:#crew', title: '#crew', roomTag: 2);
    expect([crew.isPublicSos, crew.name], [false, '#crew']);
  });

  test('A5: the update deletes old public texts, and keeps every SOS', () async {
    final repo = MemoryChatRepository();
    const you = LocalUser(userId: 1, nickname: 'You');
    final at = DateTime(2026, 12, 30);
    ChatMessage message(int id, {LocationKind? kind}) => ChatMessage(
      msgId: id,
      text: 'm$id',
      outgoing: id.isEven,
      at: at.add(Duration(minutes: id)),
      senderUserId: id.isEven ? 1 : 9,
      senderName: 'Mia',
      status: DeliveryStatus.delivered,
      location: kind == null
          ? null
          : SharedLocation(kind: kind, updatedAt: at, point: here, ended: true),
    );
    final old = ChatStore(me: you, repo: repo)
      ..ensureRoom(_public, MeshCrypto.meshRoomName, 1)
      ..ensureRoom('room:#crew', '#crew', 2, joined: true);
    for (final m in [
      message(1),
      message(2),
      message(3, kind: LocationKind.pin),
      message(4, kind: LocationKind.sos),
      message(5, kind: LocationKind.sos),
    ]) {
      old.addMessage(_public, m);
    }
    old.conversation(_public)!.pins[5] = const MessagePin(
      msgId: 5,
      at: 1,
      on: true,
      by: 9,
    );
    old.addMessage('room:#crew', message(6));
    await old.flush();

    final updated = ChatStore(me: you, repo: repo)..hydrate(await repo.load());
    List<int> ids(String chat) =>
        updated.conversation(chat)!.messages.map((m) => m.msgId).toList();
    expect(ids(_public), [4, 5]);
    expect(updated.conversation(_public)!.unread, 1);
    expect(updated.conversation(_public)!.pins, isEmpty);
    expect(ids('room:#crew'), [6]);

    // An SOS that was read doesn't count for a text that wasn't.
    final repo2 = MemoryChatRepository();
    final before = ChatStore(me: you, repo: repo2)
      ..ensureRoom(_public, MeshCrypto.meshRoomName, 1)
      ..addMessage(_public, message(5, kind: LocationKind.sos))
      ..markRead(_public)
      ..addMessage(_public, message(7));
    expect(before.conversation(_public)!.unread, 1);
    await before.flush();
    final after = ChatStore(me: you, repo: repo2)..hydrate(await repo2.load());
    expect(after.conversation(_public)!.unread, 0);

    // Gone from the phone too, not just from the screen.
    await updated.flush();
    final saved = (await repo.load()).conversations;
    expect(
      saved.firstWhere((c) => c.id == _public).messages.map((m) => m.msgId),
      [4, 5],
    );
  });
}
