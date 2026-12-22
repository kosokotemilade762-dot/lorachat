import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/profile/avatar_code.dart';
import 'package:lorachat/ui/screens/my_profile_screen.dart';
import 'package:lorachat/ui/widgets/avatar_art.dart';
import 'package:lorachat/ui/widgets/photo_collage.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;

ChatMessage photo(int id, {required bool mine}) => ChatMessage(
  msgId: id,
  text: SharedImage.previewText,
  outgoing: mine,
  at: DateTime(2026, 12, 22, 20, id % 60),
  senderUserId: mine ? 1 : 2,
  senderName: mine ? 'You' : 'Ada',
  status: DeliveryStatus.delivered,
  image: SharedImage(
    offer: Uint8List(0),
    width: demoThumbnailWidth,
    height: demoThumbnailHeight,
    size: demoThumbnail.length,
    chunks: 3,
    state: ImageState.complete,
    bytes: demoThumbnail,
  ),
);

void main() {
  testWidgets('every avatar part draws', (tester) async {
    for (var i = 0; i < 10; i++) {
      final a = AvatarCode(
        character: i % 8,
        color: i,
        face: i % 8,
        accessory: (i * 3) % 8,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              AvatarArt(avatar: a, size: 96),
              SizedBox(width: 200, child: HangoutArt(left: a, right: a)),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('chat header opens the profile; collage replaces the hangout', (
    tester,
  ) async {
    final s = await startApp(tester);
    await tester.tap(find.text('Ada'));
    await settle(tester);
    await tester.tap(find.text('Ada').first);
    await settle(tester);
    expect(find.text('You two'), findsOneWidget);
    expect(find.byType(HangoutArt), findsOneWidget);
    expect(find.textContaining('Scan their QR code'), findsOneWidget);

    for (var i = 0; i < 5; i++) {
      s.store.addMessage('dm:2', photo(300 + i, mine: i.isEven));
    }
    await settle(tester);
    expect(find.text('Photos you shared'), findsOneWidget);
    expect(find.byType(HangoutArt), findsNothing);
    expect(photosWith(s.store, 2).first.msgId, 304);
    await tester.tap(find.bySemanticsLabel(RegExp('Photo 1 of 5')));
    await settle(tester);
    expect(find.textContaining('1 of 5'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('build an avatar and write a bio', (tester) async {
    final s = await startApp(tester);
    await tester.tap(find.text('Settings'));
    await settle(tester);
    await tester.tap(find.text('My profile'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'Drums!');
    await tester.pump();
    expect(find.text('6/80'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.bySemanticsLabel('Face: Grin'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(MyProfileScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.bySemanticsLabel('Face: Grin'));
    await tester.pump();
    final before = s.profiles.version;
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);
    await settle(tester);
    expect(s.profiles.bio, 'Drums!');
    expect(s.profiles.avatar.face, 1);
    expect(s.profiles.version, before + 2);
    await stopApp(tester, s);
  });

  testWidgets('a group picture stays on this phone', (tester) async {
    final s = await startApp(tester);
    await tester.longPress(find.text('#crew'));
    await settle(tester);
    await tester.tap(find.text('Group picture'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Character: Sprout'));
    await tester.pump();
    await tester.ensureVisible(find.text('Save'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(
      AvatarCode.of(s.store.conversation('room:#crew')!.avatar!).character,
      1,
    );
    await stopApp(tester, s);
  });
}
