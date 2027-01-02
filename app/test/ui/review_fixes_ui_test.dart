// Bugs the CodeRabbit review found in the screens (DECISIONS #97).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/app.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/theme/app_colors.dart';
import 'package:lorachat/theme/app_icons.dart';
import 'package:lorachat/theme/app_motion.dart';
import 'package:lorachat/ui/widgets/composer.dart';
import 'package:lorachat/ui/widgets/message_actions.dart';
import 'package:lorachat/ui/widgets/message_bubble.dart';
import 'package:lorachat/ui/widgets/message_extras.dart';
import 'package:lorachat/ui/widgets/sos_button.dart';

import 'app_flow_test.dart' show settle;
import 'chat_features_flow_test.dart' show effectMessage, host;
import 'inbox_flow_test.dart' show startApp, stopApp;

double contrast(Color a, Color b) {
  final l = [a.computeLuminance(), b.computeLuminance()]..sort();
  return (l[1] + 0.05) / (l[0] + 0.05);
}

void main() {
  testWidgets('SOS needs the full 3 seconds with animations off', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    var sent = 0;
    await tester.pumpWidget(
      host(reduced: true, Center(child: SosButton(onTriggered: () => sent++))),
    );
    Future<void> hold(Duration d) async {
      final g = await tester.startGesture(
        tester.getCenter(find.byType(SosButton)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      for (var t = Duration.zero; t < d; t += AppMotion.fast) {
        await tester.pump(AppMotion.fast);
      }
      await g.up();
      await tester.pump(const Duration(seconds: 1));
    }

    await hold(const Duration(seconds: 1));
    expect(sent, 0);
    await hold(const Duration(seconds: 4));
    expect(sent, 1);
  });

  testWidgets('a chat under another screen does not read messages', (
    tester,
  ) async {
    final s = await startApp(tester);
    const id = 'room:#crew';
    await tester.pump();
    await tester.tap(find.text('#crew').first);
    await settle(tester);
    expect(s.store.openConversationId, id);

    appNavigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold()),
    );
    await settle(tester);
    expect(s.store.openConversationId, isNull);
    s.store.addMessage(id, effectMessage(MessageEffect.none, s: 'psst'));
    await settle(tester);
    expect(s.store.conversation(id)!.unread, 1);

    appNavigatorKey.currentState!.pop();
    await settle(tester);
    expect(s.store.openConversationId, id);
    expect(s.store.conversation(id)!.unread, 0);
    await stopApp(tester, s);
  });

  testWidgets('selecting messages keeps what you were typing', (tester) async {
    final s = await startApp(tester, extra: 3);
    await tester.tap(find.text('#crew').first);
    await settle(tester);
    // No board here, so the field is off: put the draft in directly.
    tester
        .widget<Composer>(find.byType(Composer))
        .controller!
        .text = 'half a thought';
    await tester.longPress(find.text('filler number 2'));
    await settle(tester);
    await tester.tap(find.text('Select'));
    await settle(tester);
    expect(find.byType(Composer), findsNothing);
    await tester.tap(find.byTooltip('Cancel'));
    await settle(tester);
    expect(find.text('half a thought'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('text typed while a message is being sent stays', (tester) async {
    final sending = <void Function(bool)>[];
    Future<bool> later(String _) {
      final f = Future<bool>.delayed(const Duration(seconds: 1), () => true);
      sending.add((_) {});
      return f;
    }

    await tester.pumpWidget(
      host(Composer(enabled: true, onSend: later, onSendOptions: later)),
    );
    await tester.enterText(find.byType(TextField), 'one');
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.send));
    await tester.enterText(find.byType(TextField), 'one two');
    await tester.pump(const Duration(seconds: 2));
    expect(sending, hasLength(1));
    expect(find.text('one two'), findsOneWidget);
    // Unchanged text is cleared; leaving the chat meanwhile is fine.
    await tester.tap(find.byIcon(AppIcons.send));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('one two'), findsNothing);
    await tester.enterText(find.byType(TextField), 'bye');
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.send));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('two full-screen effects play one after the other', (
    tester,
  ) async {
    final seen = <int>[];
    Widget bubble(int i) => MessageBubble(
      message: effectMessage(MessageEffect.confetti, s: 'm$i'),
      status: DeliveryStatus.delivered,
      onEffectSeen: () => seen.add(i),
    );
    await tester.pumpWidget(
      host(Column(children: [bubble(1), bubble(2)])),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(seen, [1]);
    for (var i = 0; i < 160; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(seen, [1, 2]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reactions stay on screen for a very long message', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showMessageActions(
              context,
              anchor: const Rect.fromLTRB(20, -100, 300, 900),
              outgoing: false,
              current: null,
              canReact: true,
              canReply: true,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    final screen = Offset.zero & const Size(800, 600);
    final bar = tester.getRect(find.text(Reactions.emoji[1]));
    final menu = tester.getRect(find.text('Reply'));
    expect(screen.contains(bar.topLeft), isTrue);
    expect(screen.contains(bar.bottomRight), isTrue);
    expect(menu.overlaps(bar), isFalse);
  });

  testWidgets('a swipe the system interrupts is not a reply', (tester) async {
    var replies = 0;
    await tester.pumpWidget(
      host(
        SwipeToReply(
          onReply: () => replies++,
          child: const SizedBox(width: 300, height: 60),
        ),
      ),
    );
    final g = await tester.startGesture(
      tester.getCenter(find.byType(SwipeToReply)),
    );
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(15, 0));
    }
    await g.cancel();
    await tester.pumpAndSettle();
    expect(replies, 0);
  });

  test('SOS and quoted text can be read in both themes', () {
    addTearDown(() => AppColors.use(AppPalette.dark));
    for (final p in [AppPalette.dark, AppPalette.light]) {
      AppColors.use(p);
      expect(contrast(AppColors.onSos, AppColors.sosFill), greaterThan(4.5));
      expect(
        contrast(AppColors.accent, AppColors.quoteOnOutgoing),
        greaterThan(p.isDark ? 4.5 : 3),
      );
    }
  });
}
