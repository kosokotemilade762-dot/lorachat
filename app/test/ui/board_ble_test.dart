import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/switchable_node_link.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../link/ble_node_link_test.dart' show FakeTransport;
import 'app_flow_test.dart' show settle;

void main() {
  testWidgets('Board tab: BLE problem, no demo switch, radio test pongs', (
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
    createServices(
      notifications: NoNotifications(),
      link: link,
      repo: repo,
      secrets: MemorySecretStore(),
    ).then((s) => services = s);
    await tester.pump();
    await tester.pumpWidget(buildApp(services));
    await tester.pump();

    await tester.tap(find.text('Board'));
    await settle(tester);
    // Demo mode is gone from phones (DECISIONS #68).
    expect(find.text('Use the demo board'), findsNothing);
    expect(find.textContaining('may ask to use Bluetooth'), findsOneWidget);

    // Real board, permission blocked: explained, with a way to fix it.
    await tester.tap(find.text('Pair board'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Bluetooth permission is off'), findsOneWidget);
    await tester.tap(find.text('Open settings'));
    await tester.pump();
    expect(transport.openedSettings, 1);

    // Tests still drive the demo board through the link itself.
    await link.setUseDemo(true);
    await tester.pump();
    expect(link.usingDemo, isTrue);
    expect(find.textContaining('Bluetooth permission is off'), findsNothing);
    await tester.tap(find.text('Pair board'));
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(find.text('LoRaChat-1A2B'));
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);

    // Name the board, like naming earbuds (DECISIONS #69).
    expect(find.text('Name this board'), findsOneWidget);
    await tester.tap(find.text('Name it'));
    await settle(tester);
    expect(find.text('Name your board'), findsOneWidget);
    expect(find.text("Zoë's board"), findsOneWidget); // suggested
    await tester.tap(find.text('Save'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Name this board'), findsNothing);
    expect(find.text("Zoë's board"), findsWidgets); // status bar + Board tab
    expect(find.text('Rename'), findsOneWidget);
    // Board settings (Phase 7): the owner can lock it; hops are adjustable.
    expect(find.text('Passkey lock'), findsOneWidget);
    expect(find.text('Turn on'), findsOneWidget);
    expect(find.text('Hops'), findsOneWidget);
    expect(link.nodeName?.name, "Zoë's board");
    expect(link.nodeName?.owner, services.store.me.userId);
    // Let the snackbar time out and slide away.
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SnackBar), findsNothing);

    // Radio test: ping, and every demo board in range answers.
    // (Board settings sit above it now: scroll down until it's built.)
    await tester.dragUntilVisible(
      find.textContaining('Radio test'),
      find.byType(ListView).first,
      const Offset(0, -300),
    );
    await tester.ensureVisible(find.textContaining('Radio test'));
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
}
