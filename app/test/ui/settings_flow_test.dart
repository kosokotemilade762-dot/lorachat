// The Settings list: every switch and picker changes the setting it names.
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/settings/app_settings.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;
import 'rooms_flow_test.dart' show usePhone;
import 'sheets_test.dart' show scrollTo;

Future<AppServices> openSettings(WidgetTester tester) async {
  usePhone(tester);
  final s = await startApp(tester);
  await tester.tap(find.text('Settings'));
  await settle(tester);
  return s;
}

void main() {
  testWidgets('each switch flips its own setting', (tester) async {
    final s = await openSettings(tester);
    final switches = <String, bool Function()>{
      'Reduce glass': () => s.settings.reduceGlass,
      'Tap and status haptics': () => s.settings.haptics,
      'Incoming message pulses': () => s.settings.incomingHaptics,
      'Notify for #mesh': () => s.settings.meshNotifications,
      'Hide message text': () => s.settings.hideNotificationText,
      'Message notifications': () => s.settings.notifications,
    };
    for (final MapEntry(key: label, value: read) in switches.entries) {
      final before = {for (final e in switches.entries) e.key: e.value()};
      await scrollTo(tester, label);
      await tester.tap(find.text(label));
      await tester.pump();
      expect(read(), !before[label]!, reason: label);
      for (final e in switches.entries.where((e) => e.key != label)) {
        expect(e.value(), before[e.key], reason: '${e.key} after $label');
      }
    }
    // With notifications off, the #mesh switch can't be used.
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, 'Notify for #mesh'),
          )
          .onChanged,
      isNull,
    );
    await stopApp(tester, s);
  });

  testWidgets('privacy: blocks screenshots, and says when chats are not encrypted', (
    tester,
  ) async {
    final s = await openSettings(tester);
    const warning = "Chats aren't encrypted here yet";
    await scrollTo(tester, 'Block screenshots');
    await tester.tap(find.text('Block screenshots'));
    await tester.pump();
    expect(s.settings.privateScreen, isTrue);
    expect(find.text(warning), findsNothing);
    (s.settings.repo as MemoryChatRepository).plaintextOnDisk = true;
    s.settings.reduceGlass = true; // anything that redraws
    await settle(tester);
    await scrollTo(tester, warning);
    expect(find.text(warning), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('theme and location history pickers', (tester) async {
    final s = await openSettings(tester);
    await tester.tap(find.text('Dark and light mode'));
    await settle(tester);
    await tester.tap(find.text('Light'));
    await settle(tester);
    expect(s.settings.theme, ThemeChoice.light);

    await scrollTo(tester, 'Location history');
    await tester.tap(find.text('Location history'));
    await settle(tester);
    await tester.tap(find.text('7 days'));
    await settle(tester);
    expect(s.location.history, LocationHistory.week);
    expect(find.textContaining('after 7 days'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('nickname: an empty one is not saved, a new one shows at once', (
    tester,
  ) async {
    final s = await openSettings(tester);
    await tester.tap(find.text('Zoë'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, '  ');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(s.settings.nickname, 'Zoë');
    expect(find.text('Your nickname'), findsOneWidget, reason: 'still open');
    await tester.enterText(find.byType(TextField).last, 'Mika');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.text('Mika'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('without the demo board there are no demo controls', (
    tester,
  ) async {
    final s = await openSettings(tester);
    await scrollTo(tester, 'How LoRaChat works');
    expect(find.text('Demo controls'), findsNothing);
    await tester.tap(find.text('How LoRaChat works'));
    await settle(tester);
    expect(find.byTooltip('Back'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('demo controls work only while the demo board is connected', (
    tester,
  ) async {
    usePhone(tester);
    final repo = MemoryChatRepository();
    await repo.setSetting('nickname', 'Zoë');
    late AppServices s;
    late FakeNodeLink link;
    await tester.runAsync(() async {
      link = FakeNodeLink(
        world: await DemoWorld.create(random: Random(1), ackLossRate: 0),
        random: Random(2),
        timings: const DemoTimings(chatterMin: Duration(hours: 1)),
      );
      s = await createServices(
        notifications: NoNotifications(),
        link: link,
        repo: repo,
        secrets: MemorySecretStore(),
      );
    });
    await tester.pumpWidget(buildApp(s));
    await tester.pump();
    await tester.tap(find.text('Settings'));
    await settle(tester);

    ListTile tile(String label) =>
        tester.widget(find.widgetWithText(ListTile, label));
    await scrollTo(tester, 'Simulate low battery');
    expect(tile('Simulate low battery').onTap, isNull);
    expect(tile('Simulate signal loss').onTap, isNull);

    unawaited(link.startScan());
    await tester.pump(const Duration(seconds: 3));
    unawaited(link.connect(link.discovered.first));
    await tester.pump(const Duration(seconds: 3));
    await scrollTo(tester, 'Simulate signal loss');
    expect(tile('Simulate low battery').onTap, isNotNull);
    await tester.tap(find.text('Simulate signal loss'));
    await tester.pump();
    expect(link.state, isNot(LinkState.connected));
    await stopApp(tester, s);
  });
}
