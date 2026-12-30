// Making, sharing and scanning into a room, through the real screens.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/chat/room_invite.dart';
import 'package:lorachat/crypto/user_id.dart';
import 'package:lorachat/crypto/verify_code.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';
import 'package:lorachat/ui/widgets/composer.dart';
import 'package:lorachat/ui/widgets/qr_camera_view.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../chat/inbox_tools_test.dart' show text;
import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;

/// A phone's screen, so that lists and sheets lay out as they do there.
void usePhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Future<void> openJoinSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('New message'));
  await settle(tester);
  await tester.tap(find.text('Join or create a room'));
  await settle(tester);
}

/// Taps Join and gives the real key derivation (Argon2id) time to finish.
Future<void> join(WidgetTester tester, String name, String password) async {
  await tester.enterText(
    find.widgetWithText(TextField, 'Room name, like crew'),
    name,
  );
  await tester.enterText(find.byType(TextField).last, password);
  await tester.pump();
  await tester.runAsync(() async {
    await tester.tap(find.text('Join room'));
    await tester.pump();
    for (var i = 0; i < 200; i++) {
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
  });
  await settle(tester);
}

/// The camera view hands each code it reads to the scan screen.
Future<void> scan(WidgetTester tester, String code) async {
  tester.widget<QrCameraView>(find.byType(QrCameraView)).onCode(code);
  await tester.pump();
  await settle(tester);
}

void main() {
  testWidgets('new message: a person nearby, and no public chat', (
    tester,
  ) async {
    usePhone(tester);
    final s = await startApp(tester);
    await tester.tap(find.byTooltip('New message'));
    await settle(tester);
    expect(find.text('Everyone nearby'), findsNothing);
    expect(find.textContaining('#mesh'), findsNothing);
    await tester.tap(find.text('Ada').last);
    await settle(tester);
    expect(s.store.openConversationId, 'dm:2');
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);

    await tester.tap(find.byTooltip('New message'));
    await settle(tester);
    await tester.tap(find.text('Scan an invite'));
    await settle(tester);
    expect(find.text('Scan code'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('where an SOS to everyone is kept, nobody can write or react', (
    tester,
  ) async {
    usePhone(tester);
    final s = await startApp(tester);
    s.store.addMessage(ChatService.meshRoomId, text(950, 'from an old app'));
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const ThreadScreen(conversationId: ChatService.meshRoomId),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('from an old app'), findsOneWidget);
    expect(find.byType(Composer), findsNothing);
    await tester.longPress(find.text('from an old app'));
    await settle(tester);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Reply'), findsNothing);
    await stopApp(tester, s);
  });

  testWidgets('new message: a blocked person is not offered', (tester) async {
    usePhone(tester);
    final s = await startApp(tester);
    s.store.setBlocked(2, true);
    await tester.pump();
    await tester.tap(find.byTooltip('New message'));
    await settle(tester);
    expect(find.text('Nobody has announced themselves yet'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('a bad room name is explained; a good one opens the room', (
    tester,
  ) async {
    usePhone(tester);
    final s = await startApp(tester);
    await openJoinSheet(tester);
    await join(tester, 'no spaces!', '');
    expect(find.textContaining('Use 1–24 letters'), findsOneWidget);

    expect(find.byTooltip('Show password'), findsOneWidget);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(find.byTooltip('Hide password'), findsOneWidget);

    await join(tester, 'Stage', 'secret');
    expect(s.store.openConversationId, 'room:#stage');
    final room = s.store.conversation('room:#stage')!;
    expect([room.joined, room.protectedRoom], [true, true]);

    // Its invite code holds this room and its key, and warns about it.
    await tester.tap(find.byTooltip('Invite with a QR code'));
    await settle(tester);
    expect(find.text('Invite to #stage'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.textContaining('works like the password'), findsOneWidget);
    expect(find.textContaining('its last 6 hours'), findsOneWidget);
    final invite = RoomInvite.decode(s.service.inviteFor(room.id)!.encode())!;
    expect([invite.name, invite.protectedRoom], ['#stage', true]);
    await stopApp(tester, s);
  });

  group('scanning', () {
    Future<AppServices> openScanner(WidgetTester tester) async {
      usePhone(tester);
      final s = await startApp(tester);
      await openJoinSheet(tester);
      await tester.tap(find.text('Scan invite'));
      await settle(tester);
      expect(find.text('Scan code'), findsOneWidget);
      return s;
    }

    testWidgets('a room invite joins and opens the room', (tester) async {
      final s = await openScanner(tester);
      final key = Uint8List(32)..fillRange(0, 32, 7);
      await scan(
        tester,
        RoomInvite(name: '#camp', key: key, protectedRoom: true).encode(),
      );
      expect(s.store.openConversationId, 'room:#camp');
      expect(s.keys.room('#camp'), key);
      await stopApp(tester, s);
    });

    testWidgets('other codes and your own code say what they are', (
      tester,
    ) async {
      final s = await openScanner(tester);
      await scan(tester, 'https://example.com');
      expect(find.textContaining("isn't a LoRaChat code"), findsOneWidget);
      await scan(tester, s.service.myVerifyCode);
      expect(find.text("That's your own code."), findsOneWidget);
      await stopApp(tester, s);
    });

    testWidgets('someone you already have: says so by name', (tester) async {
      final s = await openScanner(tester);
      final key = Uint8List(32)..fillRange(0, 32, 9);
      s.store
        ..upsertPeer(
          Peer(
            userId: userIdFromPublicKey(key),
            nickname: 'Nia',
            nodeId: 0x2000,
            publicKey: key,
            lastSeen: DateTime(2026, 12, 22, 20),
          ),
        )
        ..setVerified(userIdFromPublicKey(key), true);
      await scan(tester, VerifyCode.encode(key));
      expect(find.text('Scan code'), findsNothing);
      expect(find.text('Nia is already in your contacts.'), findsOneWidget);
      await stopApp(tester, s);
    });

    testWidgets('a code scanned twice before they are heard', (tester) async {
      final s = await openScanner(tester);
      final key = Uint8List(32)..fillRange(0, 32, 9);
      s.store.addPreVerified(key);
      await scan(tester, VerifyCode.encode(key));
      expect(
        find.textContaining('You already scanned this code'),
        findsOneWidget,
      );
      await stopApp(tester, s);
    });
  });

  testWidgets('My code shows your name, and a reset changes the code', (
    tester,
  ) async {
    usePhone(tester);
    final s = await startApp(tester);
    await tester.tap(find.text('People'));
    await settle(tester);
    await tester.tap(find.byTooltip('My code'));
    await settle(tester);
    expect(find.text('Zoë'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    final before = s.service.myVerifyCode;

    await tester.scrollUntilVisible(
      find.text('Reset my QR code'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Reset my QR code'));
    await settle(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(s.service.myVerifyCode, before);

    await tester.tap(find.text('Reset my QR code'));
    await settle(tester);
    await tester.tap(find.text('Reset'));
    await settle(tester);
    expect(s.service.myVerifyCode, isNot(before));
    await stopApp(tester, s);
  });
}
