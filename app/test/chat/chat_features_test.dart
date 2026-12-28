// Effects, disappearing messages, pins and polls (PROTOCOL.md §3.6.3).
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_search.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/notify/message_notifier.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/storage/sqlite_chat_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'chat_service_test.dart' show Harness;
import 'replies_reactions_test.dart' show FakeSink, openLastSend;

const crew = 'room:#crew';
var _nextId = 0x70000;

/// A room frame from [p] with its own msg_id.
Future<Frame> roomFrame(
  Uint8List key,
  DemoPeer p,
  Uint8List inner, {
  int? msgId,
}) async {
  final nonce = Uint8List.fromList(List.generate(12, (i) => _nextId + i));
  final shell = Frame(
    type: FrameType.roomMsg,
    ttl: 1,
    src: p.nodeId,
    dst: broadcastId,
    msgId: msgId ?? _nextId++,
    payload: Uint8List(2 + 12 + inner.length + 16),
  );
  final ct = await MeshCrypto.seal(key, nonce, inner, shell.associatedData());
  return Frame(
    type: shell.type,
    ttl: shell.ttl,
    src: shell.src,
    dst: shell.dst,
    msgId: shell.msgId,
    payload: RoomMsgPayload(
      roomTag: MeshCrypto.roomTag(key),
      nonce: nonce,
      ciphertext: ct,
    ).encode(),
  );
}

/// A connected phone that joined #crew.
class CrewHarness {
  CrewHarness(this.fake, DemoWorld world, Identity me, this.crewKey, this.mesh)
    : h = Harness(fake, world, me) {
    h.connect(fake);
    h.service.joinRoom(DemoWorld.crewRoom, DemoWorld.crewPassword);
    fake.elapse(const Duration(seconds: 2));
  }
  final FakeAsync fake;
  final Harness h;
  final Uint8List crewKey;
  final Uint8List mesh;

  Conversation get room => h.store.conversation(crew)!;
  int get now => h.link.now().millisecondsSinceEpoch ~/ 1000;

  /// [p] sends [ext] to the room.
  void hear(DemoPeer p, ExtBody ext, {int? sentAt, int? msgId, bool mesh = false}) {
    roomFrame(
      mesh ? this.mesh : crewKey,
      p,
      InnerPlaintext.extended(
        sender: p.userId,
        sentAt: sentAt ?? now,
        ext: ext,
      ).encode(),
      msgId: msgId,
    ).then(h.link.hearFrame);
    fake.flushMicrotasks();
  }

  void hearText(
    DemoPeer p,
    String text, {
    MessageEffect effect = MessageEffect.none,
    DisappearTimer timer = DisappearTimer.off,
    int? msgId,
    bool mesh = false,
  }) {
    roomFrame(
      mesh ? this.mesh : crewKey,
      p,
      InnerPlaintext(
        sender: p.userId,
        sentAt: now,
        text: text,
        effect: effect.code,
        timer: timer.index,
      ).encode(),
      msgId: msgId,
    ).then(h.link.hearFrame);
    fake.flushMicrotasks();
  }

  InnerPlaintext lastSent() {
    InnerPlaintext? inner;
    openLastSend(h, FrameType.roomMsg, crewKey).then((i) => inner = i);
    fake.flushMicrotasks();
    return inner!;
  }

  String? run(Future<String?> action) {
    String? error = 'not finished';
    action.then((e) => error = e);
    fake.flushMicrotasks();
    return error;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DemoWorld world;
  late Identity me;
  late Uint8List crewKey;
  late Uint8List meshKey;

  setUp(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    me = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    crewKey = await MeshCrypto.roomKey(
      DemoWorld.crewRoom,
      DemoWorld.crewPassword,
    );
    meshKey = await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
  });

  void crewTest(String name, void Function(CrewHarness c) body) => test(
    name,
    () => fakeAsync((fake) {
      final c = CrewHarness(fake, world, me, crewKey, meshKey);
      body(c);
      c.h.service.dispose();
    }),
  );

  crewTest('an effect travels; #mesh gets no full-screen ones', (c) {
    final s = c.h.service;
    expect(
      c.run(s.sendText(crew, 'boom', effect: MessageEffect.slam)),
      isNull,
    );
    final sent = c.lastSent();
    expect([sent.text, sent.effect], ['boom', MessageEffect.slam.code]);
    expect(
      c.run(
        s.sendText(
          ChatService.meshRoomId,
          'x',
          effect: MessageEffect.lasers,
        ),
      ),
      contains('#mesh'),
    );
    final mia = c.h.peerNamed('Mia');
    c.hearText(mia, 'pew', effect: MessageEffect.lasers, mesh: true);
    final m = c.h.store.conversation(ChatService.meshRoomId)!.messages.last;
    expect([m.text, m.effect], ['pew', MessageEffect.none]);
  });

  crewTest('a hidden message stays hidden everywhere until tapped', (c) {
    final sink = FakeSink();
    final n = MessageNotifier(
      store: c.h.store,
      service: c.h.service,
      sink: sink,
    )..start();
    c.fake.flushMicrotasks();
    n.didChangeAppLifecycleState(AppLifecycleState.paused);
    c.hearText(
      c.h.peerNamed('Mia'),
      'surprise party',
      effect: MessageEffect.hidden,
    );
    final m = c.room.messages.last;
    expect(m.concealed, isTrue);
    expect(sink.shown.last.body, isNot(contains('surprise')));
    expect(ChatSearch.run(c.h.store, 'surprise').messages, isEmpty);
    c.h.store.setEffectSeen(crew, m);
    expect(m.preview, 'surprise party');
    expect(ChatSearch.run(c.h.store, 'surprise').messages, hasLength(1));
    n.dispose();
  });

  crewTest('the countdown starts when read, then the message is gone', (c) {
    final store = c.h.store;
    c.hearText(
      c.h.peerNamed('Mia'),
      'burn this',
      timer: DisappearTimer.fiveMinutes,
    );
    final burn = c.room.messages.singleWhere((m) => m.text == 'burn this');
    c.fake.elapse(const Duration(minutes: 30));
    expect(c.room.messages, contains(burn), reason: 'not read yet');

    // The chat is open, but the phone is in a pocket: still unread.
    store
      ..foreground = false
      ..openConversationId = crew;
    c.fake.elapse(const Duration(minutes: 10));
    expect(burn.readAt, isNull);

    store
      ..foreground = true
      ..markRead(crew, c.h.link.now());
    c.fake.elapse(const Duration(minutes: 4));
    expect(c.room.messages, contains(burn));
    c.fake.elapse(const Duration(minutes: 1, seconds: 6));
    expect(c.room.messages, isNot(contains(burn)));
    expect(
      c.h.events.where((e) => e.kind == ChatEventKind.expired),
      hasLength(1),
    );
  });

  crewTest('the setting is shared, noted once, and the newest wins', (c) {
    final mia = c.h.peerNamed('Mia');
    final t = c.now;
    c.hear(mia, TimerBody(DisappearTimer.hour.index), sentAt: t, msgId: 5);
    c.hear(mia, TimerBody(DisappearTimer.hour.index), sentAt: t, msgId: 5);
    expect(c.room.timer, DisappearTimer.hour);
    expect(c.room.messages.where((m) => m.notice), hasLength(1));
    expect(c.room.messages.last.text, startsWith('Mia set messages'));
    expect(c.room.unread, 0, reason: 'a notice is not a message');
    c.hear(mia, TimerBody(DisappearTimer.week.index), sentAt: t - 60);
    expect(c.room.timer, DisappearTimer.hour, reason: 'older change');

    // Your messages now carry it.
    c.run(c.h.service.sendText(crew, 'secret'));
    expect(c.lastSent().timer, DisappearTimer.hour.index);
    c.fake.elapse(const Duration(minutes: 61));
    expect(c.room.messages.where((m) => m.text == 'secret'), isEmpty);

    expect(
      c.run(
        c.h.service.setTimer(ChatService.meshRoomId, DisappearTimer.hour),
      ),
      contains('#mesh'),
    );
  });

  crewTest('pins: shared, at most 3, newest change wins', (c) {
    final s = c.h.service;
    final mia = c.h.peerNamed('Mia');
    c.hearText(mia, 'gate C at 9', msgId: 0x91);
    c.fake.elapse(const Duration(seconds: 5));
    expect(c.run(s.pinMessage(crew, 0x91, true)), isNull);
    final body = c.lastSent().ext! as PinBody;
    expect([body.ref, body.on], [0x91, true]);
    expect(c.room.activePins.single.msgId, 0x91);

    // Mia unpinned it earlier: that loses. Later: that wins.
    c.hear(mia, const PinBody(ref: 0x91, on: false), sentAt: c.now - 60);
    expect(c.room.activePins, hasLength(1));
    c.fake.elapse(const Duration(seconds: 2));
    c.hear(mia, const PinBody(ref: 0x91, on: false));
    expect(c.room.activePins, isEmpty);

    // A pin for a message this phone never got is still listed.
    c.hear(mia, const PinBody(ref: 0xDEAD, on: true));
    expect(c.room.activePins.single.msgId, 0xDEAD);

    // In #mesh a pin stays on this phone.
    c.hearText(mia, 'free water', msgId: 0x92, mesh: true);
    final before = c.h.link.sent.length;
    expect(c.run(s.pinMessage(ChatService.meshRoomId, 0x92, true)), isNull);
    expect(c.h.link.sent.length, before);
    c.hear(mia, const PinBody(ref: 0x92, on: false), mesh: true);
    expect(
      c.h.store.conversation(ChatService.meshRoomId)!.activePins,
      hasLength(1),
      reason: "strangers can't touch it",
    );
  });

  crewTest('a change dated far ahead freezes nothing', (c) {
    final mia = c.h.peerNamed('Mia');
    final kofi = c.h.peerNamed('Kofi');
    const year2096 = 4000000000;
    c
      ..hearText(mia, 'gate C at 9', msgId: 0x91)
      ..hear(
        mia,
        const PollBody(question: 'Food?', choices: ['Tacos', 'Pizza']),
        msgId: 0x77,
      )
      ..hear(mia, TimerBody(DisappearTimer.hour.index), sentAt: year2096)
      ..hear(mia, const PinBody(ref: 0x91, on: true), sentAt: year2096)
      ..hear(
        kofi,
        const VoteBody(poll: 0x77, choice: 0),
        sentAt: year2096,
      );
    PollState poll() => c.h.store.findMessage(crew, 0x77)!.poll!;
    expect(c.room.timer, DisappearTimer.off);
    expect(c.room.activePins, isEmpty);
    expect(poll().votes, isEmpty);

    // A clock that is a little ahead still counts.
    c.hear(mia, TimerBody(DisappearTimer.day.index), sentAt: c.now + 60);
    expect(c.room.timer, DisappearTimer.day);

    // Frozen by an older version of the app: the next real change frees it.
    c.room
      ..timerSetAt = year2096
      ..pins[0x91] = const MessagePin(
        msgId: 0x91,
        at: year2096,
        on: true,
        by: 1,
      );
    poll().votes[kofi.userId] = (0, year2096);
    c
      ..hear(kofi, TimerBody(DisappearTimer.week.index))
      ..hear(kofi, const PinBody(ref: 0x91, on: false))
      ..hear(kofi, const VoteBody(poll: 0x77, choice: 1));
    expect(c.room.timer, DisappearTimer.week);
    expect(c.room.activePins, isEmpty);
    expect(poll().counts, [0, 1]);
  });

  crewTest('room pins and votes go out twice, byte for byte', (c) {
    final mia = c.h.peerNamed('Mia');
    c.hearText(mia, 'x', msgId: 0x93);
    c.fake.elapse(const Duration(seconds: 10));
    c.h.link.sent.clear();
    c.run(c.h.service.pinMessage(crew, 0x93, true));
    c.fake.elapse(const Duration(seconds: 40));
    final pins = c.h.link.sent
        .where((s) => s.type == FrameType.roomMsg)
        .toList();
    expect(pins, hasLength(2));
    expect(pins[0].msgId, pins[1].msgId);
    expect(pins[0].payload, pins[1].payload);
  });

  crewTest('a poll: votes, changes, early votes and closing', (c) {
    final mia = c.h.peerNamed('Mia');
    final kofi = c.h.peerNamed('Kofi');
    // Kofi's vote and a forged close arrive before the poll.
    c.hear(kofi, const VoteBody(poll: 0x77, choice: 1));
    c.hear(
      kofi,
      const PollCloseBody(poll: 0x77, counts: [9, 9, 9, 9]),
    );
    c.hear(
      mia,
      const PollBody(question: 'Food?', choices: ['Tacos', 'Pizza']),
      msgId: 0x77,
    );
    PollState poll() => c.h.store.findMessage(crew, 0x77)!.poll!;
    expect(poll().counts, [0, 1]);
    expect(poll().closed, isFalse, reason: 'only its sender can close it');

    expect(c.run(c.h.service.vote(crew, 0x77, 0)), isNull);
    expect(poll().counts, [1, 1]);
    c.fake.elapse(const Duration(seconds: 2));
    c.run(c.h.service.vote(crew, 0x77, 1)); // changed your mind
    expect(poll().counts, [0, 2]);
    c.hear(kofi, const VoteBody(poll: 0x77, choice: 0), sentAt: c.now - 300);
    expect(poll().counts, [0, 2], reason: 'an older vote');

    c.hear(mia, const PollCloseBody(poll: 0x77, counts: [3, 2, 0, 0]));
    expect(poll().counts, [3, 2]);
    expect(c.run(c.h.service.vote(crew, 0x77, 0)), contains('closed'));
    expect(
      c.run(c.h.service.closePoll(crew, 0x77)),
      isNotNull,
      reason: "it isn't yours",
    );
  });

  crewTest('polls: private rooms only, one per 5 minutes, demo people vote', (
    c,
  ) {
    final s = c.h.service;
    expect(
      c.run(s.sendPoll(ChatService.meshRoomId, 'Q', ['a', 'b'])),
      contains('group'),
    );
    expect(c.run(s.sendPoll(crew, 'Q', ['a'])), isNotNull);
    expect(c.run(s.sendPoll(crew, 'Where?', ['Gate', 'Bar'])), isNull);
    expect(c.run(s.sendPoll(crew, 'Again?', ['a', 'b'])), contains('min'));
    c.fake.elapse(const Duration(seconds: 15));
    final m = c.room.messages.firstWhere((m) => m.poll != null);
    expect(m.poll!.votes, hasLength(2));
    expect(c.run(s.closePoll(crew, m.msgId)), isNull);
    expect(m.poll!.closed, isTrue);
  });

  crewTest("a blocked person's votes, pins and timers are ignored", (c) {
    final mia = c.h.peerNamed('Mia');
    c.h.store.setBlocked(mia.userId, true);
    c.hear(mia, TimerBody(DisappearTimer.hour.index));
    c.hear(mia, const PinBody(ref: 1, on: true));
    c.hear(mia, const PollBody(question: 'Q', choices: ['a', 'b']));
    expect(c.room.timer, DisappearTimer.off);
    expect(c.room.pins, isEmpty);
    expect(c.room.messages.where((m) => m.poll != null), isEmpty);
  });

  test('SQLite keeps effects, timers, polls, pins and profiles', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('lorachat_big');
    Future<SqliteChatRepository> open() => SqliteChatRepository.open(
      factory: databaseFactoryFfi,
      path: '${dir.path}/lorachat.db',
    );
    var repo = await open();
    final c = Conversation.direct(id: 'dm:2', title: 'Ada', peerUserId: 2)
      ..timer = DisappearTimer.hour
      ..timerSetAt = 7;
    await repo.upsertConversation(c);
    await repo.upsertMessage(
      'dm:2',
      ChatMessage(
        msgId: 1,
        text: 'Q',
        outgoing: false,
        at: DateTime(2026),
        senderUserId: 2,
        senderName: 'Ada',
        effect: MessageEffect.slam,
        timer: DisappearTimer.hour,
        readAt: DateTime(2026, 1, 1, 1),
        poll: PollState(question: 'Q', choices: ['a', 'b'], votes: {2: (1, 5)}),
      ),
    );
    await repo.upsertPeer(
      Peer(
        userId: 2,
        nickname: 'Ada',
        nodeId: 1,
        publicKey: Uint8List(32),
        lastSeen: DateTime(2026),
        avatar: 0x01020304,
        bio: 'hi',
        pic: 3,
        picHave: 3,
        profileVersion: 9,
        profileCode: 'abc=',
        scannedMe: true,
        sentVersion: 4,
      ),
    );
    await repo.close();
    repo = await open();
    final d = await repo.load();
    final m = d.conversations.single.messages.single;
    expect(d.conversations.single.timer, DisappearTimer.hour);
    expect([m.effect, m.timer], [MessageEffect.slam, DisappearTimer.hour]);
    expect(m.readAt, DateTime(2026, 1, 1, 1));
    expect(m.poll!.votes, {2: (1, 5)});
    final p = d.peers.single;
    expect(
      [p.avatar, p.bio, p.pic, p.picHave, p.profileVersion, p.profileCode],
      [0x01020304, 'hi', 3, 3, 9, 'abc='],
    );
    expect([p.scannedMe, p.sentVersion], [true, 4]);
    await repo.close();
    await dir.delete(recursive: true);
  });

  test('everything new survives the database round trip', () {
    final m = ChatMessage(
      msgId: 1,
      text: 'hi',
      outgoing: false,
      at: DateTime(2026),
      senderUserId: 2,
      senderName: 'Ada',
      effect: MessageEffect.hidden,
      timer: DisappearTimer.day,
      readAt: DateTime(2026, 1, 2),
      poll: PollState(
        question: 'Q',
        choices: ['a', 'b'],
        votes: {7: (1, 99)},
        finalCounts: [0, 1],
      ),
      notice: true,
    );
    final x = ChatMessage.decodeExtra(m.encodeExtra());
    expect(
      [x.effect, x.effectSeen, x.timer, x.readAt, x.notice],
      [m.effect, false, m.timer, m.readAt, true],
    );
    expect(x.poll!.votes, {7: (1, 99)});
    expect(x.poll!.finalCounts, [0, 1]);

    final c = Conversation.direct(id: 'dm:2', title: 'Ada', peerUserId: 2)
      ..timer = DisappearTimer.week
      ..timerSetAt = 5;
    c.pins[9] = const MessagePin(msgId: 9, at: 3, on: true, by: 2);
    final d = Conversation.direct(id: 'dm:2', title: 'Ada', peerUserId: 2)..applyExtra(c.encodeExtra());
    expect([d.timer, d.timerSetAt], [DisappearTimer.week, 5]);
    expect([d.pins[9]!.on, d.pins[9]!.at, d.pins[9]!.by], [true, 3, 2]);
  });
}
