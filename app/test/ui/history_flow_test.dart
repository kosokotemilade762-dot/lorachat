// A message another phone brought later says so (missed-messages.md part C).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/models.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;

void main() {
  testWidgets('"Get the last 5": offered, asking, nothing, closed', (
    tester,
  ) async {
    const room = 'room:#crew';
    final s = await startApp(tester);
    await tester.tap(find.text('#crew'));
    await settle(tester);
    const offer = 'You may have missed messages';
    expect(find.text(offer), findsNothing);
    final state = s.service.catchUp;
    state.value = {room: CatchUp.mayMiss};
    await settle(tester);
    expect(find.text(offer), findsOneWidget);

    // No board yet: it says why, and can be tried again.
    await tester.tap(find.text('Get the last 5'));
    await settle(tester);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(state.value[room], CatchUp.mayMiss);

    state.value = {room: CatchUp.asking};
    await settle(tester);
    expect(find.text('Asking…'), findsOneWidget);
    expect(find.text('Get the last 5'), findsNothing);
    state.value = {room: CatchUp.nothing};
    await settle(tester);
    expect(find.text('Nobody in range had more'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await settle(tester);
    expect(find.text('Nobody in range had more'), findsNothing);
    await stopApp(tester, s);
  });

  testWidgets('a missed message is marked, also after a restart', (
    tester,
  ) async {
    final s = await startApp(tester);
    final chat = s.store.conversation('room:#crew')!;
    s.store.addMessage(
      chat.id,
      ChatMessage(
        msgId: 77,
        text: 'we moved to gate D',
        outgoing: false,
        at: chat.messages.last.at.subtract(const Duration(minutes: 5)),
        senderUserId: 2,
        senderName: 'Ada',
        status: DeliveryStatus.delivered,
        missedFrom: 'Kofi',
      ),
    );
    expect(chat.messages.first.msgId, 77);
    await settle(tester);
    // The list still shows the newest one.
    expect(find.text('we moved to gate D'), findsNothing);
    await tester.tap(find.text('#crew'));
    await settle(tester);
    expect(find.text("Missed · from Kofi's phone"), findsOneWidget);
    expect(
      ChatMessage.decodeExtra(chat.messages.first.encodeExtra()).missedFrom,
      'Kofi',
    );
    await stopApp(tester, s);
  });
}
