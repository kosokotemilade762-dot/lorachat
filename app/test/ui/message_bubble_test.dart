import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/theme/app_theme.dart';
import 'package:lorachat/ui/format.dart';
import 'package:lorachat/ui/widgets/message_bubble.dart';

ChatMessage msg() => ChatMessage(
  msgId: 1,
  text: 'hello',
  outgoing: true,
  at: DateTime(2026),
  senderUserId: 1,
  senderName: 'You',
);

Widget host(
  DeliveryStatus s, {
  VoidCallback? onRetry,
  bool reduced = false,
}) => MaterialApp(
  theme: AppTheme.dark(),
  // Keep the real screen size; only toggle the OS "remove animations" setting.
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: child!,
  ),
  home: Scaffold(
    body: MessageBubble(message: msg(), status: s, onRetry: onRetry),
  ),
);

void main() {
  for (final reduced in [false, true]) {
    final tag = reduced ? ' (reduced motion)' : '';

    testWidgets('every state renders with its label$tag', (tester) async {
      const labels = {
        DeliveryStatus.queued: 'Waiting for the board',
        DeliveryStatus.handed: 'With the board',
        DeliveryStatus.transmitted: 'On air',
        DeliveryStatus.delivered: 'Delivered',
        DeliveryStatus.failed: 'Not delivered',
      };
      for (final e in labels.entries) {
        await tester.pumpWidget(host(e.key, onRetry: () {}, reduced: reduced));
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel(RegExp(e.value)),
          findsWidgets,
          reason: e.key.name,
        );
      }
    });

    testWidgets(
      'queued -> transmitted -> delivered -> failed animates and settles$tag',
      (tester) async {
        for (final s in DeliveryStatus.values) {
          await tester.pumpWidget(host(s, onRetry: () {}, reduced: reduced));
          await tester.pump(
            const Duration(milliseconds: 50),
          ); // mid-animation frame
          await tester.pumpAndSettle();
        }
        expect(find.text('Tap to retry'), findsOneWidget);
      },
    );
  }

  testWidgets('queued bubble is at ~60% opacity', (tester) async {
    await tester.pumpWidget(host(DeliveryStatus.queued));
    await tester.pumpAndSettle();
    final opacity = tester.widget<AnimatedOpacity>(
      find.byType(AnimatedOpacity).first,
    );
    expect(opacity.opacity, 0.6);
  });

  testWidgets('failed bubble: tap to retry calls back, target >= 48dp', (
    tester,
  ) async {
    var retried = 0;
    await tester.pumpWidget(
      host(DeliveryStatus.failed, onRetry: () => retried++),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tap to retry'));
    expect(retried, 1);
    final size = tester.getSize(find.byType(GestureDetector).first);
    expect(size.height, greaterThanOrEqualTo(48));
  });

  group('send and receive times (PROTOCOL.md §3.6)', () {
    final got = DateTime(2026, 12, 16, 21, 52);
    ChatMessage incoming(DateTime? sent) => ChatMessage(
      msgId: 1,
      text: 'hi',
      outgoing: false,
      at: got,
      senderUserId: 9,
      senderName: 'Ada',
      status: DeliveryStatus.delivered,
      sentAt: sent,
    );

    test('arrived within a minute: still both times', () {
      expect(
        formatMessageTimes(incoming(got)),
        'sent 21:52 · received 21:52',
      );
      expect(
        formatMessageTimes(incoming(got.subtract(const Duration(seconds: 59)))),
        'sent 21:51 · received 21:52',
      );
    });

    test('sender did not say when it was sent: received time only', () {
      expect(formatMessageTimes(incoming(null)), 'received 21:52');
    });

    test('1-2 minutes: both times, not delayed', () {
      final m = incoming(got.subtract(const Duration(seconds: 90)));
      expect(m.delayed, isFalse);
      expect(formatMessageTimes(m), 'sent 21:50 · received 21:52');
    });

    test('over 2 minutes: "delayed"', () {
      final m = incoming(DateTime(2026, 12, 16, 21, 41));
      expect(m.delayed, isTrue);
      expect(m.delay, const Duration(minutes: 11));
      expect(formatMessageTimes(m), 'delayed · sent 21:41 · received 21:52');
    });

    test('exactly 2 minutes is not delayed yet', () {
      expect(
        incoming(got.subtract(const Duration(minutes: 2))).delayed,
        isFalse,
      );
    });

    test('sent on another day gets its date', () {
      final m = incoming(DateTime(2026, 12, 15, 23, 59));
      expect(
        formatMessageTimes(m),
        'delayed · sent 15 Dec 23:59 · received 21:52',
      );
    });

    test("sender's clock ahead of ours counts as no delay", () {
      final m = incoming(got.add(const Duration(minutes: 5)));
      expect(m.delay, Duration.zero);
      expect(m.delayed, isFalse);
      expect(formatMessageTimes(m), 'sent 21:52 · received 21:52');
    });

    test('outgoing room message shows "heard by N"', () {
      final m = ChatMessage(
        msgId: 2,
        text: 'mine',
        outgoing: true,
        at: got,
        senderUserId: 1,
        senderName: 'You',
        status: DeliveryStatus.delivered,
        heardBy: 3,
      );
      expect(formatOutgoingTimes(m), '21:52 · heard by 3');
      m.heardBy = 0;
      expect(formatOutgoingTimes(m), '21:52');
    });
  });

  testWidgets('a delayed message shows both times in the bubble', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: MessageBubble(
            status: DeliveryStatus.delivered,
            message: ChatMessage(
              msgId: 5,
              text: 'gate B',
              outgoing: false,
              at: DateTime(2026, 12, 16, 21, 52),
              senderUserId: 9,
              senderName: 'Ada',
              status: DeliveryStatus.delivered,
              sentAt: DateTime(2026, 12, 16, 21, 41),
            ),
          ),
        ),
      ),
    );
    expect(
      find.textContaining('delayed · sent 21:41 · received 21:52'),
      findsOneWidget,
    );
  });
}
