// Board names (PROTOCOL.md §4.1, DECISIONS #115).
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/board_memory.dart';
import 'package:lorachat/link/board_name.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/storage/chat_repository.dart';

import 'ble_node_link_test.dart' show FakeTransport;

void main() {
  test('names are cut to 20 bytes between two characters', () {
    expect(fitBoardName("  Temi's board  "), "Temi's board");
    expect(fitBoardName('🎶' * 10), '🎶' * 5);
    expect(utf8.encode(fitBoardName('é' * 15)), hasLength(20));
    expect(fitBoardName('two\nlines'), 'twolines');
    expect(() => BleSetName('a' * 21).encode(), throwsArgumentError);
    expect(() => const BleSetName('a\nb').encode(), throwsArgumentError);
  });

  test('naming a board: shown everywhere, remembered, and taken away', () {
    fakeAsync((fake) {
      final t = FakeTransport();
      final link = BleNodeLink(transport: t);
      final repo = MemoryChatRepository();
      BoardMemory(link: link, repo: repo).start(const {});
      link.startScan();
      fake.flushMicrotasks();
      t.scanCtrl.add(const BleDevice('aa', 'LoRaChat-1A2B', -60));
      fake.flushMicrotasks();
      link.connect(link.discovered.single);
      fake.elapse(const Duration(seconds: 1));
      expect(link.nodeName, isNull, reason: 'the board has not said yet');

      bool? ok;
      void name(String n, {bool answers = true}) {
        ok = null;
        setBoardName(link, n).then((v) => ok = v);
        fake.flushMicrotasks();
        expect((t.writes.last as BleSetName).name, n);
        if (answers) t.toPhone(BleNodeName(n));
        fake.elapse(const Duration(seconds: 4));
      }

      name("Temi's board");
      expect(ok, isTrue);
      expect(link.nodeName, "Temi's board");
      expect(link.board!.name, "Temi's board");
      late Map<String, String> saved;
      repo.load().then((d) => saved = d.settings);
      fake.flushMicrotasks();
      expect(saved[BoardMemory.nameKey], "Temi's board");

      name('Kofi', answers: false); // older firmware
      expect(ok, isFalse);
      expect(link.nodeName, "Temi's board");

      name('');
      expect(ok, isTrue);
      expect(link.board!.name, 'LoRaChat-1A2B');

      // Another board: its name isn't known yet.
      link.connect(const DiscoveredBoard(id: 'bb', name: 'B', rssi: 0));
      expect(link.nodeName, isNull);
      link.disconnect();
      fake.flushMicrotasks();
    });
  });
}
