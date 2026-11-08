import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/main.dart';

/// Advances past a page transition and builds the frame that removes the old page.
Future<void> settle(WidgetTester tester) async {
  await tester.pump(); // first frame starts the transition's ticker
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
}

void main() {
  testWidgets('pair a demo board, open #mesh, send, see it transmitted', (
    tester,
  ) async {
    final link = FakeNodeLink(
      world: DemoWorld(meshRoomTag: demoMeshRoomTag, random: Random(1)),
      random: Random(2),
      // No background chatter so the empty state is deterministic.
      timings: const DemoTimings(chatterMin: Duration(hours: 1)),
    );
    final store = ChatStore(
      me: const LocalUser(userId: 0x0BADCAFE, nickname: 'You'),
    );
    await tester.pumpWidget(buildApp(link: link, store: store));
    await tester.pump();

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
    expect(find.text('LoRaChat-1A2B'), findsOneWidget);
    await tester.tap(find.text('LoRaChat-1A2B'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Board 1A2B'), findsOneWidget); // status bar
    expect(find.text('Node ID'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2)); // announces arrive

    // Chats tab: nothing said yet.
    await tester.tap(find.text('Chats'));
    await settle(tester);
    expect(find.text("Nobody's said anything yet"), findsOneWidget);
    await tester.tap(find.text('New message'));
    await settle(tester);
    expect(find.text('Ada'), findsOneWidget);
    await tester.tap(find.text('#mesh'));
    await settle(tester);

    // Send.
    await tester.enterText(find.byType(TextField), 'testing from the pit');
    await tester.pump(); // send button enables on the next frame
    await tester.tap(find.bySemanticsLabel('Send'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.bySemanticsLabel(RegExp('Sending to board')), findsWidgets);
    await tester.pump(const Duration(seconds: 1));
    expect(find.bySemanticsLabel(RegExp('Sent over radio')), findsWidgets);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.text("You're on the air"),
      findsOneWidget,
    ); // first-success celebration
    await tester.pump(const Duration(seconds: 4));
    expect(find.text("You're on the air"), findsNothing);

    // Tear down timers owned outside the widget tree.
    await link.disconnect();
    await tester.pumpWidget(const SizedBox());
    link.dispose();
  });
}
