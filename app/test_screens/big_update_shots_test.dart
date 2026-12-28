// The big update's screens to PNG for a design check (screenshots.yml).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/profile/avatar_code.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/settings/app_settings.dart';
import 'package:lorachat/ui/routes.dart';
import 'package:lorachat/ui/screens/contact_screen.dart';
import 'package:lorachat/ui/screens/my_profile_screen.dart';
import 'package:lorachat/ui/screens/sos_screen.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';
import 'package:lorachat/ui/widgets/avatar_art.dart';
import 'package:lorachat/ui/widgets/message_effects.dart';

import '../test/chat/inbox_tools_test.dart' show peer, text;
import '../test/ui/inbox_flow_test.dart' show startApp, stopApp;
import '../test/ui/profile_flow_test.dart' show photo;
import 'screenshots_test.dart' show framed, loadFonts, outDir, shot;

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUpAll(loadFonts);

  for (final theme in [ThemeChoice.dark, ThemeChoice.light]) {
    testWidgets('big update ${theme.name}', (tester) async {
      if (outDir.isEmpty) return;
      tester.view.physicalSize = const Size(412 * 2, 860 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final t = theme.name;
      final s = await startApp(tester);
      s.settings.theme = theme;
      final names = ['Kofi', 'Mia', 'Drummer', 'Sam'];
      for (var i = 0; i < names.length; i++) {
        s.store.upsertPeer(peer(10 + i * 7, names[i]));
        final dm = s.store.ensureDirect(s.store.peer(10 + i * 7)!);
        s.store.addMessage(
          dm.id,
          text(500 + i, 'see you at the front', from: 10 + i * 7, name: names[i]),
        );
      }
      const crew = 'room:#crew';
      s.store
        ..setPinned(crew, true)
        ..setPinned('dm:10', true)
        ..setPinned('dm:17', true)
        ..setPin(crew, const MessagePin(msgId: 900, at: 1, on: true, by: 2), now: DateTime.now().millisecondsSinceEpoch ~/ 1000)
        ..addMessage(
          crew,
          ChatMessage(
            msgId: 910,
            text: 'surprise for Mia, do not tell her',
            outgoing: false,
            at: DateTime(2026, 12, 22, 21),
            senderUserId: 2,
            senderName: 'Ada',
            status: DeliveryStatus.delivered,
            effect: MessageEffect.hidden,
          ),
        )
        ..addMessage(
          crew,
          ChatMessage(
            msgId: 911,
            text: '📊 Food after?',
            outgoing: true,
            at: DateTime(2026, 12, 22, 21, 1),
            senderUserId: s.store.me.userId,
            senderName: 'You',
            status: DeliveryStatus.delivered,
            timer: DisappearTimer.hour,
            readAt: DateTime(2100),
            poll: PollState(
              question: 'Food after?',
              choices: ['Tacos', 'Pizza', 'Sleep'],
              votes: {2: (0, 1), 10: (0, 1), 17: (1, 1)},
            ),
          ),
        )
        ..addNotice(
          crew,
          ChatMessage(
            msgId: 912,
            text: "Ada set messages to disappear 1 hour after they're read",
            outgoing: false,
            at: DateTime(2026, 12, 22, 21, 2),
            senderUserId: 2,
            senderName: 'Ada',
            notice: true,
          ),
        );
      s.store.peer(2)!
        ..profileCode = 'x'
        ..profileVersion = 1
        ..bio = 'Front row or nothing. Ask me about synths.'
        ..avatar = 0x05000301;
      await tester.pumpWidget(framed(buildApp(s)));
      await settle(tester);
      await shot(tester, '01_inbox_$t');

      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      Future<void> page(String name, Widget w, {double scroll = 0}) async {
        nav.push(slideRoute<void>(w));
        await settle(tester);
        if (scroll != 0) {
          await tester.drag(
            find.byType(Scrollable).last,
            Offset(0, -scroll),
            warnIfMissed: false,
          );
          await settle(tester);
        }
        await shot(tester, '${name}_$t');
      }

      Future<void> back() async {
        nav.pop();
        await settle(tester);
      }

      await page('02_group', const ThreadScreen(conversationId: crew));
      await tester.longPress(find.textContaining('meet at gate C').last);
      await settle(tester);
      await shot(tester, '03_message_menu_$t');
      await tester.tapAt(const Offset(200, 850));
      await settle(tester);
      await tester.tap(find.byTooltip('Chat options'));
      await settle(tester);
      await shot(tester, '04_options_$t');
      await tester.tapAt(const Offset(200, 20));
      await settle(tester);
      showScreenEffect(
        tester.element(find.byType(ThreadScreen)),
        theme == ThemeChoice.dark
            ? MessageEffect.fireworks
            : MessageEffect.confetti,
      );
      for (var i = 0; i < 24; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await shot(tester, '05_effect_$t');
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await back();

      await page('06_profile', const ContactScreen(userId: 2));
      await back();
      for (var i = 0; i < 6; i++) {
        s.store.addMessage('dm:2', photo(300 + i, mine: i.isEven));
      }
      await tester.runAsync(() => Future<void>.delayed(
        const Duration(milliseconds: 200),
      ));
      await page('07_profile_photos', const ContactScreen(userId: 2));
      await back();
      await page('08_my_profile', const MyProfileScreen());
      await back();
      unawaited(s.location.startSos(groupId: crew));
      await settle(tester);
      await page('09_group_sos', const SosScreen(groupId: crew));
      await back();
      unawaited(s.location.cancelSos(groupId: crew));
      await stopApp(tester, s);
    });
  }

  testWidgets('avatars', (tester) async {
    if (outDir.isEmpty) return;
    tester.view.physicalSize = const Size(412 * 2, 860 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      framed(
        MaterialApp(
          home: Scaffold(
            body: SafeArea(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < 8; i++)
                    AvatarArt(
                      avatar: AvatarCode(character: i, color: i),
                      size: 94,
                    ),
                  for (var i = 0; i < 8; i++)
                    AvatarArt(
                      avatar: AvatarCode(character: 4, color: 3, face: i),
                      size: 94,
                    ),
                  for (var i = 0; i < 8; i++)
                    AvatarArt(
                      avatar: AvatarCode(
                        character: i,
                        color: (i + 5) % 10,
                        accessory: i,
                      ),
                      size: 94,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await shot(tester, '10_avatars');
  });
}
