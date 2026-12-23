// Map / Find / SOS screens to PNG for design review (not run in CI).
//   flutter test test_screens --dart-define=SHOTS=/some/dir
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/map/tile_store.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/screens/find_screen.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';
import 'package:lorachat/ui/routes.dart';

import '../test/chat/location_test.dart' show FakePositions, here, fixAt;
import '../test/ui/map_flow_test.dart' show FakeHeadings;
import 'screenshots_test.dart' show framed, loadFonts, outDir, shot;

/// No internet or path_provider in tests: an empty map.
class _NoTiles implements TileStore {
  @override
  final sources = const vt.TileProviders({});
  @override
  int get version => 0;
  @override
  bool get hasTiles => false;
  @override
  bool get canDownload => true;
  @override
  Future<void> init() async {}
  @override
  int get savedTiles => 0;
  @override
  int get savedBytes => 0;
  @override
  bool hasArea(GeoPoint p) => false;
  @override
  Stream<TileProgress> download(GeoPoint center, {http.Client? client}) =>
      const Stream.empty();
  @override
  Future<void> clear() async {}
}

Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 600));
  await t.pump();
}

void main() {
  setUpAll(loadFonts);

  testWidgets('location screens', (tester) async {
    if (outDir.isEmpty) return;
    tester.view.physicalSize = const Size(412 * 2, 860 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(random: Random(5), ackLossRate: 0);
    }))!;
    world.anchor = here;
    final link = FakeNodeLink(
      world: world,
      random: Random(2),
      timings: const DemoTimings(chatterMin: Duration(hours: 1)),
      demoLocations: true,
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
      tiles: _NoTiles(),
    ).then((s) => services = s));
    await tester.pump();
    await tester.pumpWidget(framed(buildApp(services)));
    await tester.pump();

    unawaited(link.startScan());
    await tester.pump(const Duration(seconds: 3));
    unawaited(link.connect(link.discovered.first));
    await tester.pump(const Duration(seconds: 3));
    await services.location.start();
    positions.emit(fixAt(here));
    // Kofi pins (6 s), Ada shares live and walks closer (from 10 s).
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await link.simulateSos();
    await tester.pump(const Duration(milliseconds: 600));
    // Or its full-screen alert would be in every picture.
    for (final p in services.store.unacknowledgedSos.toList()) {
      services.store.acknowledgeSos(p.message.msgId);
    }
    await settle(tester);

    await tester.tap(find.text('Map'));
    await settle(tester);
    await shot(tester, '30_map_radar');

    await tester.tap(find.text('A').last);
    await settle(tester);
    await shot(tester, '31_person_sheet');
    await tester.tap(find.text('Find'));
    await settle(tester);
    headings.ctrl.add(10);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await shot(tester, '32_find_turn');
    final ada = world.peers.firstWhere((p) => p.nickname == 'Ada');
    final adaAt = services.store.locationOf(ada.userId)!.location.point!;
    headings.ctrl.add(Geo.bearingDeg(here, adaAt));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await shot(tester, '33_find_on_target');
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);

    // The street map (no tiles in tests: dark background, markers only).
    services.settings.mapRadar = false;
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    await shot(tester, '34_map_street');

    // Thread with location bubbles + the share sheet.
    final nav = Navigator.of(tester.element(find.byType(Scaffold).first));
    nav.push(
      slideRoute<void>(
        const ThreadScreen(conversationId: ChatService.meshRoomId),
      ),
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Share location'));
    await settle(tester);
    await shot(tester, '35_share_sheet');
    await tester.tap(find.text('Share live for 1 hour'));
    await settle(tester);
    await tester.pump(const Duration(seconds: 2));
    await shot(tester, '36_thread_mesh_sos_live');
    nav.pop();
    await settle(tester);
    nav.push(
      slideRoute<void>(ThreadScreen(conversationId: 'dm:${ada.userId}')),
    );
    await settle(tester);
    await shot(tester, '37_thread_ada_live');
    nav.pop();
    await settle(tester);

    // Own SOS.
    await link.simulateSosSafe();
    await tester.pump(const Duration(milliseconds: 600));
    await services.location.startSos(note: 'lost near stage B');
    nav.push(slideRoute<void>(FindScreen(userId: ada.userId)));
    nav.pop();
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    await shot(tester, '38_own_sos_banner');
    await tester.tap(find.text('Your SOS is on').first);
    await settle(tester);
    await shot(tester, '39_sos_screen');

    await services.location.cancelSos();
    await services.location.stopLive();
    await link.disconnect();
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });
}
