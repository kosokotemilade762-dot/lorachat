// Full photos on the screen (docs/design/missed-messages.md part E).
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/theme/app_theme.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';
import 'package:lorachat/ui/screens/thumbnail_sheet.dart';
import 'package:lorachat/ui/widgets/full_photo.dart';
import 'package:lorachat/ui/widgets/thumbnail_bubble.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;
import 'rooms_flow_test.dart' show usePhone;
import 'thumbnail_enhance_test.dart' show thumb;

void main() {
  ChatMessage picture(PhotoState state) => thumb()
    ..image!.photo = SharedPhoto(
      PhotoInfoBody(
        offerMsgId: 7,
        keySalt: Uint8List(8),
        size: 98300,
        hash: Uint8List(16),
        width: 1024,
        height: 768,
      ),
      state,
    );

  Future<void> show(
    WidgetTester tester,
    ChatMessage m, {
    bool near = false,
    VoidCallback? get,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
        body: Center(
          child: ThumbnailBubbleContent(
            message: m,
            photo: PhotoActions(
              near: near,
              read: () async => demoThumbnail,
              get: get ?? () {},
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('says who to walk to, then how far it is', (tester) async {
    final m = picture(PhotoState.waiting);
    await show(tester, m);
    expect(find.text('Waiting for Ada to be close'), findsOneWidget);
    m.image!.photo!
      ..state = PhotoState.loading
      ..received = m.image!.photo!.pieces ~/ 2;
    await show(tester, m, near: true);
    expect(find.textContaining('Loading photo · 49%'), findsOneWidget);
    await show(tester, m);
    expect(find.text('Waiting for Ada to be close · 49%'), findsOneWidget);
    m.image!.photo!.paused = true;
    var taps = 0;
    await show(tester, m, near: true, get: () => taps++);
    expect(find.text('Loading stopped'), findsOneWidget);
    await tester.tap(find.text('Load it again'));
    expect(taps, 1);
  });

  testWidgets('E7: from a stranger it needs a tap', (tester) async {
    var taps = 0;
    await show(tester, picture(PhotoState.offered), near: true, get: () => taps++);
    expect(find.textContaining('Loading photo'), findsNothing);
    await tester.tap(find.text('Load full photo'));
    expect(taps, 1);
    await show(tester, picture(PhotoState.failed), get: () => taps++);
    await tester.tap(find.text('Load it again'));
    expect(taps, 2);
  });

  testWidgets('here: shows how long it took, and opens', (tester) async {
    final m = picture(PhotoState.complete)
      ..image!.photo!.took = const Duration(milliseconds: 11200);
    await show(tester, m);
    await tester.pumpAndSettle();
    expect(find.text('Photo · 98.3 KB · 12 s'), findsOneWidget);
    expect(find.text('Enhance'), findsNothing);
    await tester.tap(find.byType(SavedPhotoView));
    await tester.pumpAndSettle();
    expect(find.byType(FullPhotoScreen), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(FullPhotoScreen), findsNothing);
  });

  testWidgets('the sheet says when the full photo goes', (tester) async {
    usePhone(tester);
    final s = await startApp(tester);
    await tester.tap(find.text('Ada'));
    await settle(tester);
    final full = Completer<FullPhoto?>();
    unawaited(
      Navigator.of(tester.element(find.byType(ThreadScreen))).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: ThumbnailSheet(
              conversationId: 'dm:2',
              make: Future.value(
                Thumbnail(bytes: demoThumbnail, width: 64, height: 48),
              ),
              full: full.future,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('Making the photo…'), findsOneWidget);
    full.complete((bytes: demoThumbnail, width: 1024, height: 768));
    await settle(tester);
    expect(find.text('Send photo'), findsOneWidget);
    expect(find.textContaining('once your phones are close'), findsOneWidget);
    await stopApp(tester, s);
  });
}
