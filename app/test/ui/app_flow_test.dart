import 'dart:async';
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
    'first run: random nickname, Find my board, tap the board, pick someone, send',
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
      unawaited(createServices(
        notifications: NoNotifications(),
        link: link,
        repo: MemoryChatRepository(),
        secrets: MemorySecretStore(),
      ).then((s) => services = s));
      await tester.pump();
      await tester.pumpWidget(buildApp(services));
      await tester.pump();

      // First run: the intro tutorial comes first; skip it.
      expect(find.text('Chat with no signal'), findsOneWidget);
      await tester.tap(find.text('Skip'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // First run (fix 1): a random nickname is already there.
      expect(find.text('Hi! People nearby will see you as'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isNotEmpty);
      // Tap 1: find my board (saves the name, scans on the Board tab).
      await tester.tap(find.text('Find my board'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Looking for nearby boards...'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      // Tap 2: the board. It connects and asks who to write to.
      await tester.tap(find.text('LoRaChat-1A2B'));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Board 1A2B'), findsOneWidget); // status bar
      await settle(tester);
      expect(find.text('Join or create a room'), findsOneWidget);
      expect(find.text('Scan an invite'), findsOneWidget);
      expect(find.textContaining('#mesh'), findsNothing);
      await tester.pump(const Duration(seconds: 2)); // announces arrive

      // Tap 3: someone nearby.
      await tester.ensureVisible(find.text('Ada').last);
      await tester.pump();
      await tester.tap(find.text('Ada').last);
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'testing from the pit');
      await tester.pump(); // send button enables on the next frame
      await tester.tap(find.bySemanticsLabel('Send'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.bySemanticsLabel(RegExp('With the board|Waiting for the board')),
        findsWidgets,
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.bySemanticsLabel(RegExp('On air|Delivered')), findsWidgets);
      // A direct message is a success once their receipt is back.
      await tester.pump(const Duration(seconds: 2));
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
