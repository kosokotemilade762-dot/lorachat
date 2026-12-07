import 'dart:async';

import 'package:flutter/foundation.dart';

import '../protocol/ble_message.dart';

/// Connection state between the phone and its LoRa board.
enum LinkState { idle, scanning, connecting, connected, lost }

class DiscoveredBoard {
  const DiscoveredBoard({
    required this.id,
    required this.name,
    required this.rssi,
  });
  final String id; // BLE device id
  final String name; // "LoRaChat-1A2B"
  final int rssi; // BLE RSSI while scanning (not LoRa)
}

/// Phone <-> board link. The real BLE implementation (Phase 4) and the demo
/// [FakeNodeLink] both extend this, so the UI and chat logic never know which
/// one they talk to. Everything crosses this boundary as encoded BLE message bytes
/// (protocol/PROTOCOL.md §4).
abstract class NodeLink extends ChangeNotifier {
  NodeLink({DateTime Function()? now}) : now = now ?? DateTime.now;

  final DateTime Function() now;
  final _messages = StreamController<BleMessage>.broadcast();

  LinkState _state = LinkState.idle;
  List<DiscoveredBoard> _discovered = const [];
  DiscoveredBoard? _board;
  BleNodeInfo? _info;
  BleNodeName? _name;
  BleNodeSecurity? _security;
  int? _lastRssi;
  DateTime? _lastHeardAt;

  LinkState get state => _state;
  List<DiscoveredBoard> get discovered => _discovered;

  /// The board we're connected to (or were, when [state] is [LinkState.lost]).
  DiscoveredBoard? get board => _board;
  BleNodeInfo? get nodeInfo => _info;

  /// The board's name and owner (PROTOCOL.md §4.4), or null until the board
  /// has said (older firmware never does).
  BleNodeName? get nodeName => _name;

  /// Connects to [b] and, where the platform allows, keeps waiting until it's
  /// in range instead of timing out (iOS: even in the background,
  /// DECISIONS #74). Elsewhere the same as [connect].
  Future<void> connectWhenInRange(DiscoveredBoard b) => connect(b);

  /// True while [connectWhenInRange] is waiting for the board to show up.
  bool get waitingForBoard => false;

  /// Passkey lock state and stored frames (PROTOCOL.md §4.5–4.6), or null
  /// until the board has said (firmware older than 0.5.0 never does).
  BleNodeSecurity? get nodeSecurity => _security;

  /// What to call the board: its name, or the name it advertises.
  String get boardLabel {
    final n = nodeName?.name ?? '';
    return n.isNotEmpty ? n : (board?.name ?? 'Board');
  }

  /// LoRa RSSI (dBm) of the last packet the board heard, and when.
  int? get lastRssi => _lastRssi;
  DateTime? get lastHeardAt => _lastHeardAt;

  /// Battery in millivolts, or null when the board can't measure it.
  int? get batteryMv =>
      (_info == null || _info!.batteryMv == 0) ? null : _info!.batteryMv;

  /// True for the in-app demo board.
  bool get isDemo;

  /// Decoded messages from the board (RECV, TX_DONE, PEER, NODE_INFO).
  Stream<BleMessage> get messages => _messages.stream;

  Future<void> startScan();
  Future<void> stopScan();
  Future<void> connect(DiscoveredBoard board);
  Future<void> disconnect();

  /// Writes one encoded BLE message to the board.
  @protected
  Future<void> writeBytes(Uint8List bytes);

  Future<void> send(BleMessage message) => writeBytes(message.encode());

  /// Subclasses call this with each notification received from the board.
  @protected
  void onBytesFromNode(Uint8List bytes) {
    final BleMessage msg;
    try {
      msg = BleMessage.decode(bytes);
    } on BleFormatException {
      return; // malformed or unknown kind: ignore (PROTOCOL.md §4)
    }
    switch (msg) {
      case BleNodeInfo info:
        _info = info;
        notifyListeners();
      case BleNodeName name:
        _name = name;
        notifyListeners();
      case BleNodeSecurity sec:
        _security = sec;
        notifyListeners();
      case BleRecv recv:
        _lastRssi = recv.rssi;
        _lastHeardAt = now();
        notifyListeners();
      default:
        break;
    }
    _messages.add(msg);
  }

  @protected
  void setState(LinkState s) {
    if (s == _state) return;
    _state = s;
    notifyListeners();
  }

  @protected
  void setDiscovered(List<DiscoveredBoard> boards) {
    _discovered = List.unmodifiable(boards);
    notifyListeners();
  }

  @protected
  void setBoard(DiscoveredBoard? b) {
    _board = b;
    if (b == null) {
      _info = null;
      _name = null;
      _security = null;
      _lastRssi = null;
      _lastHeardAt = null;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _messages.close();
    super.dispose();
  }
}
