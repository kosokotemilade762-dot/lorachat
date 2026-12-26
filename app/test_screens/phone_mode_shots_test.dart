// Bluetooth mode screens to PNG for design review (not run in CI).
//   flutter test test_screens/phone_mode_shots_test.dart --dart-define=SHOTS=/some/dir
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/theme/app_colors.dart';
import 'package:lorachat/ui/screens/phone_mode_help_screen.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';

import '../test/ui/app_flow_test.dart' show settle;
import '../test/ui/phone_offer_test.dart' show OfferApp;
import 'screenshots_test.dart' show framed, loadFonts, outDir, shot;

void main() {
  setUpAll(loadFonts);

  for (final light in [false, true]) {
    testWidgets('Bluetooth mode, ${light ? 'light' : 'dark'}', (tester) async {
      if (outDir.isEmpty) return;
      AppColors.use(light ? AppPalette.light : AppPalette.dark);
      final name = light ? 'light' : 'dark';
      final app = OfferApp();
      await app.start(tester, theme: name);
      await tester.pumpWidget(framed(buildApp(app.services)));
      await tester.pump();
      await app.connect(tester);
      await app.services.service.sendText(ChatService.meshRoomId, 'hello');
      await OfferApp.wait(tester, 1);
      await app.drop(tester);
      await shot(tester, 'bt_${name}_offer');
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      Future<void> open(Widget w) async {
        unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => w)));
        await settle(tester);
      }

      await open(const PhoneModeHelpScreen());
      await shot(tester, 'bt_${name}_help');
      nav.pop();
      await settle(tester);
      await open(const ThreadScreen(conversationId: ChatService.meshRoomId));
      await shot(tester, 'bt_${name}_thread');
      tester.view.viewInsets = const FakeViewPadding(bottom: 260 * 3);
      await settle(tester);
      await shot(tester, 'bt_${name}_typing');
      tester.view.resetViewInsets();
      await settle(tester);
      await tester.tap(find.text('Not now').last);
      await settle(tester);
      await shot(tester, 'bt_${name}_declined');
      await tester.tap(find.text('Use Bluetooth').last);
      await settle(tester);
      await shot(tester, 'bt_${name}_mode');
      await app.stop(tester);
    });
  }
}
