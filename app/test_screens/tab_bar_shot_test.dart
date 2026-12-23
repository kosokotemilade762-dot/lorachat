// The floating tab bar as pictures in the CI log ([shots], DECISIONS #98).
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/settings/app_settings.dart';

import '../test/chat/inbox_tools_test.dart' show peer, text;
import '../test/ui/inbox_flow_test.dart' show startApp, stopApp;
import 'big_update_shots_test.dart' show settle;
import 'screenshots_test.dart' show loadFonts;

void main() {
  setUpAll(loadFonts);

  testWidgets('tab bar', (tester) async {
    if (!const bool.fromEnvironment('PRINT_SHOTS')) return;
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.reset);
    final s = await startApp(tester);
    for (var i = 0; i < 12; i++) {
      s.store.upsertPeer(peer(10 + i, 'Friend $i'));
      final dm = s.store.ensureDirect(s.store.peer(10 + i)!);
      s.store.addMessage(
        dm.id,
        text(500 + i, 'see you at the front', from: 10 + i, name: 'Friend $i'),
      );
    }
    Future<void> print_(String name) => tester.runAsync(() async {
      final image = await tester
          .renderObject<RenderRepaintBoundary>(
            find.byType(RepaintBoundary).first,
          )
          .toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final b = base64.encode(png!.buffer.asUint8List());
      for (var i = 0; i < b.length; i += 4000) {
        // ignore: avoid_print
        print('SHOT $name ${b.substring(i, (i + 4000).clamp(0, b.length))}');
      }
    });

    await tester.pumpWidget(RepaintBoundary(child: buildApp(s)));
    await settle(tester);
    await print_('1chats');
    for (final (i, tab) in ['Map', 'Board', 'Settings'].indexed) {
      await tester.tap(find.text(tab).last);
      await settle(tester);
      if (tab == 'Settings') s.settings.theme = ThemeChoice.light;
      await settle(tester);
      await print_('${i + 2}$tab');
    }
    s.settings.theme = ThemeChoice.dark;
    await stopApp(tester, s);
  });
}
