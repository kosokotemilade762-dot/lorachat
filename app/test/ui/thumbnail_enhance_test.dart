import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/media/image_enhancer.dart';
import 'package:lorachat/media/thumbnail_enhancements.dart';
import 'package:lorachat/theme/app_theme.dart';
import 'package:lorachat/ui/widgets/thumbnail_bubble.dart';

ChatMessage thumb({bool outgoing = false, ImageState state = ImageState.complete}) =>
    ChatMessage(
      msgId: 7,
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
        size: demoThumbnail.length,
        chunks: 3,
        bytes: state == ImageState.complete ? demoThumbnail : null,
        state: state,
      ),
    );

/// Records taps instead of running the enhancer.
class RecordingEnhancements extends ThumbnailEnhancements {
  int calls = 0;
  @override
  Future<void> enhance(ChatMessage m) async => calls++;
}

Widget host(ChatMessage m, ThumbnailEnhancements enh) => MaterialApp(
  theme: AppTheme.dark(),
  home: Scaffold(
    body: Center(child: ThumbnailBubbleContent(message: m, enhancements: enh)),
  ),
);

void main() {
  final size = '${demoThumbnail.length} B';

  testWidgets('a received thumbnail offers Enhance', (tester) async {
    final enh = RecordingEnhancements();
    await tester.pumpWidget(host(thumb(), enh));
    expect(find.text('Enhance'), findsOneWidget);
    await tester.tap(find.text('Enhance'));
    expect(enh.calls, 1);
  });

  testWidgets('your own and unloaded thumbnails have no Enhance', (tester) async {
    final enh = RecordingEnhancements();
    await tester.pumpWidget(host(thumb(outgoing: true), enh));
    expect(find.text('Enhance'), findsNothing);
    await tester.pumpWidget(host(thumb(state: ImageState.offered), enh));
    expect(find.text('Enhance'), findsNothing);
  });

  testWidgets('enhanced picture is labelled and can be switched back', (
    tester,
  ) async {
    final enh = ThumbnailEnhancements(
      enhancer: ImageEnhancer(loader: (_) async => null), // classic path
    );
    final m = thumb();
    await tester.pumpWidget(host(m, enh));
    expect(find.text('Thumbnail · $size'), findsOneWidget);

    await tester.runAsync(() => enh.enhance(m));
    await tester.pumpAndSettle();
    expect(enh.of(m)!.status, EnhanceStatus.done);
    expect(enh.of(m)!.result!.width, 256);
    expect(find.text('Thumbnail · $size · Enhanced'), findsOneWidget);
    expect(find.text('Show original'), findsOneWidget);

    await tester.tap(find.text('Show original'));
    await tester.pumpAndSettle();
    expect(find.text('Thumbnail · $size'), findsOneWidget);
    expect(find.text('Show enhanced'), findsOneWidget);
  });

  testWidgets('a failed enhance can be tried again', (tester) async {
    final enh = ThumbnailEnhancements(
      enhancer: ImageEnhancer(loader: (_) async => null),
    );
    final broken = thumb()..image!.bytes = Uint8List(0);
    await tester.pumpWidget(host(broken, enh));
    await tester.runAsync(() => enh.enhance(broken));
    await tester.pumpAndSettle();
    expect(find.text('Couldn\'t enhance · Try again'), findsOneWidget);
  });
}
