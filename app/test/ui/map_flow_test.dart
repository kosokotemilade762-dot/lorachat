import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/theme/app_haptics.dart';

import '../chat/location_test.dart' show FakePositions, here, fixAt;
import 'app_flow_test.dart' show settle;

class FakeHeadings extends HeadingSource {
  final ctrl = StreamController<double>.broadcast();
  @override
  Stream<double>? watch({GeoPoint? near}) => ctrl.stream;
}

void main() {
  testWidgets('SOS banner -> Find compass; radar; hold SOS; share a pin', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(1), ackLossRate: 0);
    }))!;
    world.anchor = here;
    final link = FakeNodeLink(
      world: world,
      random: Random(2),
      timings: const DemoTimings(chatterMin: Duration(hours: 1)),
    );
    final repo = MemoryChatRepository();
    await repo.setSetting('nickname', 'Zoë');
    await repo.setSetting('map_radar', 'true');
    final positions = FakePositions();
    final headings = FakeHeadings();
    late final AppServices services;
    unawaited(createServices(
      notifications: NoNotifications(),
      link: link,
      repo: repo,
      secrets: MemorySecretStore(),
      positions: positions,
      headings: headings,
    ).then((s) => services = s));
    await tester.pump();
    await tester.pumpWidget(buildApp(services));
    await tester.pump();

    unawaited(link.startScan());
    await tester.pump(const Duration(seconds: 3));
    unawaited(link.connect(link.discovered.first));
    await tester.pump(const Duration(seconds: 3));

    // GPS: we stand at the venue anchor.
    await services.location.start();
    positions.emit(fixAt(here));
    await tester.pump();

    // Mia (95 m west-ish) sends an SOS: it takes over the screen and buzzes
    // until we tap "I see it" (DECISIONS #67).
    await link.simulateSos();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // banner grows in
    expect(find.text('I see it'), findsOneWidget);
    expect(find.text('Find them'), findsOneWidget);
    expect(find.textContaining('of you'), findsOneWidget); // distance + direction
    expect(AppHaptics.sosAlarmRunning, isTrue);
    await tester.tap(find.text('I see it'));
    await tester.pump();
    expect(find.text('I see it'), findsNothing);
    expect(AppHaptics.sosAlarmRunning, isFalse);
    expect(
      services.store.isSosAcknowledged(
        services.store.activeSos.single.message.msgId,
      ),
      isTrue,
    );

    // The red banner stays on every tab so we can still find her.
    expect(find.text('Mia needs help'), findsOneWidget);
    expect(find.textContaining('W'), findsWidgets);

    // Banner -> Find screen. Phone faces north: Mia is to the left.
    await tester.tap(find.text('Mia needs help'));
    await settle(tester);
    expect(find.text('Find Mia'), findsOneWidget);
    expect(find.text('100 m'), findsOneWidget);
    headings.ctrl.add(0);
    await tester.pump();
    await tester.pump(); // the event lands after the first frame
    expect(find.textContaining('Turn left'), findsOneWidget);
    // Turn to face her.
    final miaBearing = Geo.bearingDeg(
      here,
      world
          .positionOf(world.peers.firstWhere((p) => p.nickname == 'Mia'))
          .point,
    );
    headings.ctrl.add(miaBearing);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Straight ahead'), findsOneWidget);
    expect(find.textContaining('ankle'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);

    // Map tab in radar mode shows Mia's marker; tap it for the sheet.
    await tester.tap(find.text('Map'));
    await settle(tester);
    expect(find.bySemanticsLabel('Mia needs help'), findsWidgets);
    await tester.tap(find.bySemanticsLabel('Mia needs help').last);
    await settle(tester);
    expect(find.text('SOS: needs help'), findsOneWidget);
    expect(find.text('Find'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10)); // dismiss sheet
    await tester.pump(const Duration(milliseconds: 500));

    // Mia is safe: banner goes away.
    await link.simulateSosSafe();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Mia needs help'), findsNothing);

    // Our own SOS: a short press does nothing, a 3 s hold sends it.
    final sos = find.bySemanticsLabel(RegExp('SOS. Press and hold'));
    final g = await tester.startGesture(tester.getCenter(sos));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await g.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(services.location.sos, isNull);
    final g2 = await tester.startGesture(tester.getCenter(sos));
    for (var i = 0; i < 34; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await g2.up();
    await settle(tester);
    expect(services.location.sos, isNotNull);
    expect(find.text('Your SOS is on'), findsWidgets);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Sent to everyone nearby'), findsOneWidget);
    expect(find.text("You're on the air"), findsNothing, reason: 'no confetti');
    await tester.ensureVisible(find.text("I'm safe: cancel SOS"));
    await tester.pump();
    await tester.tap(find.text("I'm safe: cancel SOS"));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.widgetWithText(FilledButton, "I'm safe"));
    await settle(tester);
    expect(services.location.sos, isNull);
    expect(find.text('Your SOS is on'), findsNothing);

    // Mia needs help again: message her from the alarm, and share a pin.
    // Times are in whole seconds of the real clock, and one from the second she
    // was safe is taken for a copy.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await link.simulateSos();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Message'));
    await settle(tester);
    expect(find.text('I see it'), findsNothing);
    expect(find.text('Direct · end-to-end encrypted'), findsOneWidget);
    await tester.tap(find.byTooltip('Share location'));
    await settle(tester);
    expect(
      find.text('Only people in Mia can see it.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Send my current location'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('You shared your location'), findsOneWidget);

    await link.simulateSosSafe();
    await services.link.disconnect();
    await tester.pump(const Duration(seconds: 20)); // SOS cancel repeat
    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });
}
