// The notice before the first connection, the switches and the status
// (docs/design/internet-bridge.md).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/settings/app_settings.dart';
import 'package:lorachat/ui/routes.dart';
import 'package:lorachat/ui/screens/chat_options_sheet.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';
import 'package:lorachat/ui/widgets/composer.dart';

import '../support/fake_relays.dart';
import 'app_flow_test.dart' show settle;
import 'phone_offer_test.dart' show OfferApp;
import 'sheets_test.dart' show scrollTo;

const _title = 'LoRaChat uses the internet too';

void main() {
  int sockets(FakeRelays net) =>
      net.all.values.fold(0, (n, r) => n + r.sockets.length);

  testWidgets('asks first, then goes online; the switch turns it off', (
    tester,
  ) async {
    final net = FakeRelays();
    final app = OfferApp();
    await app.start(tester, relays: net);
    await tester.pumpWidget(buildApp(app.services));
    await settle(tester);
    expect(find.text(_title), findsOneWidget);
    await OfferApp.wait(tester, 5);
    expect(sockets(net), 0, reason: 'nobody said yes yet');
    expect(find.text('No board'), findsOneWidget);

    await tester.tap(find.text('OK'));
    await OfferApp.wait(tester, 2);
    expect(find.text(_title), findsNothing);
    expect(sockets(net), 3);
    expect(find.text('No board · internet'), findsOneWidget);
    var saved = await app.services.settings.repo.load();
    expect(saved.settings[AppSettings.internetKey], 'true');

    await tester.tap(find.text('Settings'));
    await settle(tester);
    await scrollTo(tester, 'Use the internet');
    await tester.tap(find.text('Use the internet'));
    await OfferApp.wait(tester, 2);
    expect(sockets(net), 0);
    expect(find.text('No board'), findsOneWidget);
    saved = await app.services.settings.repo.load();
    expect(saved.settings[AppSettings.internetKey], 'false');
    await app.stop(tester);
  });

  testWidgets('"Radio only" is an answer too, and is not asked again', (
    tester,
  ) async {
    final net = FakeRelays();
    final app = OfferApp();
    await app.start(tester, relays: net);
    await tester.pumpWidget(buildApp(app.services));
    await settle(tester);
    await tester.tap(find.text('Radio only'));
    await OfferApp.wait(tester, 5);
    expect(find.text(_title), findsNothing);
    expect(sockets(net), 0);
    expect(app.services.settings.tellAboutInternet, isFalse);
    await app.stop(tester);
  });

  testWidgets('a group without a board: write online, or keep it on radio', (
    tester,
  ) async {
    final net = FakeRelays();
    final app = OfferApp();
    await app.start(tester, relays: net);
    app.services.settings.internet = true;
    await tester.runAsync(
      () => app.services.service.joinRoom('crew', 'backstage'),
    );
    await tester.pumpWidget(buildApp(app.services));
    await OfferApp.wait(tester, 2);
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push(
        slideRoute<void>(const ThreadScreen(conversationId: OfferApp.crew)),
      ),
    );
    await settle(tester);
    bool canWrite() =>
        tester.widget<Composer>(find.byType(Composer)).enabled;
    expect(canWrite(), isTrue);

    unawaited(app.services.service.sendText(OfferApp.crew, 'on my way'));
    await OfferApp.wait(tester, 3);
    final m = app.services.store.conversation(OfferApp.crew)!.messages.single;
    expect(m.status, DeliveryStatus.transmitted);
    expect(find.textContaining('on the internet'), findsOneWidget);

    await OfferApp.wait(tester, 10); // confetti for the first message
    final context = tester.element(find.byType(Composer));
    unawaited(showChatOptions(context, OfferApp.crew));
    await settle(tester);
    await scrollTo(tester, 'Radio only');
    await tester.tap(find.text('Radio only'));
    await settle(tester);
    expect(app.services.store.conversation(OfferApp.crew)!.radioOnly, isTrue);
    Navigator.of(context).pop();
    await settle(tester);
    expect(canWrite(), isFalse, reason: 'no board, and no internet for it');
    await app.stop(tester);
  });
}
