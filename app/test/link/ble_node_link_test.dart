import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/board_memory.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/switchable_node_link.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';

/// A phone's Bluetooth with one fake board behind it that answers like the
/// firmware: GET_INFO -> NODE_INFO, SEND -> TX_DONE.
class FakeTransport implements BleTransport {
  BlePermission permission = BlePermission.granted;
  BleRadioStatus status = BleRadioStatus.ready;
  final scanCtrl = StreamController<BleDevice>.broadcast();
  StreamController<BleConnState>? conn;
  StreamController<List<int>>? notifyCtrl;
  final writes = <BleMessage>[];
  int nodeId = 0x1A2B;

  /// What the board puts on the air.
  void Function(BleSend)? onAir;
  bool failConnect = false;
  int connects = 0;
  Duration? lastTimeout;
  bool hang = false;
  bool stuckWrites = false;
  bool failWrites = false;
  Completer<void>? slowWrites;
  bool noInfo = false;
  bool noTxDone = false;
  bool queueFull = false;
  Completer<BleRadioStatus>? slowStatus;
  final statusCtrl = StreamController<BleRadioStatus>.broadcast();
  int mtuAsked = 0;
  int openedSettings = 0;

  @override
  Future<BlePermission> ensurePermissions() async => permission;
  @override
  Future<BleRadioStatus> readyStatus() async =>
      slowStatus == null ? status : await slowStatus!.future;
  @override
  Stream<BleRadioStatus> statusChanges() => statusCtrl.stream;
  @override
  Stream<BleDevice> scan() => scanCtrl.stream;
  @override
  Stream<BleConnState> connect(String id, {required Duration? timeout}) {
    connects++;
    lastTimeout = timeout;
    conn = StreamController<BleConnState>(
      onListen: () {
        conn!.add(BleConnState.connecting);
        if (hang) return;
        Timer(const Duration(milliseconds: 300), () {
          if (conn!.isClosed) return;
          conn!.add(
            failConnect ? BleConnState.disconnected : BleConnState.connected,
          );
        });
      },
      onCancel: () => conn?.close(),
    );
    return conn!.stream;
  }

  @override
  Future<int> requestMtu(String id, int mtu) async {
    mtuAsked = mtu;
    return mtu;
  }

  @override
  Stream<List<int>> subscribe(String id) {
    notifyCtrl = StreamController<List<int>>();
    return notifyCtrl!.stream;
  }

  @override
  Future<void> write(String id, List<int> data) async {
    if (stuckWrites) return Completer<void>().future;
    if (failWrites) throw StateError('write failed');
    if (slowWrites != null) await slowWrites!.future;
    final m = BleMessage.decode(Uint8List.fromList(data));
    writes.add(m);
    switch (m) {
      case BleGetInfo() when noInfo:
        break;
      case BleGetInfo():
        toPhone(
          BleNodeInfo(
            nodeId: nodeId,
            protoVer: 1,
            defaultTtl: 3,
            queueDepth: 0,
            batteryMv: 0,
            fwVersion: '0.4.0',
          ),
        );
      case final BleSend s when queueFull:
        toPhone(BleTxDone(msgId: s.msgId, status: TxStatus.queueFull));
      case BleSend() when noTxDone:
        break;
      case final BleSend s:
        toPhone(BleTxDone(msgId: s.msgId, status: TxStatus.sent));
        onAir?.call(s);
      default:
        break;
    }
  }

  void toPhone(BleMessage m) => notifyCtrl?.add(m.encode());

  /// The board walks out of range.
  void drop() => conn?.add(BleConnState.disconnected);

  @override
  Future<void> openSettings() async => openedSettings++;
}

void main() {
  late FakeTransport t;
  late BleNodeLink link;

  // Created inside each fakeAsync zone, so their streams and timers run on
  // the fake clock.
  void fresh() {
    t = FakeTransport();
    link = BleNodeLink(transport: t);
  }

  setUp(fresh);

  void scanAndConnect(FakeAsync fake) {
    link.startScan();
    fake.flushMicrotasks();
    t.scanCtrl.add(const BleDevice('aa', 'LoRaChat-1A2B', -60));
    fake.flushMicrotasks();
    link.connect(link.discovered.single);
    fake.elapse(const Duration(seconds: 1));
  }

  test('permission refused: stays idle and says why', () async {
    t.permission = BlePermission.denied;
    await link.startScan();
    expect(link.state, LinkState.idle);
    expect(link.problem, BleProblem.permissionDenied);
    t.permission = BlePermission.blocked;
    await link.startScan();
    expect(link.problem, BleProblem.permissionBlocked);
    await link.openSettings();
    expect(t.openedSettings, 1);
  });

  test('Bluetooth off: stays idle and says so', () async {
    t.status = BleRadioStatus.off;
    await link.startScan();
    expect(link.state, LinkState.idle);
    expect(link.problem, BleProblem.bluetoothOff);
  });

  test('scan lists boards strongest first, then times out', () {
    fakeAsync((fake) {
      fresh();
      link.startScan();
      fake.flushMicrotasks();
      expect(link.state, LinkState.scanning);
      t.scanCtrl
        ..add(const BleDevice('aa', 'LoRaChat-1A2B', -80))
        ..add(const BleDevice('bb', 'LoRaChat-0C0D', -50))
        ..add(const BleDevice('aa', 'LoRaChat-1A2B', -70)); // seen again
      fake.flushMicrotasks();
      expect(link.discovered.map((b) => b.name), [
        'LoRaChat-0C0D',
        'LoRaChat-1A2B',
      ]);
      fake.elapse(const Duration(seconds: 21));
      expect(link.state, LinkState.idle);
      expect(link.problem, isNull, reason: 'boards were found');
    });
  });

  test('a scan that finds nothing says so', () {
    fakeAsync((fake) {
      fresh();
      link.startScan();
      fake.elapse(const Duration(seconds: 21));
      expect(link.state, LinkState.idle);
      expect(link.problem, BleProblem.noneFound);
    });
  });

  test('connect: MTU 247, subscribe, GET_INFO, node info arrives', () {
    fakeAsync((fake) {
      fresh();
      scanAndConnect(fake);
      expect(link.state, LinkState.connected);
      expect(t.mtuAsked, 247);
      expect(t.writes.first, isA<BleGetInfo>());
      expect(link.nodeInfo?.nodeId, 0x1A2B);
      expect(link.nodeInfo?.fwVersion, '0.4.0');
    });
  });

  test('frames from the board reach listeners; sends get TX_DONE', () {
    fakeAsync((fake) {
      fresh();
      scanAndConnect(fake);
      final got = <BleMessage>[];
      link.messages.listen(got.add);
      final pong = Frame(
        type: FrameType.ping,
        ttl: 2,
        src: 0x2E11,
        dst: 0x1A2B,
        msgId: 9,
        payload: const PingPayload(replyTo: 42).encode(),
      );
      t.toPhone(BleRecv(rssi: -91, frame: pong.encode()));
      link.send(
        BleSend(
          type: FrameType.ping,
          dst: broadcastId,
          ttl: 3,
          msgId: 42,
          payload: Uint8List(0),
        ),
      );
      fake.flushMicrotasks();
      expect(got.whereType<BleRecv>().single.rssi, -91);
      expect(got.whereType<BleTxDone>().single.msgId, 42);
      expect(link.lastRssi, -91);
    });
  });

  group('auto-reconnect (fix 3)', () {
    test('board drops out: reconnecting, back by itself after 1 s', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.drop();
        fake.flushMicrotasks();
        expect(link.state, LinkState.reconnecting);
        expect(link.board?.name, 'LoRaChat-1A2B');
        expect(link.boardNotFound, isFalse);
        fake.elapse(const Duration(milliseconds: 1400)); // 1 s wait + 0.3 s
        expect(link.state, LinkState.connected);
        expect(link.reconnectFailures, 0);
        // Re-asks the board for its info on the new connection.
        expect(t.writes.whereType<BleGetInfo>(), hasLength(2));
      });
    });

    test('backoff 1, 2, 4, 8, 15, 30, 30 s; "board not found" after 4 '
        'failures; success resets', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.failConnect = true;
        t.drop();
        fake.flushMicrotasks();
        final before = t.connects;
        // Each try fails 0.3 s after it starts; the next wait starts then.
        const waits = [1, 2, 4, 8, 15, 30, 30];
        for (var i = 0; i < waits.length; i++) {
          fake.elapse(Duration(milliseconds: waits[i] * 1000 - 200));
          expect(t.connects, before + i, reason: 'not yet (try ${i + 1})');
          fake.elapse(const Duration(milliseconds: 500));
          expect(t.connects, before + i + 1, reason: 'try ${i + 1}');
          expect(link.state, LinkState.reconnecting);
          expect(link.reconnectFailures, i + 1);
          expect(link.boardNotFound, i + 1 >= 4);
        }
        t.failConnect = false;
        fake.elapse(const Duration(seconds: 31));
        expect(link.state, LinkState.connected);
        expect(link.reconnectFailures, 0);
        expect(link.boardNotFound, isFalse);
      });
    });

    test('app resumed: tries at once instead of waiting', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.failConnect = true;
        t.drop();
        fake.elapse(const Duration(seconds: 20)); // a few failures: 15 s wait
        expect(link.nextRetryIn, isNotNull);
        final before = t.connects;
        t.failConnect = false;
        link.onAppResumed();
        expect(t.connects, before + 1);
        fake.elapse(const Duration(milliseconds: 400));
        expect(link.state, LinkState.connected);
      });
    });

    test('Bluetooth off: lost, no tries; back on: reconnects at once', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.drop();
        fake.flushMicrotasks();
        t.statusCtrl.add(BleRadioStatus.off);
        fake.flushMicrotasks();
        expect(link.state, LinkState.lost);
        expect(link.problem, BleProblem.bluetoothOff);
        final before = t.connects;
        fake.elapse(const Duration(minutes: 2));
        expect(t.connects, before, reason: 'no tries while Bluetooth is off');
        t.statusCtrl.add(BleRadioStatus.ready);
        fake.flushMicrotasks();
        expect(t.connects, before + 1);
        fake.elapse(const Duration(milliseconds: 400));
        expect(link.state, LinkState.connected);
        expect(link.problem, isNull);
      });
    });

    test('Bluetooth off while connected: lost; on: back', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.statusCtrl.add(BleRadioStatus.off);
        fake.flushMicrotasks();
        expect(link.state, LinkState.lost);
        t.statusCtrl.add(BleRadioStatus.ready);
        fake.elapse(const Duration(milliseconds: 400));
        expect(link.state, LinkState.connected);
      });
    });

    test('Disconnect stops reconnecting for good', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.failConnect = true;
        t.drop();
        fake.elapse(const Duration(seconds: 5));
        link.disconnect();
        final before = t.connects;
        fake.elapse(const Duration(minutes: 5));
        expect(t.connects, before);
        expect(link.state, LinkState.idle);
        t.statusCtrl.add(BleRadioStatus.ready);
        link.onAppResumed();
        fake.flushMicrotasks();
        expect(t.connects, before);
      });
    });

    test('a connect that never answers times out and is retried', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.drop();
        fake.flushMicrotasks();
        // The next connect hangs: no "connected", no "disconnected".
        t.hang = true;
        fake.elapse(const Duration(seconds: 1));
        expect(link.state, LinkState.reconnecting);
        fake.elapse(const Duration(seconds: 17)); // 12 s + 5 s watchdog
        expect(link.reconnectFailures, 1);
        t.hang = false;
        fake.elapse(const Duration(seconds: 3));
        expect(link.state, LinkState.connected);
      });
    });

    test('resume(): reconnects to a board from the last session', () {
      fakeAsync((fake) {
        fresh();
        link.resume(
          const DiscoveredBoard(id: 'aa', name: 'LoRaChat-1A2B', rssi: 0),
        );
        expect(link.state, LinkState.reconnecting);
        fake.elapse(const Duration(milliseconds: 400));
        expect(link.state, LinkState.connected);
        expect(link.board?.name, 'LoRaChat-1A2B');
      });
    });

    test('a stuck write times out instead of hanging', () {
      fakeAsync((fake) {
        fresh();
        scanAndConnect(fake);
        t.stuckWrites = true;
        var done = false;
        link.send(const BleGetStatus()).then((_) => done = true);
        fake.elapse(const Duration(seconds: 4));
        expect(done, isFalse);
        fake.elapse(const Duration(seconds: 2));
        expect(done, isTrue);
      });
    });
  });

  group('waiting for the board (iPhone, DECISIONS #116)', () {
    void waiting() {
      t = FakeTransport();
      link = BleNodeLink(transport: t, waitForBoard: true);
    }

    test('one open request, however long it takes', () {
      fakeAsync((fake) {
        waiting();
        scanAndConnect(fake);
        expect(link.state, LinkState.connected);
        expect(t.lastTimeout, isNotNull, reason: 'the first one can fail');
        t.hang = true; // out of range
        final before = t.connects;
        t.drop();
        fake.elapse(const Duration(seconds: 30));
        expect(t.connects, before + 1);
        expect(t.lastTimeout, isNull);
        expect(link.state, LinkState.reconnecting);
        expect(link.boardNotFound, isFalse);
        fake.elapse(const Duration(hours: 3));
        expect(t.connects, before + 1, reason: 'still the same one');
        expect(link.boardNotFound, isTrue);
        link.onAppResumed(); // must not close it
        expect(t.connects, before + 1);

        t.conn!.add(BleConnState.connected); // back in range
        fake.elapse(const Duration(seconds: 1));
        expect(link.state, LinkState.connected);
        expect(link.identified, isTrue);
        expect(link.boardNotFound, isFalse);
      });
    });

    test('a request that fails is made again', () {
      fakeAsync((fake) {
        waiting();
        scanAndConnect(fake);
        t.failConnect = true;
        t.drop();
        fake.elapse(const Duration(seconds: 10));
        expect(link.reconnectFailures, greaterThan(1));
        t.failConnect = false;
        fake.elapse(const Duration(seconds: 31));
        expect(link.state, LinkState.connected);
      });
    });

    test('Disconnect closes it', () {
      fakeAsync((fake) {
        waiting();
        scanAndConnect(fake);
        t.hang = true;
        t.drop();
        fake.elapse(const Duration(seconds: 5));
        link.disconnect();
        fake.flushMicrotasks();
        expect(t.conn!.isClosed, isTrue);
        final n = t.connects;
        fake.elapse(const Duration(minutes: 5));
        expect(t.connects, n);
        expect(link.state, LinkState.idle);
      });
    });
  });

  test('submit says whether the board got it', () {
    fakeAsync((fake) {
      fresh();
      scanAndConnect(fake);
      final got = <bool>[];
      link.submit(const BleGetStatus()).then(got.add);
      fake.flushMicrotasks();
      t.stuckWrites = true;
      link.submit(const BleGetStatus()).then(got.add);
      fake.elapse(const Duration(seconds: 6));
      link.disconnect();
      link.submit(const BleGetStatus()).then(got.add);
      fake.flushMicrotasks();
      expect(got, [true, false, false]);
    });
  });

  test('a board that never says who it is: starts over', () {
    fakeAsync((fake) {
      fresh();
      t.noInfo = true;
      scanAndConnect(fake);
      expect(link.state, LinkState.connected);
      fake.elapse(const Duration(seconds: 15));
      expect(t.writes.whereType<BleGetInfo>(), hasLength(2));
      // New to us, so it waits: the phone may be asking to pair.
      fake.elapse(const Duration(seconds: 45));
      expect(t.connects, 1);
      t.noInfo = false;
      fake.elapse(const Duration(seconds: 20));
      expect(link.state, LinkState.connected);
      expect(link.nodeInfo, isNotNull);
      expect(t.connects, 2);
      // One that did answer before is given up on sooner.
      t.noInfo = true;
      t.conn!.add(BleConnState.disconnected);
      fake.elapse(const Duration(seconds: 30));
      expect(t.connects, 4);
    });
  });

  test('a board that only takes other phones: says so, and keeps trying', () {
    fakeAsync((fake) {
      fresh();
      t.noInfo = true;
      scanAndConnect(fake);
      expect(link.state, LinkState.connected);
      t.conn!.add(BleConnState.disconnected);
      fake.elapse(const Duration(seconds: 2));
      expect(link.problem, isNull, reason: 'once can be a bad signal');
      t.conn!.add(BleConnState.disconnected);
      fake.flushMicrotasks();
      expect(link.problem, BleProblem.notPaired);
      expect(link.state, LinkState.reconnecting);
      t.noInfo = false; // the button was held, and the phone paired
      fake.elapse(const Duration(seconds: 5));
      expect(link.nodeInfo, isNotNull);
      expect(link.problem, isNull);
    });
  });

  test('stopping while a scan is being prepared cancels it', () {
    fakeAsync((fake) {
      fresh();
      t.slowStatus = Completer();
      link.startScan();
      fake.flushMicrotasks();
      link.stopScan();
      t.slowStatus!.complete(BleRadioStatus.ready);
      fake.flushMicrotasks();
      expect(link.state, LinkState.idle);
    });
  });

  test('connection fails: back to idle with a reason', () {
    fakeAsync((fake) {
      fresh();
      t.failConnect = true;
      scanAndConnect(fake);
      expect(link.state, LinkState.idle);
      expect(link.problem, BleProblem.connectFailed);
    });
  });

  test('user disconnect is idle, not lost, and closes the connection', () {
    fakeAsync((fake) {
      fresh();
      scanAndConnect(fake);
      link.disconnect();
      fake.flushMicrotasks();
      expect(link.state, LinkState.idle);
      expect(link.board, isNull);
      expect(t.conn!.isClosed, isTrue);
      t.toPhone(const BleGetInfo()); // late notification: ignored safely
      fake.flushMicrotasks();
    });
  });

  test('writes are ignored while not connected', () async {
    await link.send(const BleGetPeers());
    expect(t.writes, isEmpty);
  });

  group('SwitchableNodeLink', () {
    test('routes to the active board and switches cleanly', () async {
      final world = await DemoWorld.create(random: Random(1));
      fakeAsync((fake) {
        fresh();
        final demo = FakeNodeLink(world: world, random: Random(2));
        final sw = SwitchableNodeLink(real: link, demo: demo);
        final got = <BleMessage>[];
        sw.messages.listen(got.add);
        expect(sw.isDemo, isFalse);
        expect(demoLinkOf(sw), isNull);
        expect(bleLinkOf(sw), same(link));

        // Real board.
        sw.startScan();
        fake.flushMicrotasks();
        t.scanCtrl.add(const BleDevice('aa', 'LoRaChat-1A2B', -60));
        fake.flushMicrotasks();
        sw.connect(sw.discovered.single);
        fake.elapse(const Duration(seconds: 1));
        expect(sw.state, LinkState.connected);
        expect(got.whereType<BleNodeInfo>(), hasLength(1));

        // Switch to demo: the real one disconnects, demo is idle.
        sw.setUseDemo(true);
        fake.flushMicrotasks();
        expect(link.state, LinkState.idle);
        expect(sw.isDemo, isTrue);
        expect(sw.state, LinkState.idle);
        expect(demoLinkOf(sw), same(demo));
        sw.startScan();
        fake.elapse(const Duration(seconds: 3));
        sw.connect(sw.discovered.first);
        fake.elapse(const Duration(seconds: 2));
        expect(sw.state, LinkState.connected);
        expect(sw.nodeInfo?.fwVersion, FakeNodeLink.fwVersion);
        sw.disconnect();
        fake.flushMicrotasks();
        sw.dispose();
      });
    });

    test('web preview: demo only, the switch does nothing', () async {
      final world = await DemoWorld.create(random: Random(1));
      final sw = SwitchableNodeLink(
        real: link,
        demo: FakeNodeLink(world: world),
        demoOnly: true,
      );
      await sw.setUseDemo(false);
      expect(sw.isDemo, isTrue);
      sw.dispose();
    });
  });

  test('UUIDs match the firmware and the spec', () {
    final fw = File('../firmware/lorachat_fw/ble_phone.h').readAsStringSync();
    final spec = File('../protocol/PROTOCOL.md').readAsStringSync();
    for (final u in [BleUuids.service, BleUuids.rx, BleUuids.tx]) {
      expect(fw, contains('"$u"'));
      expect(spec, contains('`$u`'));
    }
  });

  test('demo boards answer a broadcast PING', () async {
    final world = await DemoWorld.create(random: Random(1));
    fakeAsync((fake) {
      fresh();
      final demo = FakeNodeLink(world: world, random: Random(2));
      final pongs = <Frame>[];
      demo.messages.listen((m) {
        if (m is BleRecv) {
          final f = Frame.decode(m.frame);
          if (f.type == FrameType.ping) pongs.add(f);
        }
      });
      demo.startScan();
      fake.elapse(const Duration(seconds: 3));
      demo.connect(demo.discovered.first);
      fake.elapse(const Duration(seconds: 2));
      demo.send(
        BleSend(
          type: FrameType.ping,
          dst: broadcastId,
          ttl: 3,
          msgId: 77,
          payload: Uint8List(0),
        ),
      );
      fake.elapse(const Duration(seconds: 4));
      expect(pongs, hasLength(world.inRangePeers.length));
      for (final f in pongs) {
        expect(PingPayload.decode(f.payload).replyTo, 77);
        expect(f.dst, 0x1A2B);
      }
      demo.disconnect();
      fake.flushMicrotasks();
    });
  });

  test('BoardMemory: saves the board you connect to, resumes it on the next '
      'start, forgets it on Disconnect', () {
    fakeAsync((fake) {
      fresh();
      final repo = MemoryChatRepository();
      BoardMemory(link: link, repo: repo).start(const {});
      scanAndConnect(fake);
      late Map<String, String> saved;
      repo.load().then((d) => saved = d.settings);
      fake.flushMicrotasks();
      expect(saved[BoardMemory.idKey], 'aa');
      expect(saved[BoardMemory.nameKey], 'LoRaChat-1A2B');

      // Next app start: a new link reconnects by itself.
      final t2 = FakeTransport();
      final link2 = BleNodeLink(transport: t2);
      BoardMemory(link: link2, repo: repo, savedId: 'aa').start(saved);
      expect(link2.state, LinkState.reconnecting);
      fake.elapse(const Duration(milliseconds: 400));
      expect(link2.state, LinkState.connected);
      expect(link2.board?.name, 'LoRaChat-1A2B');

      link2.disconnect();
      repo.load().then((d) => saved = d.settings);
      fake.flushMicrotasks();
      expect(saved[BoardMemory.idKey], '');
    });
  });
}
