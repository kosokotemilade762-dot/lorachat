import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/feedback/feedback_service.dart';
import 'package:lorachat/storage/chat_repository.dart';

void main() {
  late MemoryChatRepository repo;
  late List<Map<String, dynamic>> posted;
  var status = 302;
  var offline = false;

  Future<int> post(Uri url, String body) async {
    if (offline) throw const SocketException('no internet');
    posted.add(jsonDecode(body) as Map<String, dynamic>);
    return status;
  }

  FeedbackService make({String endpoint = 'https://example.test/exec'}) =>
      FeedbackService(
        repo: repo,
        endpoint: endpoint,
        token: 'tok',
        post: post,
        random: Random(1),
        now: () => DateTime.utc(2026, 12, 9, 6),
      );

  Future<bool> send(FeedbackService f, [String text = 'love the map']) =>
      f.submit(
        kind: FeedbackKind.like,
        text: '  $text  ',
        contact: '@temi',
        app: '0.5.3',
        firmware: '0.5.0',
        platform: 'android',
      );

  setUp(() {
    repo = MemoryChatRepository();
    posted = [];
    status = 302;
    offline = false;
  });

  test('sends right away with the token and only the expected fields', () async {
    final f = make();
    expect(await send(f), isTrue);
    expect(f.pendingCount, 0);
    expect(posted.single.keys.toSet(), {
      'id', 'kind', 'text', 'contact', 'app', 'firmware', 'platform',
      'created', 'token',
    });
    expect(posted.single['text'], 'love the map');
    expect(posted.single['kind'], 'like');
    expect(posted.single['token'], 'tok');
  });

  test('offline: kept on the phone, survives a restart, sent later', () async {
    offline = true;
    final f = make();
    expect(await send(f), isFalse);
    expect(f.pendingCount, 1);

    final saved = (await repo.load()).settings;

    final restarted = FeedbackService(
      repo: repo,
      saved: saved,
      endpoint: 'https://example.test/exec',
      post: post,
    );
    offline = false;
    await restarted.flush();
    expect(restarted.pendingCount, 0);
    expect(posted.single['text'], 'love the map');
    expect((await repo.load()).settings[FeedbackService.settingKey], '[]');
  });

  test('a server error keeps the note; order is kept', () async {
    status = 500;
    final f = make();
    await send(f, 'one');
    await send(f, 'two');
    expect(f.pendingCount, 2);
    status = 200;
    posted.clear();
    await f.flush();
    expect(posted.map((p) => p['text']), ['one', 'two']);
  });

  test('no URL in the build: saved, never posted', () async {
    final f = make(endpoint: '');
    expect(f.configured, isFalse);
    expect(await send(f), isFalse);
    expect(f.pendingCount, 1);
    expect(posted, isEmpty);
  });

  test('long text is cut and the queue is capped', () async {
    offline = true;
    final f = make();
    await send(f, 'x' * 5000);
    for (var i = 0; i < FeedbackService.maxPending + 5; i++) {
      await send(f, 'n$i');
    }
    expect(f.pendingCount, FeedbackService.maxPending);
    offline = false;
    await f.flush();
    expect(posted.first['text'], 'n5');
    expect(posted.every((p) => (p['text'] as String).length <= 1000), isTrue);
  });
}
