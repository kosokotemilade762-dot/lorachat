// What people see of Bluetooth and LoRa as one network (PROTOCOL.md §7.7).
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_mesh_link.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/settings/app_settings.dart';
import 'package:lorachat/theme/app_icons.dart';
import 'package:lorachat/ui/screens/person_location_sheet.dart';
import 'package:lorachat/ui/screens/phone_mode_help_screen.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';
import 'package:lorachat/ui/widgets/composer.dart';

import '../link/phone_mesh_link_test.dart' show FakeAir, FakePhone;
import 'app_flow_test.dart' show settle;
import 'phone_offer_test.dart' show OfferApp;
import 'sheets_test.dart' show scrollTo;

const _sam = 0x22220000;

/// Two phones near, one of them with a board.
class _NearSam extends PhoneMeshLink {
  _NearSam({required super.bluetooth})
    : super(transport: FakePhone(FakeAir(), 'me'), userId: 0x11110000);
  int? through = _sam;
  @override
  LinkState get state => LinkState.connected;
  @override
  Set<int> get near => {_sam, 0x33330000};
  @override
  int? get loraVia => through;
  void lose() {
    through = null;
    notifyListeners();
  }
}

void main() {
  testWidgets('"LoRa through Sam", the switch, and "carried by"', (
    tester,
  ) async {
    late _NearSam phones;
    final app = OfferApp();
    await app.start(
      tester,
      phones: (board) => phones = _NearSam(bluetooth: board),
    );
    final sam = Peer(
      userId: _sam,
      nickname: 'Sam',
      nodeId: 0x2222,
      publicKey: Uint8List(32),
      lastSeen: DateTime.now(),
    );
    app.services.store.upsertPeer(sam);
    await tester.pumpWidget(buildApp(app.services));
    await tester.pump();
    unawaited(app.link.setUsePhones(true));
    await settle(tester);
    expect(find.text('2 phones nearby · LoRa through Sam'), findsOneWidget);
    phones.lose();
    await settle(tester);
    expect(find.text('Bluetooth mode · 2 phones nearby'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await settle(tester);
    const label = 'Help nearby phones reach LoRa';
    await scrollTo(tester, label);
    expect(app.link.bridge!.enabled, isTrue, reason: 'on by default');
    await tester.tap(find.text(label));
    await settle(tester);
    expect(app.link.bridge!.enabled, isFalse);
    final saved = await app.services.settings.repo.load();
    expect(saved.settings[AppSettings.helpNearbyKey], 'false');

    final conv = app.services.store.ensureDirect(sam);
    app.services.store.addMessage(
      conv.id,
      ChatMessage(
        msgId: 77,
        text: 'at the gate',
        outgoing: true,
        at: DateTime.now(),
        senderUserId: app.services.store.me.userId,
        senderName: 'You',
        status: DeliveryStatus.transmitted,
      ),
    );
    app.services.store.setCarriedBy(77, 2);
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => ThreadScreen(conversationId: conv.id),
        ),
      ),
    );
    await settle(tester);
    expect(find.textContaining('carried by 2 phones'), findsOneWidget);
    app.services.store.setStatus(77, DeliveryStatus.delivered);
    await settle(tester);
    expect(find.textContaining('carried by'), findsNothing);
    await app.stop(tester);
  });

  testWidgets('the help page shows the way through a friend, also on a small '
      'phone', (tester) async {
    tester.view.physicalSize = const Size(320, 568) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: PhoneModeHelpScreen()));
    await scrollTo(tester, "Sam's board");
    expect(find.text("Sam's board"), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('carried by 2 phones'),
      200,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a draft too long for a reply can be shortened, or sent urgent', (
    tester,
  ) async {
    final draft = TextEditingController(text: 'x' * 140);
    addTearDown(draft.dispose);
    final sent = <String>[];
    Future<bool> send(String t) async {
      sent.add(t);
      return false;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Composer(
            enabled: true,
            controller: draft,
            onSend: send,
            onSendOptions: (t) => send('options $t'),
            replyingTo: ChatMessage(
              msgId: 1,
              text: 'hi',
              outgoing: false,
              at: DateTime.now(),
              senderUserId: _sam,
              senderName: 'Sam',
            ),
          ),
        ),
      ),
    );
    final button = find.byIcon(AppIcons.send);
    await tester.tap(button);
    expect(sent, isEmpty);
    await tester.longPress(button);
    expect(sent.single, startsWith('options'));
    await tester.enterText(find.byType(TextField), 'x' * 139);
    expect(draft.text, hasLength(139));
    await tester.enterText(find.byType(TextField), 'x' * 141);
    expect(draft.text, hasLength(139));
    // What is sent has no space at the end.
    await tester.enterText(find.byType(TextField), '${'x' * 135} ');
    await tester.pump();
    await tester.tap(button);
    expect(sent.last, 'x' * 135);
  });

  test('a position from a list says who passed it on', () {
    final now = DateTime(2026, 12, 27, 20);
    final l = SharedLocation(
      kind: LocationKind.live,
      updatedAt: now,
      via: 'Sam',
    );
    expect(locationWhereLine(l, null, now), endsWith('· via Sam'));
  });
}
