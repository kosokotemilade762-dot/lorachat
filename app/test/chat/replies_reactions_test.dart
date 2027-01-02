import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/notify/message_notifier.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../support/group.dart';
import 'chat_service_test.dart' show Harness;

/// Builds a room frame from [p] carrying [inner] (as if heard over the air).
Future<Frame> groupFrame(Uint8List roomKey, DemoPeer p, Uint8List inner) async {
  final nonce = Uint8List.fromList(List.generate(12, (i) => i + 1));
  final shell = Frame(
    type: FrameType.roomMsg,
    ttl: 1,
    src: p.nodeId,
    dst: broadcastId,
    msgId: 0x0BADF00D ^ inner.length,
    payload: Uint8List(2 + 12 + inner.length + 16),
  );
  final ct = await MeshCrypto.seal(
    roomKey,
    nonce,
    inner,
    shell.associatedData(),
  );
  return Frame(
    type: shell.type,
    ttl: shell.ttl,
    src: shell.src,
    dst: shell.dst,
    msgId: shell.msgId,
    payload: RoomMsgPayload(
      roomTag: MeshCrypto.roomTag(roomKey),
      nonce: nonce,
      ciphertext: ct,
    ).encode(),
  );
}

/// Opens the last SEND of [type] as the recipient would.
Future<InnerPlaintext> openLastSend(Harness h, int type, Uint8List key) async {
  final s = h.link.sent.lastWhere((m) => m.type == type);
  final f = Frame(
    type: s.type,
    ttl: 0,
    src: h.link.nodeInfo!.nodeId,
    dst: s.dst,
    msgId: s.msgId,
    payload: s.payload,
  );
  final p = type == FrameType.dm ? DmPayload.decode(s.payload) : null;
  final r = type == FrameType.roomMsg ? RoomMsgPayload.decode(s.payload) : null;
  final plain = await MeshCrypto.open(
    key,
    p?.nonce ?? r!.nonce,
    p?.ciphertext ?? r!.ciphertext,
    f.associatedData(),
  );
  return InnerPlaintext.decode(plain!);
}

class FakeSink implements NotificationSink {
  final shown = <MessageAlert>[];
  final cancelled = <int>[];
  final planned = <(MessageAlert, DateTime)>[];
  @override
  Future<NotificationTap?> init({
    required void Function(NotificationTap) onResponse,
  }) async => null;
  @override
  Future<void> requestPermission() async {}
  @override
  Future<void> show(MessageAlert alert) async => shown.add(alert);
  @override
  Future<void> showAt(MessageAlert alert, DateTime at) async =>
      planned.add((alert, at));
  @override
  Future<void> cancel(int id) async => cancelled.add(id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DemoWorld world;
  late Identity identity;
  late Uint8List crewKey;

  setUp(() async {
    // No random demo reactions: the tests drive them by hand.
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    identity = await IdentityStore(MemorySecretStore())
        .loadOrCreate(random: Random(9));
    crewKey = await groupKey();
  });

  test('a reply carries the quoted msg_id over the air', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      final ada = h.peerNamed('Ada');
      final dm = h.service.openDirect(h.store.peer(ada.userId)!);
      h.service.sendText(dm, 'first');
      fake.elapse(const Duration(seconds: 1));
      final first = h.store.conversation(dm)!.messages.first;

      h.service.sendText(dm, 'second', replyTo: first.msgId);
      fake.elapse(const Duration(seconds: 1));
      final second = h.store.conversation(dm)!.messages.last;
      expect(second.replyTo, first.msgId);

      Uint8List? key;
      MeshCrypto.dmKey(
        ada.privateKey,
        identity.publicKey,
        ada.userId,
        identity.userId,
      ).then((k) => key = k);
      fake.flushMicrotasks();
      InnerPlaintext? inner;
      openLastSend(h, FrameType.dm, key!).then((i) => inner = i);
      fake.flushMicrotasks();
      expect(inner!.text, 'second');
      expect(inner!.replyTo, first.msgId);
    });
  });

  test('reacting sets, replaces and removes your reaction', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      joinGroup(fake, h.service);
      final ada = h.peerNamed('Ada');
      groupFrame(
        crewKey,
        ada,
        InnerPlaintext(sender: ada.userId, sentAt: 1, text: 'hi all').encode(),
      ).then(h.link.hearFrame);
      fake.flushMicrotasks();
      final conv = h.store.conversation(testGroup)!;
      final target = conv.messages.single;
      final me = identity.userId;

      h.service.react(conv.id, target.msgId, 1);
      fake.flushMicrotasks();
      expect(target.reactions, {me: 1});
      InnerPlaintext? sent;
      openLastSend(h, FrameType.roomMsg, crewKey).then((i) => sent = i);
      fake.flushMicrotasks();
      expect([sent!.reactsTo, sent!.reaction], [target.msgId, 1]);

      h.service.react(conv.id, target.msgId, 4); // replaces
      fake.flushMicrotasks();
      expect(target.reactions, {me: 4});

      h.service.react(conv.id, target.msgId, 4); // same again: removes
      fake.flushMicrotasks();
      expect(target.reactions, isEmpty);
      openLastSend(h, FrameType.roomMsg, crewKey).then((i) => sent = i);
      fake.flushMicrotasks();
      expect(sent!.reaction, 0);
      // Reactions never show up as chat bubbles.
      expect(conv.messages, hasLength(1));
    });
  });

  test('someone reacting to your message raises a reaction event', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      joinGroup(fake, h.service);
      h.service.sendText(testGroup, 'who is at the front?');
      fake.elapse(const Duration(seconds: 1));
      final mine = h.store.conversation(testGroup)!.messages.last;
      final kofi = h.peerNamed('Kofi');
      groupFrame(
        crewKey,
        kofi,
        InnerPlaintext.reaction(
          sender: kofi.userId,
          sentAt: 1,
          reactsTo: mine.msgId,
          reaction: 2,
        ).encode(),
      ).then(h.link.hearFrame);
      fake.flushMicrotasks();
      expect(mine.reactions, {kofi.userId: 2});
      final e = h.events.lastWhere((e) => e.kind == ChatEventKind.reaction);
      expect([e.byUserId, e.reaction, e.message], [kofi.userId, 2, mine]);
    });
  });

  test('an incoming reply keeps its quote', () {
    fakeAsync((fake) {
      final h = Harness(fake, world, identity);
      h.connect(fake);
      joinGroup(fake, h.service);
      h.service.sendText(testGroup, 'water anyone?');
      fake.elapse(const Duration(seconds: 1));
      final mine = h.store.conversation(testGroup)!.messages.last;
      final mia = h.peerNamed('Mia');
      groupFrame(
        crewKey,
        mia,
        InnerPlaintext(
          sender: mia.userId,
          sentAt: 1,
          text: 'gate C',
          replyTo: mine.msgId,
        ).encode(),
      ).then(h.link.hearFrame);
      fake.flushMicrotasks();
      final got = h.store.conversation(testGroup)!.messages.last;
      expect([got.text, got.replyTo], ['gate C', mine.msgId]);
      expect(h.store.findMessage(testGroup, got.replyTo!), mine);
    });
  });

  group('notifications', () {
    test('rules: DMs yes, #mesh only when enabled, never the open chat', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
        )..start();
        fake.flushMicrotasks();
        h.connect(fake);
        final ada = h.peerNamed('Ada');
        final dm = h.service.openDirect(h.store.peer(ada.userId)!);

        expect(n.shouldNotify(dm), isTrue);
        expect(n.shouldNotify(ChatService.meshRoomId), isFalse);
        n.meshEnabled = true;
        expect(n.shouldNotify(ChatService.meshRoomId), isTrue);
        h.store.openConversationId = dm;
        expect(n.shouldNotify(dm), isFalse);
        n.enabled = false;
        expect(n.shouldNotify(ChatService.meshRoomId), isFalse);
        n.dispose();
      });
    });

    test('an incoming DM shows name + text; an inline reply sends it', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
        )..start();
        fake.flushMicrotasks();
        h.connect(fake);
        final ada = h.peerNamed('Ada');
        final dm = h.service.openDirect(h.store.peer(ada.userId)!);
        h.store.addMessage(
          dm,
          ChatMessage(
            msgId: 77,
            text: 'are you near the stage?',
            outgoing: false,
            at: DateTime(2026),
            senderUserId: ada.userId,
            senderName: 'Ada',
          ),
        );
        fake.flushMicrotasks();
        final alert = sink.shown.single;
        expect([alert.title, alert.body], ['Ada', 'are you near the stage?']);
        expect(alert.conversationId, dm);

        n.handleResponse(
          NotificationTap(conversationId: dm, replyText: ' yes, left side '),
        );
        fake.elapse(const Duration(seconds: 1));
        final sent = h.store.conversation(dm)!.messages.last;
        expect([sent.outgoing, sent.text], [true, 'yes, left side']);
        expect(sink.cancelled, [MessageNotifier.notificationId(dm)]);
        expect(h.store.conversation(dm)!.unread, 0);
        n.dispose();
      });
    });

    test('SOS in the background rings until "I see it"', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
        )..start();
        fake.flushMicrotasks();
        h.connect(fake);
        n.didChangeAppLifecycleState(AppLifecycleState.paused);

        h.link.simulateSos();
        fake.elapse(const Duration(seconds: 1));
        final sos = sink.shown.where((a) => a.sosMsgId != null).toList();
        expect(sos, hasLength(1));
        expect(sos.single.title, contains('Mia needs help'));
        expect(sos.single.refresh, isFalse);

        // Repeats of the same SOS don't stack up new alarms.
        h.link.simulateSos();
        fake.elapse(const Duration(seconds: 1));
        expect(sink.shown.where((a) => a.sosMsgId != null), hasLength(1));

        n.handleResponse(
          NotificationTap(
            sosMsgId: sos.single.sosMsgId,
            action: PluginNotificationSink.sosAckAction,
          ),
        );
        fake.flushMicrotasks();
        expect(sink.cancelled, contains(sos.single.id));
        expect(h.store.unacknowledgedSos, isEmpty);
        expect(h.store.activeSos, hasLength(1));
        n.dispose();
      });
    });

    test('SOS with the app open: the full-screen alert rings, not a '
        'notification; it moves to a notification in the background', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
        )..start();
        fake.flushMicrotasks();
        h.connect(fake);
        h.link.simulateSos();
        fake.elapse(const Duration(seconds: 1));
        expect(sink.shown.where((a) => a.sosMsgId != null), isEmpty);

        n.didChangeAppLifecycleState(AppLifecycleState.paused);
        expect(sink.shown.where((a) => a.sosMsgId != null), hasLength(1));
        final id = sink.shown.last.id;
        n.didChangeAppLifecycleState(AppLifecycleState.resumed);
        expect(sink.cancelled, contains(id));

        // Mia is safe: nothing left ringing.
        n.didChangeAppLifecycleState(AppLifecycleState.paused);
        h.link.simulateSosSafe();
        fake.elapse(const Duration(seconds: 1));
        expect(h.store.unacknowledgedSos, isEmpty);
        expect(sink.cancelled.where((c) => c == id), hasLength(2));
        n.dispose();
      });
    });

    test('a tap opens the conversation once the UI is ready', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: FakeSink(),
        )..start();
        fake.flushMicrotasks();
        n.handleResponse(
          const NotificationTap(conversationId: ChatService.meshRoomId),
        );
        fake.flushMicrotasks();
        final opened = <String>[];
        n.attachNavigator(opened.add);
        expect(opened, [ChatService.meshRoomId]);
        n.dispose();
      });
    });
  });
}
