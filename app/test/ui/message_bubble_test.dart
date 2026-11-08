import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/theme/app_theme.dart';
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
        DeliveryStatus.queued: 'Sending to board',
        DeliveryStatus.transmitted: 'Sent over radio',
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
}
