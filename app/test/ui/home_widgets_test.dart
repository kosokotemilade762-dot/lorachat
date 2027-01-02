import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/home_widgets/home_widgets.dart';
import 'package:lorachat/protocol/payloads.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;

void main() {
  const channel = MethodChannel('lorachat/widgets');

  ChatMessage from(int id, String s, {MessageEffect? fx, DisappearTimer? t}) =>
      ChatMessage(
        msgId: id,
        text: s,
        outgoing: false,
        at: DateTime(2026, 12, 22, 22, 0, id % 60),
        senderUserId: 2,
        senderName: 'Ada',
        status: DeliveryStatus.delivered,
        effect: fx ?? MessageEffect.none,
        timer: t ?? DisappearTimer.off,
      );

  testWidgets('what the widgets show, and never show', (tester) async {
    final s = await startApp(tester);
    final w = HomeWidgets(
      store: s.store,
      link: s.link,
      settings: s.settings,
      location: s.location,
    );
    final now = DateTime(2026, 12, 22, 20, 5);
    String json() => jsonEncode(w.snapshot(now));

    expect(json(), isNot(contains('hello')), reason: 'text is off by default');
    expect(json(), contains('Ada · 1 new'));
    expect(json(), contains('Board not connected'));
    s.settings.widgetText = true;
    expect(json(), contains('Ada: hello'));

    s.store.addMessage('dm:2', from(1000, 'psst', fx: MessageEffect.hidden));
    expect(json(), isNot(contains('psst')));
    s.store.addMessage('dm:2', from(1001, 'poof', t: DisappearTimer.hour));
    expect(json(), isNot(contains('poof')));

    s.store.setPinned('room:#crew', true);
    expect(json(), contains('"letter":"C"'));
    s.store.setMuted('room:#crew', Conversation.mutedForever);
    expect(w.snapshot(now)['unread'], 3, reason: 'muted chats do not count');
    s.store.setBlocked(2, true);
    expect(json(), isNot(contains('Ada')));
    await stopApp(tester, s);
  });

  testWidgets('switching message text off clears the Home Screen at once', (
    tester,
  ) async {
    final shown = <String>[];
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'update') shown.add(call.arguments as String);
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    final s = await startApp(tester);
    s.settings.widgetText = true;
    final w = HomeWidgets(
      store: s.store,
      link: s.link,
      settings: s.settings,
      location: s.location,
    )..start();
    await tester.pump(const Duration(seconds: 2));
    expect(shown.last, contains('Ada: hello'));
    s.settings.widgetText = false;
    await tester.pump(); // no waiting for the next pause
    expect(shown.last, isNot(contains('hello')));
    w.dispose();
    await stopApp(tester, s);
  });

  testWidgets('tapping a widget opens its place in the app', (tester) async {
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'takeRoute' ? 'chat:dm:2' : null,
    );
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    final s = await startApp(tester);
    await settle(tester);
    expect(find.text('hello'), findsOneWidget, reason: "Ada's chat is open");

    Future<void> tap(String route) async {
      await m.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('open', route)),
        (_) {},
      );
      await settle(tester);
    }

    await tap('sos');
    expect(find.text('SOS to everyone nearby'), findsOneWidget);
    expect(s.location.sos, isNull, reason: 'it never sends by itself');
    await tap('board');
    expect(find.text('SOS to everyone nearby'), findsNothing);
    await stopApp(tester, s);
  });
}
