// A message another phone brought later says so (missed-messages.md part C).
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;

void main() {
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
