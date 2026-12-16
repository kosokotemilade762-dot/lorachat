import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/protocol/frame.dart';

void main() {
  const base = Duration(minutes: 10);

  test('announce interval stays 10 min up to 10 peers', () {
    expect(ChatService.adaptiveAnnounceInterval(base, 0), base);
    expect(ChatService.adaptiveAnnounceInterval(base, 10), base);
  });

  test('announce interval grows with the crowd, at most 30 min', () {
    expect(
      ChatService.adaptiveAnnounceInterval(base, 20),
      const Duration(minutes: 20),
    );
    expect(
      ChatService.adaptiveAnnounceInterval(base, 50),
      const Duration(minutes: 30),
    );
  });

  test('SOS uses the hop cap, not 7', () {
    expect(ChatService.sosTtl, ttlCap);
    expect(ttlCap, 4);
  });
}
