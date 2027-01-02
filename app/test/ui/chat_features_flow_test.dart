import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/ui/widgets/message_bubble.dart';
import 'package:lorachat/ui/widgets/message_effects.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;

ChatMessage effectMessage(MessageEffect e, {String s = 'the secret'}) =>
    ChatMessage(
      msgId: 1,
      text: s,
      outgoing: false,
      at: DateTime(2026, 12, 22, 20),
      senderUserId: 2,
      senderName: 'Ada',
      status: DeliveryStatus.delivered,
      effect: e,
    );

Widget host(Widget child, {bool reduced = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(
      size: const Size(400, 800),
      disableAnimations: reduced,
    ),
    child: Scaffold(body: child),
  ),
);

void main() {
  for (final reduced in [false, true]) {
    for (final e in MessageEffect.values) {
      testWidgets('${e.label} plays once, then ends (reduced: $reduced)', (
        tester,
      ) async {
        final m = effectMessage(e);
        var seen = 0;
        await tester.pumpWidget(
          host(
            reduced: reduced,
            StatefulBuilder(
              builder: (context, setState) => MessageBubble(
                message: m,
                status: m.status,
                onEffectSeen: () {
                  seen++;
                  setState(() => m.effectSeen = true);
                },
              ),
            ),
          ),
        );
        for (var i = 0; i < 80; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        if (e == MessageEffect.none) {
          expect(seen, 0);
        } else if (e == MessageEffect.hidden) {
          expect(seen, 0);
          expect(find.byType(HiddenText), findsOneWidget);
          expect(find.bySemanticsLabel(RegExp('the secret')), findsNothing);
          await tester.tap(find.byType(HiddenText));
          await tester.pump();
          expect(seen, 1);
          expect(find.byType(HiddenText), findsNothing);
        } else {
          expect(seen, 1);
          await tester.tap(find.text('Replay'));
          for (var i = 0; i < 80; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expect(seen, 1);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a pin bar jumps, a notice and a poll show', (tester) async {
    final s = await startApp(tester, extra: 60);
    const id = 'room:#crew';
    s.store
      ..setPin(id, const MessagePin(msgId: 103, at: 1, on: true, by: 2), now: 2)
      ..setPin(id, const MessagePin(msgId: 5, at: 2, on: true, by: 2), now: 2)
      ..addMessage(
        id,
        ChatMessage(
          msgId: 700,
          text: '📊 Food?',
          outgoing: false,
          at: DateTime(2026, 12, 22, 21),
          senderUserId: 2,
          senderName: 'Ada',
          status: DeliveryStatus.delivered,
          poll: PollState(
            question: 'Food?',
            choices: ['Tacos', 'Pizza'],
            votes: {2: (1, 9)},
          ),
        ),
      )
      ..addNotice(
        id,
        ChatMessage(
          msgId: 701,
          text: 'Ada turned off disappearing messages',
          outgoing: false,
          at: DateTime(2026, 12, 22, 21),
          senderUserId: 2,
          senderName: 'Ada',
          notice: true,
        ),
      );
    await tester.pump();
    await tester.tap(find.text('#crew'));
    await settle(tester);
    expect(find.text('Ada turned off disappearing messages'), findsOneWidget);
    expect(find.text('1 vote this phone has heard'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Pizza, 1 vote: Ada')), findsOneWidget);
    expect(find.text("Pinned message isn't on this phone"), findsOneWidget);
    await tester.tap(find.text('filler number 3'));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // In the bar and in the list.
    expect(find.text('filler number 3'), findsNWidgets(2));
    await stopApp(tester, s);
  });

  testWidgets('long-press offers Pin; options offer the timer', (tester) async {
    final s = await startApp(tester);
    await tester.tap(find.text('#crew'));
    await settle(tester);
    await tester.longPress(find.text('meet at gate C'));
    await settle(tester);
    expect(find.text('Pin'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
    await tester.tap(find.byTooltip('Chat options'));
    await settle(tester);
    await tester.tap(find.text('Disappearing messages'));
    await settle(tester);
    expect(find.text('8 hours'), findsOneWidget);
    expect(find.textContaining('screenshots'), findsOneWidget);
    await stopApp(tester, s);
  });

}
