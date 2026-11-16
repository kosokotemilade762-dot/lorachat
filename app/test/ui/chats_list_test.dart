import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';

void main() {
  testWidgets('a joined room with no messages shows in the chat list', (
    tester,
  ) async {
    late final AppServices s;
    final repo = MemoryChatRepository();
    await repo.setSetting('nickname', 'Zoë');
    await repo.upsertConversation(
      Conversation.room(
        id: 'room:#crew',
        title: '#crew',
        roomTag: 2027,
        joined: true,
        protectedRoom: true,
      ),
    );
    (await tester.runAsync(() async {
      s = await createServices(
        notifications: NoNotifications(),
        repo: repo,
        secrets: MemorySecretStore(),
      );
    }));
    await tester.pumpWidget(buildApp(s));
    await tester.pump();
    expect(find.text('#crew'), findsOneWidget);
    expect(find.text('Password room · members only'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    s.dispose();
  });
}
