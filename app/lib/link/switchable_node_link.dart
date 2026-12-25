import 'dart:async';

import '../demo/fake_node_link.dart';
import '../protocol/ble_message.dart';
import 'ble_node_link.dart';
import 'node_link.dart';
import 'phone_mesh_link.dart';

/// The app's one link: the real board ([real]), the demo board ([demo]) or
/// other phones ([phones], Bluetooth mode), switchable from the Board tab
/// without restarting (DECISIONS #63, #104). Everything goes to whichever is
/// active.
class SwitchableNodeLink extends NodeLink {
  SwitchableNodeLink({
    required this.real,
    required this.demo,
    this.phones,
    bool useDemo = false,
    this.demoOnly = false,
  }) : _useDemo = useDemo || demoOnly,
       super(now: demo.now) {
    real.addListener(_onRealChanged);
    demo.addListener(_relay);
    phones?.addListener(_relay);
    _subs = [
      real.messages.listen((m) {
        if (active == real) {
          _out.add(m);
        } else if (_usePhones && real.state == LinkState.connected) {
          _early.add(m);
          if (_early.length > _maxEarly) _early.removeAt(0);
        }
      }),
      demo.messages.listen((m) {
        if (_useDemo) _out.add(m);
      }),
      ?phones?.messages.listen((m) {
        if (_usePhones) _out.add(m);
      }),
    ];
  }

  final BleNodeLink real;
  final FakeNodeLink demo;

  /// Null where Bluetooth mode isn't offered.
  final PhoneMeshLink? phones;

  /// True where there's no Bluetooth (the web preview).
  final bool demoOnly;

  bool _useDemo;
  bool _usePhones = false;

  /// Between two links: nothing is connected for a moment, so the chat code
  /// starts over (announce, peers) on the new one.
  bool _between = false;

  /// What the board said before it took over from Bluetooth mode. It hands
  /// over its inbox right away and only once (PROTOCOL.md §4.2).
  final List<BleMessage> _early = [];
  static const _maxEarly = 64;
  late final List<StreamSubscription<BleMessage>> _subs;
  final _out = StreamController<BleMessage>.broadcast();

  bool get usingDemo => _useDemo;
  bool get usingPhones => _usePhones;
  NodeLink get active => _useDemo ? demo : (_usePhones ? phones! : real);

  void _swap(void Function() change) {
    _between = true;
    notifyListeners();
    change();
    _between = false;
    notifyListeners();
    if (active == real) _early.forEach(_out.add);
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
    await (v ? p.startScan() : p.disconnect());
  }

  void _onRealChanged() {
    if (_usePhones &&
        real.state == LinkState.connected &&
        real.nodeInfo != null) {
      setUsePhones(false);
    } else {
      notifyListeners();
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
  }

  void _relay() => notifyListeners();

  @override
  bool get isDemo => _useDemo;
  @override
  bool get isPhones => _usePhones;
  @override
  String get notReadyText => active.notReadyText;
  @override
  int addressOf({required int userId, required int boardId}) =>
      active.addressOf(userId: userId, boardId: boardId);
  @override
  LinkState get state => _between ? LinkState.idle : active.state;
  @override
  List<DiscoveredBoard> get discovered => active.discovered;
  @override
  DiscoveredBoard? get board => active.board;
  @override
  BleNodeInfo? get nodeInfo => active.nodeInfo;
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
  void onAppResumed() => active.onAppResumed();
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
  Future<bool> submit(BleMessage message) => active.submit(message);
  @override
  Future<void> writeBytes(bytes) => active.send(BleMessage.decode(bytes));

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    real.removeListener(_onRealChanged);
    demo.removeListener(_relay);
    phones?.removeListener(_relay);
    real.dispose();
    demo.dispose();
    phones?.dispose();
    _out.close();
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
