import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/ble_node_link.dart';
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
  bool failConnect = false;
  int mtuAsked = 0;
  int openedSettings = 0;

  @override
  Future<BlePermission> ensurePermissions() async => permission;
  @override
  Future<BleRadioStatus> readyStatus() async => status;
  @override
  Stream<BleDevice> scan() => scanCtrl.stream;
  Duration? lastTimeout;
  bool waitForever = false;

  @override
  Stream<BleConnState> connect(String id, {Duration? timeout}) {
    lastTimeout = timeout;
    conn = StreamController<BleConnState>(
      onListen: () {
        conn!.add(BleConnState.connecting);
        Timer(const Duration(milliseconds: 300), () {
          if (conn!.isClosed || waitForever) return;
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
    final m = BleMessage.decode(Uint8List.fromList(data));
    writes.add(m);
    switch (m) {
      case BleGetInfo():
        toPhone(
          const BleNodeInfo(
            nodeId: 0x1A2B,
            protoVer: 1,
            defaultTtl: 3,
            queueDepth: 0,
            batteryMv: 0,
            fwVersion: '0.4.0',
          ),
        );
      case BleSend s:
        toPhone(BleTxDone(msgId: s.msgId, status: TxStatus.sent));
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

  test('board drops out: lost, and Reconnect works', () {
    fakeAsync((fake) {
      fresh();
      scanAndConnect(fake);
      t.drop();
      fake.flushMicrotasks();
      expect(link.state, LinkState.lost);
      expect(link.board?.name, 'LoRaChat-1A2B');
      link.connect(link.board!);
      fake.elapse(const Duration(seconds: 1));
      expect(link.state, LinkState.connected);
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

  test('connectWhenInRange: no timeout; connects whenever the board shows up', () {
    fakeAsync((fake) {
      fresh();
      t.waitForever = true; // the board is out of range for now
      const board = DiscoveredBoard(id: 'aa', name: "Temi's board", rssi: 0);
      link.connectWhenInRange(board);
      fake.elapse(const Duration(minutes: 10));
      expect(t.lastTimeout, isNull);
      expect(link.state, LinkState.connecting);
      expect(link.waitingForBoard, isTrue);

      t.conn!.add(BleConnState.connected); // back in range
      fake.elapse(const Duration(seconds: 1));
      expect(link.state, LinkState.connected);
      expect(link.waitingForBoard, isFalse);

      // The normal connect still has a timeout.
      link.disconnect();
      fake.flushMicrotasks();
      t.waitForever = false;
      link.connect(board);
      fake.elapse(const Duration(seconds: 1));
      expect(t.lastTimeout, isNotNull);
      link.disconnect();
      fake.flushMicrotasks();
    });
  });
}
