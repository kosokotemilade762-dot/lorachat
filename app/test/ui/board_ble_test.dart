import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/phone_mesh_link.dart';
import 'package:lorachat/link/switchable_node_link.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/ble_node_link_test.dart' show FakeTransport;
import '../link/phone_mesh_link_test.dart' show FakeAir, FakePhone;
import 'app_flow_test.dart' show settle;

void main() {
  testWidgets('Board tab: BLE problem, demo switch, radio test pongs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(1), ackLossRate: 0);
    }))!;
    final transport = FakeTransport()..permission = BlePermission.blocked;
    final link = SwitchableNodeLink(
      real: BleNodeLink(transport: transport),
      demo: FakeNodeLink(
        world: world,
        random: Random(2),
        timings: const DemoTimings(chatterMin: Duration(hours: 1)),
      ),
    );
    final repo = MemoryChatRepository();
    await repo.setSetting('nickname', 'Zoë');
    late final AppServices services;
    unawaited(createServices(
      notifications: NoNotifications(),
      link: link,
      repo: repo,
      secrets: MemorySecretStore(),
    ).then((s) => services = s));
    await tester.pump();
    await tester.pumpWidget(buildApp(services));
    await tester.pump();

    await tester.tap(find.text('Board'));
    await settle(tester);
    expect(find.text('Use the demo board'), findsOneWidget);
    expect(find.textContaining('may ask to use Bluetooth'), findsOneWidget);

    // Real board, permission blocked: explained, with a way to fix it.
    await tester.tap(find.text('Pair board'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Bluetooth permission is off'), findsOneWidget);
    await tester.tap(find.text('Open settings'));
    await tester.pump();
    expect(transport.openedSettings, 1);

    // Switch to the demo board and pair it.
    await tester.tap(find.text('Use the demo board'));
    await tester.pump();
    expect(link.usingDemo, isTrue);
    expect(find.textContaining('Bluetooth permission is off'), findsNothing);
    await tester.tap(find.text('Pair board'));
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(find.text('LoRaChat-1A2B'));
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);

    // Name it: the Board tab and the status bar show it.
    await tester.tap(find.text('Name this board'));
    await settle(tester);
    expect(find.text("Zoë's board"), findsOneWidget, reason: 'suggested');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(link.nodeName, "Zoë's board");
    expect(find.text("Zoë's board"), findsNWidgets(2));
    expect(find.text('Rename'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5)); // the message goes away
    await settle(tester);

    // Radio test: ping, and every demo board in range answers.
    // It's folded under "Advanced" (fix 1), below the air-rate card.
    expect(find.textContaining('Radio test'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Advanced'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Advanced'));
    await settle(tester);
    await tester.scrollUntilVisible(
      find.textContaining('Radio test'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.textContaining('Radio test'));
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await settle(tester);
    await tester.tap(find.textContaining('Radio test'));
    await settle(tester);
    await tester.tap(find.text('Ping all boards in range'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Sent over LoRa'), findsOneWidget);
    expect(find.text('Board 2E11'), findsOneWidget); // Ada's board
    expect(find.textContaining('RX PING from'), findsWidgets);

    await link.disconnect();
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });

  testWidgets('Board tab: Bluetooth mode on, a phone nearby, off', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(1), ackLossRate: 0);
    }))!;
    final air = FakeAir();
    final bluetooth = FakeTransport()..permission = BlePermission.blocked;
    PhoneMeshLink phone(String name, int userId) => PhoneMeshLink(
      bluetooth: name == 'me' ? bluetooth : FakeTransport(),
      transport: FakePhone(air, name),
      userId: userId,
    );
    final link = SwitchableNodeLink(
      real: BleNodeLink(transport: bluetooth),
      demo: FakeNodeLink(world: world),
      phones: phone('me', 0x11110000),
    );
    final repo = MemoryChatRepository();
    await repo.setSetting('nickname', 'Zoë');
    late final AppServices services;
    unawaited(
      createServices(
        notifications: NoNotifications(),
        link: link,
        repo: repo,
        secrets: MemorySecretStore(),
      ).then((s) => services = s),
    );
    await tester.pump();
    await tester.pumpWidget(buildApp(services));
    await tester.pump();
    await tester.tap(find.text('Board'));
    await settle(tester);

    await tester.tap(find.text('Bluetooth mode'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Bluetooth permission is off'), findsOneWidget);
    bluetooth.permission = BlePermission.granted;
    await tester.tap(find.text('Try again'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Looking for LoRaChat phones…'), findsOneWidget);

    final other = phone('other', 0x22220000);
    unawaited(other.startScan());
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.text('1 phone nearby'), findsOneWidget);
    expect(find.text('Bluetooth mode · 1 phone nearby'), findsOneWidget);

    await tester.tap(find.text('Bluetooth mode'));
    await tester.pump(const Duration(seconds: 1));
    expect(link.usingPhones, isFalse);
    expect(find.text('Pair board'), findsOneWidget);
    expect(air.links, isEmpty);

    unawaited(other.disconnect());
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    services.dispose();
    other.dispose();
    await tester.pump(const Duration(seconds: 1));
  });
}
