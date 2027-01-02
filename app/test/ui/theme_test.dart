import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/settings/app_settings.dart';
import 'package:lorachat/theme/app_colors.dart';
import 'package:lorachat/theme/chat_look.dart';
import 'package:lorachat/ui/widgets/bubble_style.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;
import 'sheets_test.dart' show scrollTo;

void main() {
  tearDown(() => AppColors.use(AppPalette.dark));

  for (final (name, p) in [
    ('dark', AppPalette.dark),
    ('light', AppPalette.light),
  ]) {
    test('$name mode: text contrast is at least 4.5:1', () {
      final pairs = <String, (Color, Color)>{
        'text/background': (p.textPrimary, p.background),
        'text/surface': (p.textPrimary, p.surface),
        'text/raised': (p.textPrimary, p.surfaceRaised),
        'secondary/background': (p.textSecondary, p.background),
        'secondary/surface': (p.textSecondary, p.surface),
        'secondary/raised': (p.textSecondary, p.surfaceRaised),
        'accent/background': (p.accent, p.background),
        'accent/surface': (p.accent, p.surface),
        'on accent': (p.textOnAccent, p.accent),
        'on accentMuted': (p.onAccentMuted, p.accentMuted),
        'incoming bubble': (p.bubbleText, p.bubbleIncoming),
        'outgoing bubble': (p.bubbleText, p.bubbleOutgoing),
        'failed bubble': (p.bubbleText, p.bubbleFailed),
        'incoming name': (p.accent, p.bubbleIncoming),
        'incoming time': (p.textSecondary, p.bubbleIncoming),
        'muted badge': (p.textPrimary, p.badgeMuted),
        'error/background': (p.error, p.background),
        'warning/background': (p.warning, p.background),
        'warning/incoming bubble': (p.warning, p.bubbleIncoming),
        'marker': (p.markerText, p.accent),
      };
      pairs.forEach((what, c) {
        expect(
          AppColors.contrast(c.$1, c.$2),
          greaterThanOrEqualTo(4.5),
          reason: what,
        );
      });
    });
  }

  test('text on every bubble color reads well', () {
    for (final (name, c) in chatBubbleColors) {
      final s = BubbleStyle.custom(c, child: const SizedBox());
      expect(
        AppColors.contrast(s.text, c),
        greaterThanOrEqualTo(4.5),
        reason: name,
      );
      expect(
        AppColors.contrast(s.text, s.quote),
        greaterThanOrEqualTo(4.5),
        reason: '$name quote',
      );
    }
  });

  test('chat style survives JSON', () {
    const s = ChatStyle(photo: true, dim: 0.5, bubble: 0xFF123456);
    final t = ChatStyle.fromJson(s.toJson())!;
    expect((t.photo, t.dim, t.bubble, t.background), (
      true,
      0.5,
      0xFF123456,
      null,
    ));
    expect(ChatStyle.parse('garbage').bubble, isNull);
  });

  testWidgets('switching to light recolors every screen at once', (
    tester,
  ) async {
    final s = await startApp(tester);
    expect(s.settings.theme, ThemeChoice.dark);
    await tester.tap(find.text('Settings'));
    await settle(tester);
    await tester.tap(find.text('Dark and light mode'));
    await settle(tester);
    await tester.tap(find.text('Light'));
    await settle(tester);
    expect(AppColors.palette.isDark, isFalse);
    final title = tester.widget<Text>(find.text('Settings').first);
    expect(title.style!.color, AppPalette.light.textPrimary);
    final scaffold = Theme.of(tester.element(find.text('Settings').first));
    expect(scaffold.brightness, Brightness.light);

    s.settings.reduceGlass = true;
    await tester.pump();
    expect(find.byType(BackdropFilter), findsNothing);
    await stopApp(tester, s);
  });

  testWidgets('chat style: a color for one chat, reset goes back', (
    tester,
  ) async {
    final s = await startApp(tester);
    await tester.longPress(find.text('#crew'));
    await settle(tester);
    await scrollTo(tester, 'Chat style');
    await tester.tap(find.text('Chat style'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Ocean'));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Save'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Save'));
    await settle(tester);
    final c = s.store.conversation('room:#crew')!;
    expect(c.style!.background, 'ocean');
    expect(s.store.styleOf(s.store.conversation('dm:2')!).background, isNull);
    s.store.setStyle('room:#crew', null);
    expect(c.style, isNull);
    await stopApp(tester, s);
  });
}
