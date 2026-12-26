// Thumbnail bubbles, the send sheet and the air-rate card to PNG for design
// review (not run in CI).
//   flutter test test_screens --dart-define=SHOTS=/some/dir
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/routes.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';

import 'location_shots_test.dart' show settle;
import 'screenshots_test.dart' show framed, loadFonts, outDir, shot;

void main() {
  setUpAll(loadFonts);

  testWidgets('thumbnail screens', (tester) async {
    if (outDir.isEmpty) return;
    tester.view.physicalSize = const Size(412 * 2, 860 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final world = (await tester.runAsync(() async {
      await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
      return DemoWorld.create(
        random: Random(5),
        ackLossRate: 0,
        imageLossRate: 0,
      );
    }))!;
    final link = FakeNodeLink(
      world: world,
      random: Random(2),
      timings: const DemoTimings(chatterMin: Duration(hours: 1)),
    );
    final repo = MemoryChatRepository();
    await repo.setSetting('nickname', 'Zoë');
    late final AppServices services;
    unawaited(createServices(
      notifications: NoNotifications(),
      link: link,
      repo: repo,
      secrets: MemorySecretStore(),
    ).then((s) => services = s));
    await tester.pump();
    await tester.pumpWidget(framed(buildApp(services)));
    await tester.pump();

    unawaited(link.startScan());
    await tester.pump(const Duration(seconds: 3));
    unawaited(link.connect(link.discovered.first));
    await tester.pump(const Duration(seconds: 3));
    await services.service.setAirRate(2); // 9.6 kbps
    await tester.pump(const Duration(seconds: 1));

    final store = services.store;
    final adaPeer = world.peers.firstWhere((p) => p.nickname == 'Ada');
    final ada = store.peer(adaPeer.userId)!;
    final conv = services.service.openDirect(ada);
    final ctx = tester.element(find.byType(Scaffold).first);
    await tester.runAsync(
      () => precacheImage(MemoryImage(demoThumbnail), ctx),
    );

    // Yours (sent and delivered), then four of Ada's in each state.
    await services.service.sendImage(
      conv,
      Thumbnail(
        bytes: demoThumbnail,
        width: demoThumbnailWidth,
        height: demoThumbnailHeight,
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    var id = 100;
    void theirs(ImageState state, {int? received}) => store.addMessage(
      conv,
      ChatMessage(
        msgId: id++,
        text: SharedImage.previewText,
        outgoing: false,
        at: link.now(),
        senderUserId: ada.userId,
        senderName: 'Ada',
        status: DeliveryStatus.delivered,
        rssi: -91,
        image: SharedImage(
          offer: Uint8List(0),
          width: 64,
          height: 48,
          size: 820,
          chunks: 6,
          bytes: state == ImageState.complete ? demoThumbnail : null,
          state: state,
          received: received,
        ),
      ),
    );
    theirs(ImageState.complete);
    theirs(ImageState.incomplete, received: 4);
    theirs(ImageState.loading, received: 3);
    theirs(ImageState.offered);

    final nav = Navigator.of(tester.element(find.byType(Scaffold).first));
    nav.push(slideRoute<void>(ThreadScreen(conversationId: conv)));
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    await shot(tester, '40_thread_thumbnails');
    await tester.drag(find.byType(ListView).first, const Offset(0, 500));
    await settle(tester);
    await shot(tester, '40b_thread_thumbnails_top');

    // No photo picker in tests: look like a platform without one for the
    // tap, so demo mode offers its sample thumbnail.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.tap(find.byTooltip('Send a thumbnail'));
    debugDefaultTargetPlatformOverride = null;
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await shot(tester, '41_thumbnail_sheet');
    Navigator.of(tester.element(find.text('Send thumbnail').last)).pop();
    await settle(tester);
    nav.pop();
    await settle(tester);

    await tester.tap(find.text('Board'));
    await settle(tester);
    await tester.drag(find.byType(ListView).first, const Offset(0, -400));
    await settle(tester);
    await shot(tester, '42_board_air_rate');
    await link.disconnect();
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpWidget(const SizedBox());
    services.dispose();
  });
}
