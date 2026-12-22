import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/screens/contact_screen.dart';

import 'app_flow_test.dart' show settle;

/// Scrolls the profile page until [f] shows.
Future<void> reveal(WidgetTester tester, Finder f, {bool up = false}) async {
  await tester.scrollUntilVisible(
    f,
    up ? -200 : 200,
    scrollable: find
        .descendant(
          of: find.byType(ContactScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await settle(tester);
}

void main() {
  testWidgets('People: verify Ada in person, then her key changes', (
    tester,
  ) async {
    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(1), ackLossRate: 0);
    }))!;
    final link = FakeNodeLink(
      world: world,
      random: Random(2),
      timings: const DemoTimings(chatterMin: Duration(hours: 1)),
    );
    late final AppServices services;
    createServices(
      notifications: NoNotifications(),
      link: link,
      repo: MemoryChatRepository(),
      secrets: MemorySecretStore(),
    ).then((s) => services = s);
    await tester.pump();
    services.settings.setNickname('Zoë');
    await tester.pump();
    await tester.pumpWidget(buildApp(services));
    await tester.pump();

    link.startScan();
    await tester.pump(const Duration(seconds: 3));
    link.connect(link.discovered.first);
    await tester.pump(const Duration(seconds: 4)); // announces arrive

    await tester.tap(find.text('People'));
    await settle(tester);
    expect(find.text('Ada'), findsOneWidget);
    expect(find.text('Sam'), findsOneWidget);
    expect(find.bySemanticsLabel('Verified'), findsNothing);

    // Contact screen -> compare fingerprints -> they match.
    await tester.tap(find.text('Ada'));
    await settle(tester);
    await reveal(tester, find.text('Compare fingerprints instead'));
    expect(find.text('Not verified'), findsOneWidget);
    await tester.tap(find.text('Compare fingerprints instead'));
    await settle(tester);
    expect(find.text('Compare with Ada'), findsOneWidget);
    await tester.tap(find.text('They match'));
    await settle(tester);
    expect(find.text('Verified in person'), findsOneWidget);
    await reveal(tester, find.bySemanticsLabel('Verified'), up: true);
    expect(find.bySemanticsLabel('Verified'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);

    // Ada reinstalls: same name and board, new key -> warning, listed first.
    link.simulateKeyChange();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.text('Ada'), findsNWidgets(2));
    expect(find.text('New key · verify before trusting'), findsOneWidget);
    await tester.tap(find.text('New key · verify before trusting'));
    await settle(tester);
    expect(find.text('New key for "Ada"'), findsOneWidget);
    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    expect(find.text('New key for "Ada"'), findsNothing);
    await reveal(tester, find.text('Not verified')); // the new key isn't
    expect(find.text('Not verified'), findsOneWidget);

    await services.link.disconnect();
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });

  testWidgets('People: 60 people in one group, the list scrolls to the last', (
    tester,
  ) async {
    // Fix 6: a group is a shared key, not a list of members: no cap.
    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(1), ackLossRate: 0);
    }))!;
    final link = FakeNodeLink(
      world: world,
      random: Random(2),
      timings: const DemoTimings(chatterMin: Duration(hours: 1)),
    );
    late final AppServices services;
    createServices(
      notifications: NoNotifications(),
      link: link,
      repo: MemoryChatRepository(),
      secrets: MemorySecretStore(),
    ).then((s) => services = s);
    await tester.pump();
    services.settings.setNickname('Zoë');
    await tester.pump();
    for (var i = 0; i < 60; i++) {
      services.store.upsertPeer(
        Peer(
          userId: 0x10000000 + i,
          nickname: 'Fan ${i.toString().padLeft(2, '0')}',
          nodeId: 0x2000 + i,
          publicKey: Uint8List(32)..fillRange(0, 32, i + 1),
          lastSeen: DateTime.now().subtract(Duration(seconds: i)),
          rssi: -60 - i,
        ),
      );
    }
    await tester.pumpWidget(buildApp(services));
    await tester.pump();
    await tester.tap(find.text('People'));
    await settle(tester);
    expect(find.text('Fan 00'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Fan 59'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Fan 59'), findsOneWidget);
    expect(services.store.peers, hasLength(greaterThanOrEqualTo(60)));

    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });
}
