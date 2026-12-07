import 'dart:async';

import '../demo/fake_node_link.dart';
import '../protocol/ble_message.dart';
import 'ble_node_link.dart';
import 'node_link.dart';

/// The app's one link: the real board ([real]) or the demo board ([demo]),
/// switchable from the Board tab without restarting (DECISIONS #63).
/// Everything goes to whichever is active.
class SwitchableNodeLink extends NodeLink {
  SwitchableNodeLink({
    required this.real,
    required this.demo,
    bool useDemo = false,
    this.demoOnly = false,
  }) : _useDemo = useDemo || demoOnly,
       super(now: demo.now) {
    real.addListener(_relay);
    demo.addListener(_relay);
    _subs = [
      real.messages.listen((m) {
        if (!_useDemo) _out.add(m);
      }),
      demo.messages.listen((m) {
        if (_useDemo) _out.add(m);
      }),
    ];
  }

  final BleNodeLink real;
  final FakeNodeLink demo;

  /// True where there's no Bluetooth (the web preview).
  final bool demoOnly;

  bool _useDemo;
  late final List<StreamSubscription<BleMessage>> _subs;
  final _out = StreamController<BleMessage>.broadcast();

  bool get usingDemo => _useDemo;
  NodeLink get active => _useDemo ? demo : real;

  /// Switches boards; the current one is disconnected first.
  Future<void> setUseDemo(bool v) async {
    if (demoOnly || v == _useDemo) return;
    await active.stopScan();
    await active.disconnect();
    _useDemo = v;
    notifyListeners();
  }

  void _relay() => notifyListeners();

  @override
  bool get isDemo => _useDemo;
  @override
  LinkState get state => active.state;
  @override
  List<DiscoveredBoard> get discovered => active.discovered;
  @override
  DiscoveredBoard? get board => active.board;
  @override
  BleNodeInfo? get nodeInfo => active.nodeInfo;
  @override
  BleNodeName? get nodeName => active.nodeName;
  @override
  BleNodeSecurity? get nodeSecurity => active.nodeSecurity;
  @override
  Future<void> connectWhenInRange(DiscoveredBoard b) =>
      active.connectWhenInRange(b);
  @override
  bool get waitingForBoard => active.waitingForBoard;
  @override
  int? get lastRssi => active.lastRssi;
  @override
  DateTime? get lastHeardAt => active.lastHeardAt;
  @override
  int? get batteryMv => active.batteryMv;
  @override
  Stream<BleMessage> get messages => _out.stream;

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
  Future<void> writeBytes(bytes) => active.send(BleMessage.decode(bytes));

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    real.removeListener(_relay);
    demo.removeListener(_relay);
    real.dispose();
    demo.dispose();
    _out.close();
    super.dispose();
  }
}

/// The demo board behind [link], if it's the one in use (demo controls).
FakeNodeLink? demoLinkOf(NodeLink link) => switch (link) {
  FakeNodeLink f => f,
  SwitchableNodeLink s when s.usingDemo => s.demo,
  _ => null,
};

/// The real Bluetooth link behind [link], if it's the one in use.
BleNodeLink? bleLinkOf(NodeLink link) => switch (link) {
  BleNodeLink b => b,
  SwitchableNodeLink s when !s.usingDemo => s.real,
  _ => null,
};
