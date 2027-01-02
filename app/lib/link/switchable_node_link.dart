import 'dart:async';
import 'dart:math';

import '../demo/fake_node_link.dart';
import '../protocol/ble_message.dart';
import 'ble_node_link.dart';
import 'helped.dart';
import 'mesh_bridge.dart';
import 'node_link.dart';
import 'phone_mesh_link.dart';

/// The app's one link: the real board ([real]), the demo board ([demo]) or
/// other phones ([phones], Bluetooth mode), switchable from the Board tab
/// without restarting (DECISIONS #63, #104).
///
/// Next to the real board, [phones] also runs by itself so that people whose
/// board is dead can reach this phone (DECISIONS #105). [on] hands out either
/// one; everything else is about the one in use.
class SwitchableNodeLink extends NodeLink {
  SwitchableNodeLink({
    required this.real,
    required this.demo,
    this.phones,
    bool useDemo = false,
    this.demoOnly = false,
    Random? random,
  }) : _useDemo = useDemo || demoOnly,
       super(now: demo.now) {
    real.addListener(_onRealChanged);
    demo.addListener(notifyListeners);
    phones?.addListener(notifyListeners);
    final p = phones;
    bridge = p == null
        ? null
        : MeshBridge(
            board: real,
            phones: p,
            userId: p.userId,
            now: now,
            random: random,
          );
    p?.needsLora = () => !_boardWorks;
    _subs = [
      real.messages.listen((m) {
        if (!_useDemo) bridge?.onBoardMessage(m);
        if (active == real) {
          _hear(m);
        } else if (_usePhones && real.state == LinkState.connected) {
          _early.add((m, now()));
          if (_early.length > _maxEarly) _early.removeAt(0);
        }
      }),
      demo.messages.listen((m) {
        if (_useDemo) _hear(m);
      }),
      ?phones?.messages.listen((m) {
        if (!_useDemo) _hear(m, viaPhones: true);
      }),
    ];
  }

  final BleNodeLink real;
  final FakeNodeLink demo;

  /// Null where Bluetooth mode isn't offered.
  final PhoneMeshLink? phones;

  /// Between [real] and [phones] (DECISIONS #118).
  late final MeshBridge? bridge;

  bool get _boardWorks =>
      real.state == LinkState.connected && real.identified;

  /// True where there's no Bluetooth (the web preview).
  final bool demoOnly;

  bool _useDemo;
  bool _usePhones = false;

  /// [phones] was told to run.
  bool _phonesOn = false;

  /// Between two links: nothing is connected for a moment, so the chat code
  /// starts over (announce, peers) on the new one.
  bool _between = false;

  /// What the board said before it took over from Bluetooth mode. It hands
  /// over its inbox right away and only once (PROTOCOL.md §4.2).
  final List<(BleMessage, DateTime)> _early = [];
  static const _maxEarly = 64;
  late final List<StreamSubscription<BleMessage>> _subs;
  final _heard = StreamController<LinkMessage>.broadcast();

  void _hear(BleMessage m, {bool viaPhones = false}) =>
      _heard.add((message: m, viaPhones: viaPhones));

  /// [e] waited here since it came in, so what it holds is older now.
  void _hearLate((BleMessage, DateTime) e) {
    final (m, at) = e;
    final held = max(0, now().difference(at).inSeconds);
    int age(int s) => min(s + held, 0xFFFF);
    _hear(switch (m) {
      BleStored(:final rssi, :final ageS, :final frame) => BleStored(
        rssi: rssi,
        ageS: age(ageS),
        frame: frame,
      ),
      BlePeer(:final rssi, :final ageS, :final frame) => BlePeer(
        rssi: rssi,
        ageS: age(ageS),
        frame: frame,
      ),
      _ => m,
    });
  }

  bool get usingDemo => _useDemo;
  bool get usingPhones => _usePhones;
  NodeLink get active => _useDemo ? demo : (_usePhones ? phones! : real);

  void _swap(void Function() change) {
    _between = true;
    notifyListeners();
    change();
    _between = false;
    notifyListeners();
    if (active == real) _early.forEach(_hearLate);
    _early.clear();
  }

  /// Bluetooth mode on or off. The board link keeps trying meanwhile, and
  /// takes over again as soon as the board is back and has said who it is
  /// (nothing can be sent through it before that).
  Future<void> setUsePhones(bool v) async {
    final p = phones;
    if (p == null || _useDemo || v == _usePhones) return;
    if (v) await real.stopScan();
    _swap(() => _usePhones = v);
    await _runPhones(retry: v);
  }

  bool _needed = false;

  @override
  void needPhones(bool needed) {
    if (needed == _needed) return;
    _needed = needed;
    unawaited(_runPhones(retry: needed));
  }

  /// Whether [phones] should run: in Bluetooth mode, during an SOS, and as
  /// long as you have a board, working or not. Null while that isn't clear
  /// (looking for one).
  bool? get _wantPhones {
    if (_useDemo) return false;
    if (_usePhones || _needed) return true;
    return switch (real.state) {
      LinkState.connected || LinkState.reconnecting || LinkState.lost => true,
      LinkState.idle => false,
      LinkState.scanning || LinkState.connecting => null,
    };
  }

  /// With [retry], also when an earlier start failed.
  Future<void> _runPhones({bool retry = false}) async {
    final p = phones;
    final want = _wantPhones;
    if (p == null || want == null) return;
    if (want == _phonesOn && !(want && retry && p.state == LinkState.lost)) {
      return;
    }
    _phonesOn = want;
    await (want ? p.startScan() : p.disconnect());
  }

  void _onRealChanged() {
    if (_usePhones &&
        real.state == LinkState.connected &&
        real.identified) {
      setUsePhones(false);
    } else {
      notifyListeners();
      unawaited(_runPhones());
    }
  }

  /// Switches boards; the current one is disconnected first.
  Future<void> setUseDemo(bool v) async {
    if (demoOnly || v == _useDemo) return;
    await setUsePhones(false);
    await active.stopScan();
    await active.disconnect();
    _useDemo = v;
    notifyListeners();
    await _runPhones();
  }

  @override
  bool get isDemo => _useDemo;
  @override
  bool get isPhones => _usePhones;
  @override
  String get notReadyText => active.notReadyText;
  @override
  NodeLink? on({required bool phones}) => phones
      ? (_useDemo ? null : this.phones)
      : (_usePhones || _between ? null : active);
  @override
  NodeLink? get toGuests =>
      _useDemo || _usePhones || _between ? null : bridge?.toGuests;
  @override
  bool get helpsNearby {
    final b = bridge;
    return toGuests != null && _boardWorks && b!.enabled && b.guests > 0;
  }

  @override
  Set<int> carriersOf(int msgId) => active.carriersOf(msgId);
  @override
  Set<int> get near => active.near;
  @override
  bool reaches(int userId) => active.reaches(userId);
  @override
  Set<int> tookIt(int msgId) => active.tookIt(msgId);
  @override
  bool get boardGone => active.boardGone;
  @override
  LinkState get state => _between ? LinkState.idle : active.state;
  @override
  List<DiscoveredBoard> get discovered => active.discovered;
  @override
  DiscoveredBoard? get board => active.board;
  @override
  BleNodeInfo? get nodeInfo => active.nodeInfo;
  @override
  String? get nodeName => active.nodeName;
  @override
  bool get identified => active.identified;
  @override
  int? get lastRssi => active.lastRssi;
  @override
  DateTime? get lastHeardAt => active.lastHeardAt;
  @override
  int? get batteryMv => active.batteryMv;
  @override
  int get reconnectFailures => active.reconnectFailures;
  @override
  bool get boardNotFound => active.boardNotFound;
  @override
  void onAppResumed() {
    if (_useDemo) return;
    real.onAppResumed();
    // Not after a "no" to the permission: that would ask again every time.
    switch (phones?.problem) {
      case BleProblem.permissionDenied || BleProblem.permissionBlocked:
        break;
      default:
        unawaited(_runPhones(retry: true));
    }
  }

  @override
  Stream<LinkMessage> get heard => _heard.stream;
  @override
  Stream<BleMessage> get messages =>
      heard.where((h) => h.viaPhones == isPhones).map((h) => h.message);

  @override
  Future<void> startScan() => active.startScan();
  @override
  Future<void> stopScan() => active.stopScan();
  @override
  Future<void> connect(DiscoveredBoard b) => active.connect(b);
  @override
  Future<void> disconnect() => active.disconnect();
  @override
  Future<void> send(BleMessage message) => active.send(message);
  @override
  Future<bool> submit(BleMessage message) => active.submit(message);
  @override
  Future<void> writeBytes(bytes) async {
    final BleMessage m;
    try {
      m = BleMessage.decode(bytes);
    } on BleFormatException {
      return; // not a message: nothing to send
    }
    await active.send(m);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    bridge?.dispose();
    real.removeListener(_onRealChanged);
    demo.removeListener(notifyListeners);
    phones?.removeListener(notifyListeners);
    real.dispose();
    demo.dispose();
    phones?.dispose();
    _heard.close();
    super.dispose();
  }
}

/// The demo board behind [link], if it's the one in use (demo controls).
FakeNodeLink? demoLinkOf(NodeLink link) => switch (link) {
  final FakeNodeLink f => f,
  final SwitchableNodeLink s when s.usingDemo => s.demo,
  _ => null,
};

/// The real Bluetooth link behind [link], if it's the one in use.
BleNodeLink? bleLinkOf(NodeLink link) => switch (link) {
  final BleNodeLink b => b,
  final SwitchableNodeLink s when !s.usingDemo && !s.usingPhones => s.real,
  _ => null,
};

/// Bluetooth mode behind [link], if it's on.
PhoneMeshLink? phoneLinkOf(NodeLink link) => switch (link) {
  final PhoneMeshLink p => p,
  final SwitchableNodeLink s when s.usingPhones => s.phones,
  _ => null,
};

/// What this phone did for others today. Null in demo mode.
Helped? helpedOf(NodeLink link) => switch (link) {
  final SwitchableNodeLink s when !s.usingDemo => s.bridge?.helped,
  _ => null,
};
