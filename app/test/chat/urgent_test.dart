// Urgent messages (fix 10, PROTOCOL.md §3.6.1, DECISIONS #79): repeat every
// 30 s until opened, rate-limited per sender, DMs and private rooms only.
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/notify/message_notifier.dart';
import 'package:lorachat/notify/urgent_alerts.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/secret_store.dart';

import 'chat_service_test.dart' show Harness;
import 'replies_reactions_test.dart' show FakeSink, openLastSend;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UrgentAlerts', () {
    late List<(String, int)> shown;
    late List<String> cancelled;
    late Set<String> opened;

    UrgentAlerts make(FakeAsync fake) {
      shown = [];
      cancelled = [];
      opened = {};
      return UrgentAlerts(
        now: () => fake.getClock(DateTime(2026, 12, 16)).now(),
        show: (c, n) => shown.add((c, n)),
        cancel: cancelled.add,
        isOpened: opened.contains,
      );
    }

    test('shows at once, then every 30 s until the chat is opened', () {
      fakeAsync((fake) {
        final u = make(fake);
        expect(u.onUrgent('dm:1', 1), isTrue);
        expect(shown, [('dm:1', 0)]);
        fake.elapse(const Duration(seconds: 29));
        expect(shown, hasLength(1));
        fake.elapse(const Duration(seconds: 1));
        expect(shown.last, ('dm:1', 1));
        fake.elapse(const Duration(seconds: 60));
        expect(shown.map((s) => s.$2), [0, 1, 2, 3]);
        opened.add('dm:1');
        fake.elapse(const Duration(seconds: 30));
        expect(shown, hasLength(4), reason: 'opened: no more repeats');
        expect(cancelled, ['dm:1']);
        expect(u.running, isEmpty);
        fake.elapse(const Duration(minutes: 10));
        expect(shown, hasLength(4));
      });
    });

    test('stop() (notification tapped) ends it at once', () {
      fakeAsync((fake) {
        final u = make(fake);
        u.onUrgent('dm:1', 1);
        fake.elapse(const Duration(seconds: 35));
        u.stop('dm:1');
        expect(cancelled, ['dm:1']);
        fake.elapse(const Duration(minutes: 5));
        expect(shown, hasLength(2));
      });
    });

    test('gives up after 20 repeats (10 minutes), leaving the last one', () {
      fakeAsync((fake) {
        final u = make(fake);
        u.onUrgent('dm:1', 1);
        fake.elapse(const Duration(minutes: 30));
        expect(shown, hasLength(21));
        expect(cancelled, isEmpty);
        expect(u.running, isEmpty);
      });
    });

    test('one alert per sender per 10 minutes; other senders unaffected', () {
      fakeAsync((fake) {
        final u = make(fake);
        expect(u.onUrgent('dm:1', 1), isTrue);
        fake.elapse(const Duration(minutes: 3));
        expect(u.onUrgent('dm:1', 1), isFalse);
        expect(u.onUrgent('room:#crew', 1), isFalse, reason: 'same sender');
        expect(u.onUrgent('dm:2', 2), isTrue);
        fake.elapse(const Duration(minutes: 7));
        expect(u.onUrgent('dm:1', 1), isTrue);
        u.dispose();
      });
    });
  });

  group('with the app', () {
    late DemoWorld world;
    late Identity identity;

    setUp(() async {
      world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
      identity = await IdentityStore(MemorySecretStore())
          .loadOrCreate(random: Random(9));
    });

    ChatMessage incoming(int id, int from, String name, {bool urgent = true}) =>
        ChatMessage(
          msgId: id,
          text: 'call me now',
          outgoing: false,
          at: DateTime(2026),
          senderUserId: from,
          senderName: name,
          urgent: urgent,
        );

    test('an urgent DM alerts loudly, repeats, and stops once read', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
          now: () => fake.getClock(DateTime(2026, 12, 16)).now(),
        )..start();
        fake.flushMicrotasks();
        h.connect(fake);
        final ada = h.peerNamed('Ada');
        final dm = h.service.openDirect(h.store.peer(ada.userId)!);
        h.store.addMessage(dm, incoming(1, ada.userId, 'Ada'));
        fake.flushMicrotasks();
        final first = sink.shown.single;
        expect(first.urgent, isTrue);
        expect(first.loud, isTrue);
        expect(first.title, '‼️ Urgent from Ada');
        expect(first.body, 'call me now');
        fake.elapse(const Duration(seconds: 61));
        expect(sink.shown.where((a) => a.urgent), hasLength(3));

        h.store.markRead(dm); // opened the chat
        fake.elapse(const Duration(seconds: 30));
        expect(
          sink.cancelled,
          contains(MessageNotifier.urgentNotificationId(dm)),
        );
        fake.elapse(const Duration(minutes: 5));
        expect(sink.shown.where((a) => a.urgent), hasLength(3));

        // Ada again 2 minutes later: an ordinary notification this time.
        h.store.addMessage(dm, incoming(2, ada.userId, 'Ada'));
        fake.flushMicrotasks();
        expect(sink.shown.last.urgent, isFalse);
        n.dispose();
      });
    });

    test('with "Hide message text" on, no notification says what it is', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
        )..start();
        n
          ..hideText = true
          ..meshEnabled = true;
        fake.flushMicrotasks();
        h.connect(fake);
        sink.shown.clear();
        final ada = h.peerNamed('Ada');
        final dm = h.service.openDirect(h.store.peer(ada.userId)!);
        h.store.addMessage(dm, incoming(1, ada.userId, 'Ada'));
        h.store.addMessage(
          ChatService.meshRoomId,
          incoming(2, ada.userId, 'Ada'),
        );
        fake.flushMicrotasks();
        expect(sink.shown.length, greaterThanOrEqualTo(2));
        for (final a in sink.shown) {
          expect('${a.title} ${a.body}', isNot(contains('call me now')));
        }
        expect(sink.shown.first.title, contains('Ada'));
        n.dispose();
      });
    });

    test('urgent in #mesh is an ordinary message (no repeating alert)', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        final sink = FakeSink();
        final n = MessageNotifier(
          store: h.store,
          service: h.service,
          sink: sink,
        )..start();
        n.meshEnabled = true;
        fake.flushMicrotasks();
        final ada = h.peerNamed('Ada');
        h.store.addMessage(
          ChatService.meshRoomId,
          incoming(3, ada.userId, 'Ada'),
        );
        fake.flushMicrotasks();
        expect(sink.shown.single.urgent, isFalse);
        fake.elapse(const Duration(minutes: 2));
        expect(sink.shown, hasLength(1));
        n.dispose();
      });
    });

    test('long-press send: the DM goes out as URGENT; #mesh says no', () {
      fakeAsync((fake) {
        final h = Harness(fake, world, identity);
        h.connect(fake);
        final ada = h.peerNamed('Ada');
        final dm = h.service.openDirect(h.store.peer(ada.userId)!);
        String? err = 'not yet';
        h.service
            .sendText(dm, 'come to gate B', urgent: true)
            .then((e) => err = e);
        fake.elapse(const Duration(seconds: 1));
        expect(err, isNull);
        expect(h.store.conversation(dm)!.messages.last.urgent, isTrue);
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
        expect(inner!.urgent, isTrue);
        expect(inner!.text, 'come to gate B');

        h.service
            .sendText(ChatService.meshRoomId, 'hey', urgent: true)
            .then((e) => err = e);
        fake.flushMicrotasks();
        expect(err, contains('direct messages and private rooms'));
        h.link.disconnect();
        h.service.dispose();
      });
    });
  });
}
