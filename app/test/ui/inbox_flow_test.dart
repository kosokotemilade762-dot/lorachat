import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

import '../chat/inbox_tools_test.dart' show peer, text;
import 'app_flow_test.dart' show settle;

/// The app with a room, a DM and [extra] old messages, no board.
Future<AppServices> startApp(WidgetTester tester, {int extra = 0}) async {
  final repo = MemoryChatRepository();
  await repo.setSetting('nickname', 'Zoë');
  // Answered, so the notice isn't in the way.
  await repo.setSetting('internet', 'false');
  late AppServices s;
  await tester.runAsync(() async {
    s = await createServices(
      notifications: NoNotifications(),
      repo: repo,
      secrets: MemorySecretStore(),
    );
  });
  s.store
    ..upsertPeer(peer(2, 'Ada'))
    ..ensureRoom('room:#crew', '#crew', 7, joined: true);
  for (var i = 0; i < extra; i++) {
    s.store.addMessage('room:#crew', text(100 + i, 'filler number $i'));
  }
  s.store
    ..addMessage('room:#crew', text(900, 'meet at gate C'))
    ..addMessage(s.store.ensureDirect(s.store.peer(2)!).id, text(901, 'hello'));
  await tester.pumpWidget(buildApp(s));
  await tester.pump();
  return s;
}

Future<void> stopApp(WidgetTester tester, AppServices s) async {
  await tester.pumpWidget(const SizedBox());
  s.dispose();
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  testWidgets('pin from the options sheet, then mute', (tester) async {
    final s = await startApp(tester);
    await tester.longPress(find.text('#crew'));
    await settle(tester);
    await tester.tap(find.text('Pin to the top'));
    await settle(tester);
    expect(s.store.pinnedConversations.single.title, '#crew');
    expect(find.bySemanticsLabel(RegExp('#crew, pinned')), findsOneWidget);

    await tester.longPress(find.text('Ada'));
    await settle(tester);
    await tester.tap(find.text('Mute'));
    await settle(tester);
    await tester.tap(find.text('For 8 hours'));
    await settle(tester);
    expect(find.bySemanticsLabel(RegExp('Muted')), findsWidgets);
    await stopApp(tester, s);
  });

  testWidgets('search finds an old message and jumps to it', (tester) async {
    final s = await startApp(tester, extra: 80);
    await tester.enterText(find.byType(TextField), 'number 12');
    await tester.pump();
    expect(find.text('Messages'), findsOneWidget);
    await tester.tap(find.textContaining('filler number 12').last);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('filler number 12'), findsOneWidget);
    expect(find.text('meet at gate C'), findsNothing); // scrolled away
    await stopApp(tester, s);
  });

  testWidgets('folder tabs filter the inbox', (tester) async {
    final s = await startApp(tester);
    final f = s.store.addFolder('Festival');
    s.store.setInFolder(f.id, 'room:#crew', true);
    await tester.pump();
    await tester.tap(find.text('Festival'));
    await tester.pump();
    expect(find.text('#crew'), findsOneWidget);
    expect(find.text('Ada'), findsNothing);
    await tester.tap(find.text('All'));
    await tester.pump();
    expect(find.text('Ada'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('long-press, Delete removes the message here', (tester) async {
    final s = await startApp(tester);
    await tester.tap(find.text('#crew'));
    await settle(tester);
    await tester.longPress(find.text('meet at gate C'));
    await settle(tester);
    await tester.tap(find.text('Delete'));
    await settle(tester);
    expect(find.textContaining('Others still have it'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await settle(tester);
    expect(find.text('meet at gate C'), findsNothing);
    expect(s.store.isDeleted('room:#crew', 2, 900), isTrue);
    await stopApp(tester, s);
  });

  testWidgets('rename and block from the contact screen', (tester) async {
    final s = await startApp(tester);
    await tester.tap(find.text('People'));
    await settle(tester);
    await tester.tap(find.text('Ada'));
    await settle(tester);
    await tester.tap(find.byTooltip('Rename'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'Drummer');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.text('Drummer'), findsOneWidget);
    expect(find.textContaining('Goes by Ada'), findsOneWidget);
    await tester.tap(find.text('Block'));
    await settle(tester);
    await tester.tap(find.text('Block').last);
    await settle(tester);
    expect(s.store.isBlocked(2), isTrue);
    expect(find.text('Unblock'), findsOneWidget);
    expect(s.store.activeConversations.map((c) => c.id), isNot(contains('dm:2')));
    await stopApp(tester, s);
  });
}
