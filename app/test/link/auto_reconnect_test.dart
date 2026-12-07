import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/auto_reconnect.dart';
import 'package:lorachat/link/background_keeper.dart';
import 'package:lorachat/link/background_service.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/storage/chat_repository.dart';

/// A board that answers only while [reachable]; connecting takes 1 s.
class TestLink extends NodeLink {
  bool reachable = true;
  int connects = 0;
  int waits = 0;
  bool _waiting = false;
  Timer? _t;

  @override
  bool get waitingForBoard => _waiting;

  /// Like iOS: stays "connecting" until the board is reachable, however long.
  @override
  Future<void> connectWhenInRange(DiscoveredBoard b) async {
    waits++;
    _waiting = true;
    setBoard(b);
    setState(LinkState.connecting);
  }

  void comeBack() {
    reachable = true;
    if (_waiting) {
      _waiting = false;
      setState(LinkState.connected);
    }
  }

  @override
  bool get isDemo => false;
  @override
  Future<void> startScan() async => setState(LinkState.scanning);
  @override
  Future<void> stopScan() async => setState(LinkState.idle);
  @override
  Future<void> connect(DiscoveredBoard b) async {
    connects++;
    setBoard(b);
    setState(LinkState.connecting);
    _t = Timer(const Duration(seconds: 1), () {
      setState(reachable ? LinkState.connected : LinkState.idle);
    });
  }

  @override
  Future<void> disconnect() async {
    _t?.cancel();
    _waiting = false;
    setBoard(null);
    setState(LinkState.idle);
  }

  void drop() => setState(LinkState.lost);

  @override
  Future<void> writeBytes(Uint8List bytes) async {}
}

const board = DiscoveredBoard(id: 'aa:bb', name: "Temi's board", rssi: -60);

void main() {
  test('remembers the board and reconnects after a drop, with backoff', () {
    fakeAsync((fake) {
      final link = TestLink();
      final repo = MemoryChatRepository();
      final auto = AutoReconnect(link: link, repo: repo)..start();
      expect(auto.active, isFalse); // nothing remembered yet

      link.connect(board);
      fake.elapse(const Duration(seconds: 2));
      expect(link.state, LinkState.connected);
      expect(auto.board?.id, 'aa:bb');
      expect(auto.active, isTrue);

      // Out of range: tries after 2 s, then 5 s, 10 s...
      link.reachable = false;
      link.drop();
      fake.elapse(const Duration(seconds: 2));
      expect(link.connects, 2);
      fake.elapse(const Duration(seconds: 1)); // attempt fails
      fake.elapse(const Duration(seconds: 5));
      expect(link.connects, 3);
      fake.elapse(const Duration(seconds: 1));
      fake.elapse(const Duration(seconds: 10));
      expect(link.connects, 4);

      // Back in range.
      link.reachable = true;
      fake.elapse(const Duration(seconds: 60));
      expect(link.state, LinkState.connected);
      final tries = link.connects;
      fake.elapse(const Duration(minutes: 5));
      expect(link.connects, tries, reason: 'no attempts while connected');
      auto.dispose();
    });
  });

  test('remembered across restarts; Disconnect stops it until you pair again', () {
    fakeAsync((fake) {
      final repo = MemoryChatRepository();
      final first = TestLink();
      final a1 = AutoReconnect(link: first, repo: repo)..start();
      first.connect(board);
      fake.elapse(const Duration(seconds: 2));
      a1.dispose();

      // "Restart": a new link and AutoReconnect from the saved settings.
      late Map<String, String> saved;
      repo.load().then((d) => saved = d.settings);
      fake.flushMicrotasks();
      final link = TestLink();
      final auto = AutoReconnect(link: link, repo: repo, saved: saved)..start();
      fake.elapse(const Duration(seconds: 2));
      expect(link.state, LinkState.connected);
      expect(link.board?.name, "Temi's board");

      auto.disconnectByUser();
      fake.elapse(const Duration(minutes: 5));
      expect(link.state, LinkState.idle);
      expect(auto.active, isFalse);
      expect(link.connects, 1);

      // Pairing again (by hand) turns it back on.
      link.connect(board);
      fake.elapse(const Duration(seconds: 2));
      expect(auto.active, isTrue);
      auto.dispose();
    });
  });

  test('background service runs while connected or reconnecting', () {
    fakeAsync((fake) {
      final link = TestLink();
      final auto = AutoReconnect(link: link, repo: MemoryChatRepository())
        ..start();
      final bg = FakeBackgroundService();
      final keeper = BackgroundKeeper(link: link, auto: auto, service: bg);
      expect(bg.running, isFalse);

      link.connect(board);
      fake.elapse(const Duration(seconds: 2));
      expect(bg.text, contains('Connected to'));

      link.reachable = false;
      link.drop();
      fake.flushMicrotasks();
      expect(bg.text, contains("Looking for Temi's board"));

      auto.disconnectByUser();
      fake.flushMicrotasks();
      expect(bg.running, isFalse);
      keeper.dispose();
      auto.dispose();
    });
  });

  test('iOS waiting mode: one open request, no timers, until the board is back', () {
    fakeAsync((fake) {
      final link = TestLink();
      final auto = AutoReconnect(
        link: link,
        repo: MemoryChatRepository(),
        waitForBoard: true,
      )..start();
      link.connect(board);
      fake.elapse(const Duration(seconds: 2));
      expect(link.state, LinkState.connected);

      link.reachable = false;
      link.drop();
      fake.elapse(Duration.zero);
      expect(link.waits, 1, reason: 'asked right away, no backoff');
      fake.elapse(const Duration(hours: 1));
      expect(link.waits, 1);
      expect(link.connects, 1, reason: 'no timed attempts while waiting');
      expect(fake.pendingTimers, isEmpty);

      link.comeBack();
      fake.flushMicrotasks();
      expect(link.state, LinkState.connected);
      auto.dispose();
    });
  });
}
