import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/theme/app_theme.dart';
import 'package:lorachat/ui/widgets/message_bubble.dart';

ChatMessage thumbMsg(ImageState state, {bool outgoing = false}) => ChatMessage(
  msgId: 1,
  text: SharedImage.previewText,
  outgoing: outgoing,
  at: DateTime(2026),
  senderUserId: outgoing ? 1 : 2,
  senderName: outgoing ? 'You' : 'Ada',
  status: DeliveryStatus.delivered,
  image: SharedImage(
    offer: Uint8List(0),
    width: 64,
    height: 48,
    size: 700,
    chunks: 5,
    bytes: state == ImageState.complete ? demoThumbnail : null,
    state: state,
    received: switch (state) {
      ImageState.loading => 2,
      ImageState.incomplete => 3,
      _ => null,
    },
  ),
);

Widget host(ChatMessage m, {VoidCallback? onLoad, bool reduced = false}) =>
    MaterialApp(
      theme: AppTheme.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: Scaffold(
        body: MessageBubble(
          message: m,
          status: m.status,
          onLoadImage: onLoad,
        ),
      ),
    );

void main() {
  for (final reduced in [false, true]) {
    final tag = reduced ? ' (reduced motion)' : '';

    testWidgets('every thumbnail state shows what to do$tag', (tester) async {
      const lines = {
        ImageState.offered: 'Tap to load',
        ImageState.loading: 'Loading 2/5',
        ImageState.incomplete: 'Incomplete (3/5)',
        ImageState.failed: 'Couldn\'t open it',
      };
      for (final e in lines.entries) {
        await tester.pumpWidget(
          host(thumbMsg(e.key), onLoad: () {}, reduced: reduced),
        );
        await tester.pumpAndSettle();
        expect(find.text(e.value), findsOneWidget, reason: e.key.name);
        expect(find.text('Thumbnail · 700 B'), findsOneWidget);
      }
    });
  }

  testWidgets('tap loads an offered or incomplete thumbnail, not others', (
    tester,
  ) async {
    for (final state in ImageState.values) {
      var taps = 0;
      await tester.pumpWidget(host(thumbMsg(state), onLoad: () => taps++));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ClipRRect).first, warnIfMissed: false);
      await tester.pumpAndSettle();
      final tappable =
          state == ImageState.offered || state == ImageState.incomplete;
      expect(taps, tappable ? 1 : 0, reason: state.name);
    }
  });

  testWidgets('a complete thumbnail shows the picture', (tester) async {
    await tester.pumpWidget(host(thumbMsg(ImageState.complete)));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Tap to load'), findsNothing);
  });

  testWidgets('your own thumbnail shows the picture and its status', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(thumbMsg(ImageState.complete, outgoing: true)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Delivered')), findsWidgets);
  });
}
