// Renders key screens to PNG for design review (not run in CI).
//   flutter test test_screens --dart-define=SHOTS=/some/dir
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/theme/app_theme.dart';
import 'package:lorachat/ui/screens/gallery_screen.dart';
import 'package:lorachat/ui/screens/scan_screen.dart';

const outDir = String.fromEnvironment('SHOTS');

Future<void> loadFonts() async {
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ??
      '${Platform.environment['HOME']}/flutter';
  final roboto = FontLoader('Roboto');
  for (final w in ['Regular', 'Medium', 'Bold']) {
    final f = File(
      '$flutterRoot/bin/cache/artifacts/material_fonts/Roboto-$w.ttf',
    );
    roboto.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
  }
  await roboto.load();
  for (final (family, file) in [
    ('PhosphorLight', 'Phosphor-Light.ttf'),
    ('PhosphorFill', 'Phosphor-Fill.ttf'),
  ]) {
    final l = FontLoader(family)
      ..addFont(
        Future.value(
          ByteData.sublistView(
            File('assets/fonts/phosphor/$file').readAsBytesSync(),
          ),
        ),
      );
    await l.load();
  }
}

Future<void> shot(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('shot')),
    );
    final image = await boundary.toImage(pixelRatio: 1.5);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$outDir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

Widget framed(Widget child) =>
    RepaintBoundary(key: const Key('shot'), child: child);

void main() {
  setUpAll(loadFonts);

  testWidgets('screens', (tester) async {
    if (outDir.isEmpty) return;
    tester.view.physicalSize = const Size(412 * 2, 860 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      await MeshCrypto.roomKey('#crew', 'backstage');
      return DemoWorld.create(random: Random(5), ackLossRate: 0);
    }))!;
    late final AppServices services;
    unawaited(createServices(
      notifications: NoNotifications(),
      link: FakeNodeLink(
        world: world,
        random: Random(6),
        timings: const DemoTimings(
          chatterMin: Duration(seconds: 6),
          chatterJitterMs: 2000,
        ),
      ),
      repo: MemoryChatRepository(),
      secrets: MemorySecretStore(),
      ackWaits: const [Duration(seconds: 6)],
    ).then((s) => services = s));
    await tester.pump();
    final link = services.link as FakeNodeLink;
    final store = services.store;
    await tester.pumpWidget(framed(buildApp(services)));
    await tester.pump();
    await tester.tap(find.text('Skip')); // the tutorial of a first start
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await shot(tester, '00_onboarding');
    await tester.enterText(find.byType(TextField), 'Zoë');
    await tester.pump();
    await tester.tap(find.text('Find my board')); // starts scanning by itself
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pump(const Duration(milliseconds: 500));
    await shot(tester, '02_scanning');

    await tester.tap(find.text('LoRaChat-1A2B'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    await shot(tester, '03_board_connected');

    // Let peers chatter, then DM Ada and Sam (out of range).
    await tester.pump(const Duration(seconds: 20));
    final service = store;
    final ada = service.peers.firstWhere((p) => p.nickname == 'Ada');
    final sam = service.peers.firstWhere((p) => p.nickname == 'Sam');
    store.ensureDirect(ada);
    store.ensureDirect(sam);

    // The first board asks who to write to.
    await tester.tapAt(const Offset(20, 60));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('Chats').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await shot(tester, '04_chats_list');

    // No chat yet: a button in the middle instead of the round one.
    await tester.tap(find.text('New message').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('Ada').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.enterText(
      find.byType(TextField),
      'meet at the left bar after this song',
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send'));
    await tester.pump(const Duration(milliseconds: 100));
    await shot(tester, '05_thread_queued');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(
      const Duration(milliseconds: 150),
    ); // mid-ripple + celebration
    await shot(tester, '06_thread_transmitted_celebration');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    await shot(tester, '07_thread_after');
    // A late receipt celebrates now, over the whole screen.
    for (var i = 0; i < 20 && find.text("You're on the air").evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    // Back to chats, join #crew via the sheet.
    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.tap(find.byTooltip('New message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('Join or create a room'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.enterText(find.byType(TextField).at(0), 'crew');
    await tester.enterText(find.byType(TextField).at(1), 'backstage');
    await tester.pump();
    await shot(tester, '09_join_room');
    await tester.tap(find.text('Join room'));
    // The room key is made on another isolate, in real time.
    for (var i = 0; i < 100 && find.byTooltip('Back').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.pump(const Duration(seconds: 20));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await shot(tester, '10_crew_room');
    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('Settings').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await shot(tester, '11_settings');

    // Phase 6: People, contact, my code, key change, scan.
    Future<void> go() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
    }

    await tester.tap(find.text('People').last);
    await go();
    await shot(tester, '12_people');
    await tester.tap(find.text('Ada'));
    await go();
    await shot(tester, '13_contact');
    await tester.ensureVisible(find.text('Compare fingerprints instead'));
    await go();
    await tester.tap(find.text('Compare fingerprints instead'));
    await go();
    await shot(tester, '14_compare_dialog');
    await tester.tap(find.text('They match'));
    await go();
    await tester.tap(find.byTooltip('Back'));
    await go();
    unawaited(link.simulateKeyChange());
    await tester.pump(const Duration(milliseconds: 300));
    await go();
    await shot(tester, '15_people_key_change');
    await tester.ensureVisible(find.text('New key · verify before trusting').first);
    await go();
    await tester.tap(find.text('New key · verify before trusting').first);
    await go();
    await shot(tester, '16_contact_key_change');
    await tester.tap(find.byTooltip('Back'));
    await go();
    await tester.tap(find.byTooltip('My code'));
    await go();
    await shot(tester, '17_my_code');
    ScanScreen.useCamera = false; // no camera plugin in tests
    await tester.ensureVisible(find.text("Scan someone's code").first);
    await go();
    await tester.tap(find.text("Scan someone's code").first);
    await go();
    await tester.ensureVisible(find.text("Kofi's code").first);
    await go();
    await tester.tap(find.text("Kofi's code").first);
    await go();
    await shot(tester, '18_after_scan');

    await link.disconnect();
    await tester.pump(
      const Duration(milliseconds: 10),
    ); // let flutter_animate's
    await tester.pump(
      const Duration(milliseconds: 10),
    ); // zero-delay start timers run
    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });

  testWidgets('gallery', (tester) async {
    if (outDir.isEmpty) return;
    tester.view.physicalSize = const Size(412 * 2, 2600 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      framed(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          home: const GalleryScreen(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await shot(tester, '08_gallery');
  });
}
