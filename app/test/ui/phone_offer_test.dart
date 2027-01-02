import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_mesh_link.dart';
import 'package:lorachat/link/switchable_node_link.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/message_notifier.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';

import '../link/ble_node_link_test.dart' show FakeTransport;
import '../link/phone_mesh_link_test.dart' show FakeAir, FakePhone;
import '../support/fake_relays.dart';
import 'app_flow_test.dart' show settle;

class _Shown extends NoNotifications {
  final alerts = <int, MessageAlert>{};
  @override
  Future<void> show(MessageAlert a) async => alerts[a.id] = a;
  @override
  Future<void> cancel(int id) async => alerts.remove(id);
}

const _asks = "Your board isn't connected";

/// The app with a board that just went away.
class OfferApp {
  final board = FakeTransport();
  final sink = _Shown();
  late final SwitchableNodeLink link;
  late final AppServices services;

  Future<void> start(
    WidgetTester tester, {
    Size? size,
    String? theme,
    PhoneMeshLink Function(FakeTransport)? phones,
    FakeRelays? relays,
  }) async {
    tester.view.physicalSize = (size ?? const Size(360, 780)) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(1), ackLossRate: 0);
    }))!;
    link = SwitchableNodeLink(
      real: BleNodeLink(transport: board),
      demo: FakeNodeLink(world: world),
      phones:
          phones?.call(board) ??
          PhoneMeshLink(
            bluetooth: board,
            transport: FakePhone(FakeAir(), 'me'),
            userId: 0x11110000,
          ),
    );
    final repo = MemoryChatRepository();
    await repo.setSetting('nickname', 'Zoë');
    if (theme != null) await repo.setSetting('theme', theme);
    unawaited(
      createServices(
        notifications: sink,
        link: link,
        repo: repo,
        secrets: MemorySecretStore(),
        relays: relays?.forPhone('me'),
        signNotes: fakeSign,
      ).then((s) => services = s),
    );
    await tester.pump();
  }

  Future<void> connect(WidgetTester tester) async {
    unawaited(
      link.real.connect(
        const DiscoveredBoard(id: 'b', name: 'LoRaChat-1A2B', rssi: -50),
      ),
    );
    await wait(tester, 2);
    expect(link.state, LinkState.connected);
  }

  Future<void> drop(WidgetTester tester) async {
    board
      ..failConnect = true
      ..drop();
    await wait(tester, 32);
  }

  /// A group to have open.
  static const crew = 'room:#crew';
  void joinCrew() =>
      services.store.ensureRoom(crew, '#crew', 7, joined: true);

  static Future<void> wait(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Future<void> stop(WidgetTester tester) async {
    unawaited(link.setUsePhones(false));
    unawaited(link.disconnect());
    await wait(tester, 3);
    await tester.pumpWidget(const SizedBox());
    services.dispose();
    await wait(tester, 1);
  }
}

void main() {
  testWidgets('asks in the open chat; Not now, Use Bluetooth, back on LoRa', (
    tester,
  ) async {
    final app = OfferApp();
    await app.start(tester);
    await tester.pumpWidget(buildApp(app.services));
    await tester.pump();
    await app.connect(tester);
    await app.drop(tester);
    expect(find.text(_asks), findsOneWidget);
    expect(app.sink.alerts, isEmpty, reason: 'the app is open');
    expect(app.link.usingPhones, isFalse);

    await tester.ensureVisible(find.text('How it works'));
    await tester.tap(find.text('How it works'));
    await settle(tester);
    expect(find.text('How Bluetooth mode works'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);

    await tester.tap(find.text('Not now'));
    await settle(tester);
    expect(find.text(_asks), findsNothing);
    // Later, from an open chat.
    app.joinCrew();
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const ThreadScreen(conversationId: OfferApp.crew),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('Use Bluetooth').last);
    await settle(tester);
    expect(app.link.usingPhones, isTrue);
    expect(find.text('Bluetooth mode · looking…'), findsOneWidget);
    expect(find.byType(ThreadScreen), findsOneWidget, reason: 'same chat');

    app.board.failConnect = false;
    await OfferApp.wait(tester, 35);
    expect(app.link.usingPhones, isFalse);
    expect(find.text('Board 1A2B'), findsWidgets);
    await app.stop(tester);
  });

  testWidgets('the return to the board is announced', (tester) async {
    final app = OfferApp();
    await app.start(tester);
    await tester.pumpWidget(buildApp(app.services));
    await tester.pump();
    unawaited(app.link.setUsePhones(true));
    await OfferApp.wait(tester, 2);
    expect(find.textContaining('Back on LoRa'), findsNothing);
    await app.connect(tester);
    expect(find.text('Board connected. Back on LoRa.'), findsOneWidget);
    await app.stop(tester);
  });

  testWidgets('small phone, keyboard open: the card leaves room for the chat', (
    tester,
  ) async {
    final app = OfferApp();
    await app.start(tester, size: const Size(360, 640));
    tester.view.viewInsets = const FakeViewPadding(bottom: 260 * 3);
    await tester.pumpWidget(buildApp(app.services));
    app.joinCrew();
    await tester.pump();
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const ThreadScreen(conversationId: OfferApp.crew),
        ),
      ),
    );
    await app.connect(tester);
    await OfferApp.wait(tester, 1);
    await app.drop(tester);
    expect(find.text(_asks), findsOneWidget);
    expect(find.text('Use Bluetooth').hitTestable(), findsOneWidget);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    expect(find.text('How it works'), findsNothing, reason: 'the short one');
    expect(tester.takeException(), isNull);
    await app.stop(tester);
  });

  testWidgets('sideways with the keyboard open: typing goes first', (
    tester,
  ) async {
    final app = OfferApp();
    await app.start(tester, size: const Size(780, 480));
    await tester.pumpWidget(buildApp(app.services));
    await tester.pump();
    await app.connect(tester);
    await app.drop(tester);
    expect(find.text(_asks), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 200 * 3);
    await settle(tester);
    expect(find.text(_asks), findsNothing);
    tester.view.viewInsets = FakeViewPadding.zero;
    await settle(tester);
    expect(find.text(_asks), findsOneWidget);
    expect(tester.takeException(), isNull);
    await app.stop(tester);
  });

  testWidgets('phone locked: a notification asks, and goes with the answer', (
    tester,
  ) async {
    final app = OfferApp();
    await app.start(tester);
    await app.connect(tester);
    final notifier = app.services.notifier;
    await app.drop(tester);
    expect(app.sink.alerts, isEmpty, reason: 'the card asks');
    notifier.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(app.sink.alerts, hasLength(1), reason: 'locked, not answered');
    notifier.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(app.sink.alerts, isEmpty);
    notifier.didChangeAppLifecycleState(AppLifecycleState.paused);
    final alert = app.sink.alerts.values.single;
    expect(alert.title, _asks);
    expect(alert.canReply, isFalse);
    unawaited(app.services.location.startSos());
    await tester.pump();
    expect(app.sink.alerts, isEmpty, reason: 'not during an SOS');
    unawaited(app.services.location.cancelSos());
    await tester.pump();
    expect(app.sink.alerts, hasLength(1));
    app.services.phoneOffer.use();
    await tester.pump();
    expect(app.sink.alerts, isEmpty);
    await app.stop(tester);
  });
}
