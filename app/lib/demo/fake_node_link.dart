import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../link/node_link.dart';
import '../protocol/ble_message.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';
import 'demo_world.dart';

/// Timing of the simulated board. Tests pass shorter values.
class DemoTimings {
  const DemoTimings({
    this.firstBoard = const Duration(milliseconds: 1100),
    this.secondBoard = const Duration(milliseconds: 2100),
    this.scanTimeout = const Duration(seconds: 20),
    this.connect = const Duration(milliseconds: 900),
    this.txMin = const Duration(milliseconds: 350),
    this.txJitterMs = 450,
    this.chatterMin = const Duration(seconds: 18),
    this.chatterJitterMs = 17000,
    this.nodeInfoEvery = const Duration(seconds: 30),
    this.liveEvery = const Duration(seconds: 15),
    this.sosEvery = const Duration(seconds: 20),
  });
  final Duration firstBoard;
  final Duration secondBoard;
  final Duration scanTimeout;
  final Duration connect;
  final Duration txMin;
  final int txJitterMs;
  final Duration chatterMin;
  final int chatterJitterMs;
  final Duration nodeInfoEvery;

  /// Demo people's live-location updates and SOS repeats (faster than the
  /// real 2 min / 60 s so the demo shows movement).
  final Duration liveEvery;
  final Duration sosEvery;
}

/// An in-app stand-in for an ESP32-C3 + E220 board (demo mode, DECISIONS #9).
/// It speaks the real BLE message format and never reads payloads, like the real
/// board. The other people in the venue are simulated by [DemoWorld].
class FakeNodeLink extends NodeLink {
  FakeNodeLink({
    required this.world,
    this.timings = const DemoTimings(),
    Random? random,
    super.now,
    this.demoLocations = false,
  }) : _rng = random ?? Random() {
    world.now = now;
  }

  /// The demo people share locations on their own: Kofi pins one in #crew
  /// and Ada shares her live location with you while walking over.
  /// Off in tests so they control every message.
  final bool demoLocations;
  Timer? _sosTimer;

  final DemoWorld world;
  final DemoTimings timings;
  final Random _rng;

  static const demoBoards = [
    DiscoveredBoard(id: 'demo-1a2b', name: 'LoRaChat-1A2B', rssi: -52),
    DiscoveredBoard(id: 'demo-0c0d', name: 'LoRaChat-0C0D', rssi: -77),
  ];
  static const fwVersion = '0.1.0-demo';
  static const fullBatteryMv = 4050;
  static const lowBatteryMv = 3420;

  final List<Timer> _scanTimers = [];
  final List<Timer> _worldTimers = [];
  int _batteryMv = fullBatteryMv;
  int _defaultTtl = 3;
  int _loraRssi = -82;
  int _airRate = AirRate.kbps2_4;

  /// Like the firmware's STATUS (PROTOCOL.md §4): an E220 with nothing queued.
  void _sendStatus() {
    // E220 airtime of a 200-byte frame per rate (PROTOCOL.md §6.1).
    const airtime = [696, 363, 196, 113];
    _toPhone(
      BleStatus(
        queueDepth: 0,
        imgQueued: 0,
        radio: RadioKind.e220,
        airRate: _airRate,
        maxFrame: maxFrame,
        airtimeMs: airtime[_airRate],
        txPower: 22, // the E220 is fixed at 22 dBm
        txCount: _txCount,
        airS: _txAirMs ~/ 1000,
      ),
    );
  }

  String _name = '';

  int _txCount = 0;
  int _txAirMs = 0;

  @override
  bool get isDemo => true;

  int get _nodeId => int.parse(board!.id.split('-').last, radix: 16);

  @override
  Future<void> startScan() async {
    if (state == LinkState.connected || state == LinkState.connecting) return;
    _cancel(_scanTimers);
    setDiscovered(const []);
    setState(LinkState.scanning);
    _scanTimers
      ..add(
        Timer(
          timings.firstBoard,
          () => setDiscovered(demoBoards.sublist(0, 1)),
        ),
      )
      ..add(Timer(timings.secondBoard, () => setDiscovered(demoBoards)))
      ..add(
        Timer(timings.scanTimeout, () {
          if (state == LinkState.scanning) setState(LinkState.idle);
        }),
      );
  }

  @override
  Future<void> stopScan() async {
    _cancel(_scanTimers);
    if (state == LinkState.scanning) setState(LinkState.idle);
  }

  @override
  Future<void> connect(DiscoveredBoard b) async {
    _cancel(_scanTimers);
    _cancel(_worldTimers);
    setState(LinkState.connecting);
    _scanTimers.add(
      Timer(timings.connect, () {
        setBoard(b);
        setDiscovered(const []);
        setState(LinkState.connected);
        _sendInfo();
        _toPhone(BleNodeName(_name));
        _startWorld();
      }),
    );
  }

  @override
  Future<void> disconnect() async {
    _cancel(_scanTimers);
    _cancel(_worldTimers);
    setBoard(null);
    setState(LinkState.idle);
  }

  // ---- demo controls (Settings > Demo controls) ----

  /// Pretend the board walked out of BLE range.
  void simulateSignalLoss() {
    if (state != LinkState.connected) return;
    _cancel(_worldTimers);
    setState(LinkState.lost);
  }

  Future<void> reconnect() async {
    final b = board;
    if (b != null) await connect(b);
  }

  void simulateLowBattery() {
    _batteryMv = lowBatteryMv;
    if (state == LinkState.connected) _sendInfo();
  }

  /// Ada "reinstalls the app": she announces a new key with the same
  /// nickname and board, which should trigger the key-change warning.
  Future<void> simulateKeyChange() async {
    if (state != LinkState.connected) return;
    final ada = world.peers.firstWhere((p) => p.nickname == 'Ada');
    await ada.newKey();
    _hear(world.announceFrame(ada));
  }

  /// Ada sends you a DM after [delay], so you have time to lock the phone or
  /// switch screens and see the notification.
  Future<void> simulateDmLater({
    Duration delay = const Duration(seconds: 6),
  }) async {
    if (state != LinkState.connected) return;
    final ada = world.peers.firstWhere((p) => p.nickname == 'Ada');
    final f = await world.dmToPhone(ada, _nodeId, 'are you near the stage?');
    if (f == null) return;
    _worldTimers.add(Timer(delay, () => _hear(f)));
  }

  /// Ada sends you a thumbnail after [delay] (tap it to load it).
  Future<void> simulateImageLater({
    Duration delay = const Duration(seconds: 4),
  }) async {
    if (state != LinkState.connected) return;
    final ada = world.peers.firstWhere((p) => p.nickname == 'Ada');
    final f = await world.imageToPhone(ada, _nodeId);
    if (f == null) return;
    _worldTimers.add(Timer(delay, () => _hear(f)));
  }

  /// Mia sends an SOS to everyone, repeated until [simulateSosSafe].
  Future<void> simulateSos() async {
    if (state != LinkState.connected) return;
    final mia = world.peers.firstWhere((p) => p.nickname == 'Mia');
    Future<void> send() async => _hear(await world.sosFrame(mia, active: true));
    await send();
    _sosTimer?.cancel();
    _sosTimer = Timer.periodic(timings.sosEvery, (_) => send());
    _worldTimers.add(_sosTimer!);
    notifyListeners(); // the demo control's label changes
  }

  /// Mia is safe again: her SOS is cancelled.
  Future<void> simulateSosSafe() async {
    if (state != LinkState.connected) return;
    _sosTimer?.cancel();
    _sosTimer = null;
    notifyListeners();
    final mia = world.peers.firstWhere((p) => p.nickname == 'Mia');
    _hear(await world.sosFrame(mia, active: false));
  }

  int _crewSosId = 0;

  /// Kofi sends a private SOS to #crew, and is safe again 40 s later.
  Future<void> simulateCrewSos() async {
    if (state != LinkState.connected) return;
    final kofi = world.peers.firstWhere((p) => p.nickname == 'Kofi');
    final id = ++_crewSosId;
    _hear(await world.crewSosFrame(kofi, id, active: true));
    _worldTimers.add(
      Timer(const Duration(seconds: 40), () async {
        _hear(await world.crewSosFrame(kofi, id, active: false));
      }),
    );
  }

  bool get sosRunning => _sosTimer?.isActive ?? false;

  void _startLocations() {
    final kofi = world.peers.firstWhere((p) => p.nickname == 'Kofi');
    final ada = world.peers.firstWhere((p) => p.nickname == 'Ada');
    _worldTimers.add(
      Timer(const Duration(seconds: 6), () async {
        _hear(await world.pinFrame(kofi));
      }),
    );
    var step = 0;
    _worldTimers.add(
      Timer(const Duration(seconds: 10), () {
        Future<void> tick(Timer? t) async {
          final end = step >= DemoWorld.adaWalkSteps;
          final f = await world.liveFrame(ada, _nodeId, step, end: end);
          if (f != null) {
            _hear(f);
            step++;
          }
          if (end) t?.cancel();
        }

        tick(null);
        _worldTimers.add(Timer.periodic(timings.liveEvery, tick));
      }),
    );
  }

  /// Ada writes to you.
  Future<void> simulateIncoming() async {
    if (state != LinkState.connected) return;
    final ada = world.peers.firstWhere((p) => p.nickname == 'Ada');
    final f = await world.dmToPhone(ada, _nodeId, 'where are you standing?');
    if (f != null) _hear(f);
  }

  // ---- the "board" ----

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    if (state != LinkState.connected) return;
    final BleMessage msg;
    try {
      msg = BleMessage.decode(bytes);
    } on BleFormatException {
      return;
    }
    switch (msg) {
      case BleGetInfo():
        _sendInfo();
        _toPhone(BleNodeName(_name));
      case BleSetName(:final name):
        _name = name;
        _toPhone(BleNodeName(_name));
      case BleGetPeers():
        _sendPeers();
      case final BleSetTtl s:
        _defaultTtl = s.ttl;
        _sendInfo();
      case final BleSend s:
        _transmit(s);
      case BleGetStatus():
        _sendStatus();
      case final BleSetRadio r:
        if (r.airRate <= maxAirRateCode) _airRate = r.airRate;
        _sendStatus();
      case BleSetPower():
        _sendStatus(); // fixed-power E220: STATUS still says 22 dBm
      default:
        break; // node -> phone kinds are never written by the phone
    }
  }

  void _transmit(BleSend s) {
    _txCount++;
    _txAirMs +=
        ((13 + s.payload.length) * 8000 / [2400, 4800, 9600, 19200][_airRate])
            .round() +
        30;
    final frame = Frame(
      type: s.type,
      ttl: s.ttl,
      src: _nodeId,
      dst: s.dst,
      msgId: s.msgId,
      payload: s.payload,
    );
    final delay =
        timings.txMin +
        Duration(milliseconds: _rng.nextInt(timings.txJitterMs + 1));
    _worldTimers.add(
      Timer(delay, () async {
        if (state != LinkState.connected) return;
        _toPhone(BleTxDone(msgId: s.msgId, status: TxStatus.sent));
        if (s.type == FrameType.ping && s.payload.isEmpty) _pong(s);
        final reactions = await world.reactTo(frame);
        if (state != LinkState.connected) return; // disconnected while waiting
        for (final r in reactions) {
          _worldTimers.add(Timer(r.delay, () => _hear(r.frame)));
        }
      }),
    );
  }

  /// Like real nodes (PROTOCOL.md §3.5): every board in range answers a
  /// PING addressed to it or to broadcast. Demo boards are 1-2 hops away.
  void _pong(BleSend s) {
    var t = 300;
    for (final p in world.inRangePeers) {
      if (s.dst != broadcastId && s.dst != p.nodeId) continue;
      final reply = Frame(
        type: FrameType.ping,
        ttl: 2 - _rng.nextInt(2),
        src: p.nodeId,
        dst: _nodeId,
        msgId: world.randomMsgId(),
        payload: PingPayload(replyTo: s.msgId).encode(),
      );
      t += 250 + _rng.nextInt(500);
      _worldTimers.add(Timer(Duration(milliseconds: t), () => _hear(reply)));
    }
  }

  void _startWorld() {
    var t = 300;
    for (final p in world.inRangePeers) {
      final f = world.announceFrame(p);
      _worldTimers.add(Timer(Duration(milliseconds: t), () => _hear(f)));
      t += 350;
    }
    _scheduleChatter();
    if (demoLocations) _startLocations();
    _worldTimers.add(
      Timer.periodic(timings.nodeInfoEvery, (_) {
        _batteryMv = max(3300, _batteryMv - 3);
        _sendInfo();
      }),
    );
  }

  void _scheduleChatter() {
    final wait =
        timings.chatterMin +
        Duration(milliseconds: _rng.nextInt(timings.chatterJitterMs + 1));
    _worldTimers.add(
      Timer(wait, () async {
        if (state != LinkState.connected) return;
        final f = await world.chatterFrame();
        if (state != LinkState.connected) return; // disconnected while waiting
        _hear(f);
        _scheduleChatter();
      }),
    );
  }

  /// The board's radio received [f]: forward it to the phone with a LoRa RSSI.
  void _hear(Frame f) {
    if (state != LinkState.connected) return;
    if (f.dst != broadcastId && f.dst != _nodeId) {
      return; // not for us: the board only relays it
    }
    _loraRssi = (_loraRssi + _rng.nextInt(13) - 6).clamp(-118, -55);
    _toPhone(BleRecv(rssi: _loraRssi, frame: f.encode()));
  }

  void _sendPeers() {
    for (final p in world.peers) {
      _toPhone(
        BlePeer(
          rssi: p.inRange ? -70 - _rng.nextInt(30) : -121,
          ageS: p.inRange ? 5 + _rng.nextInt(60) : 900,
          frame: world.announceFrame(p).encode(),
        ),
      );
    }
  }

  void _sendInfo() => _toPhone(
    BleNodeInfo(
      nodeId: _nodeId,
      protoVer: protocolVersion,
      defaultTtl: _defaultTtl,
      queueDepth: 0,
      batteryMv: _batteryMv,
      fwVersion: fwVersion,
    ),
  );

  /// Everything to the phone goes through the real encoder/decoder.
  void _toPhone(BleMessage m) => onBytesFromNode(m.encode());

  static void _cancel(List<Timer> timers) {
    for (final t in timers) {
      t.cancel();
    }
    timers.clear();
  }

  @override
  void dispose() {
    _cancel(_scanTimers);
    _cancel(_worldTimers);
    super.dispose();
  }
}
