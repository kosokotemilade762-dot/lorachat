import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/screens/settings_screen.dart';

import 'app_flow_test.dart' show settle;


void main() {
  testWidgets('Settings → Send feedback posts the note, nothing personal', (
    tester,
  ) async {
    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(1), ackLossRate: 0);
    }))!;
    final posted = <Map<String, dynamic>>[];
    late final AppServices services;
    createServices(
      notifications: NoNotifications(),
      link: FakeNodeLink(
        world: world,
        random: Random(2),
        timings: const DemoTimings(chatterMin: Duration(hours: 1)),
      ),
      repo: MemoryChatRepository(),
      secrets: MemorySecretStore(),
      feedbackUrl: 'https://example.test/exec',
      feedbackPost: (url, body) async {
        posted.add(jsonDecode(body) as Map<String, dynamic>);
        return 302;
      },
    ).then((s) => services = s);
    await tester.pump();
    services.settings.setNickname('Zoë');
    await tester.pump();
    await tester.pumpWidget(buildApp(services));
    await tester.pump();

    await tester.tap(find.text('Settings'));
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Send feedback'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.text('Send feedback'));
    await settle(tester);

    // Nothing picked yet: Send is off.
    final send = find.widgetWithText(FilledButton, 'Send');
    expect(tester.widget<FilledButton>(send).onPressed, isNull);

    await tester.tap(find.text('I want'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Group photos');
    await tester.pump();
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    await tester.tap(send);
    await settle(tester);

    expect(posted, hasLength(1));
    expect(posted.single['kind'], 'idea');
    expect(posted.single['text'], 'Group photos');
    expect(jsonEncode(posted.single), isNot(contains('Zoë')));
    expect(find.text('Thanks! Your feedback was sent.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });
}
