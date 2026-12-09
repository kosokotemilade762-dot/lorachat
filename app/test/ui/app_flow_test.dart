import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

/// Advances past a page transition and builds the frame that removes the old page.
Future<void> settle(WidgetTester tester) async {
  await tester.pump(); // first frame starts the transition's ticker
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
}

void main() {
  testWidgets(
    'onboard, pair a demo board, open #mesh, send, see it transmitted',
    (tester) async {
      // Argon2 needs real async: warm its memo (and build the demo world) in real
      // time, then create the services on the test's fake clock so their events and
      // timers run in the same zone as the widgets.
      final world = (await tester.runAsync(() async {
        await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
        return DemoWorld.create(random: Random(1), ackLossRate: 0);
      }))!;
      final link = FakeNodeLink(
        world: world,
        random: Random(2),
        // No background chatter so the empty state is deterministic.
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
      await tester.pumpWidget(buildApp(services));
      await tester.pump();

      // First run: the tour, then the nickname.
      expect(find.text('Chat when there\'s no signal'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await settle(tester);
      expect(find.text('Pair your board once'), findsOneWidget);
      await tester.tap(find.text('Back'));
      await settle(tester);
      expect(find.text('Chat when there\'s no signal'), findsOneWidget);
      for (var i = 0; i < 6; i++) {
        await tester.tap(find.text('Next'));
        await settle(tester);
      }
      expect(find.text('Good to know'), findsOneWidget);
      await tester.tap(find.text('Pick your name'));
      await settle(tester);
      expect(find.text('What should people call you?'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Zoë');
      await tester.pump();
      await tester.tap(find.text('Get on the air'));
      await settle(tester);

      // No board yet.
      expect(find.text("Let's find your radio"), findsOneWidget);
      expect(find.text('No board'), findsOneWidget);
      await tester.tap(find.text('Pair board'));
      await settle(tester);

      // Board tab -> scan.
      await tester.tap(find.text('Pair board'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Looking for nearby boards...'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text('LoRaChat-1A2B'));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Board 1A2B'), findsOneWidget); // status bar
      await tester.pump(const Duration(seconds: 2)); // announces arrive

      // Chats tab: nothing said yet.
      await tester.tap(find.text('Chats'));
      await settle(tester);
      expect(find.text("Nobody's said anything yet"), findsOneWidget);
      await tester.tap(find.text('New message'));
      await settle(tester);
      expect(find.text('Ada'), findsOneWidget);
      expect(find.text('Join or create a room'), findsOneWidget);
      await tester.tap(find.text('#mesh'));
      await settle(tester);
      expect(find.text('Public · anyone nearby can read'), findsOneWidget);

      // Send (really encrypted with the #mesh key now).
      await tester.enterText(find.byType(TextField), 'testing from the pit');
      await tester.pump(); // send button enables on the next frame
      await tester.tap(find.bySemanticsLabel('Send'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.bySemanticsLabel(RegExp('Sending to board')), findsWidgets);
      await tester.pump(const Duration(seconds: 1));
      expect(find.bySemanticsLabel(RegExp('Sent over radio')), findsWidgets);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text("You're on the air"), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text("You're on the air"), findsNothing);

      // Tear down timers owned outside the widget tree.
      await services.link.disconnect();
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpWidget(const SizedBox());
      services.dispose();
    },
  );
}
