import 'dart:async';

import 'package:flutter/foundation.dart';

import '../protocol/ble_message.dart';

/// Connection state between the phone and its LoRa board.
/// `reconnecting`: the board dropped (or the app restarted) and the link keeps
/// trying on its own, with backoff (fix 3, DECISIONS #77). `lost`: dropped and
/// not retrying (Bluetooth is off, or the demo board's "lose signal").
enum LinkState { idle, scanning, connecting, connected, reconnecting, lost }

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

/// Something heard, and whether it came from a phone nearby or from the board.
typedef LinkMessage = ({BleMessage message, bool viaPhones});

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
  int? _lastRssi;
  DateTime? _lastHeardAt;

  LinkState get state => _state;
  List<DiscoveredBoard> get discovered => _discovered;

  /// The board we're connected to (or were, when [state] is [LinkState.lost]).
  DiscoveredBoard? get board => _board;
  BleNodeInfo? get nodeInfo => _info;

  /// The name somebody gave the board ('' if none), or null until it says so.
  /// Firmware before 0.7 never does.
  String? get nodeName => _nodeName;
  String? _nodeName;

  /// The board said who it is on this connection; [nodeInfo] may still be
  /// from an earlier one.
  bool get identified => _identified;
  bool _identified = false;

  @protected
  void forgetIdentity() => _identified = false;

  /// LoRa RSSI (dBm) of the last packet the board heard, and when.
  int? get lastRssi => _lastRssi;
  DateTime? get lastHeardAt => _lastHeardAt;

  /// Battery in millivolts, or null when the board can't measure it.
  int? get batteryMv =>
      (_info == null || _info!.batteryMv == 0) ? null : _info!.batteryMv;

  /// True for the in-app demo board.
  bool get isDemo;

  /// True when this reaches other phones directly, with no board
  /// (Bluetooth mode, PROTOCOL.md §7).
  bool get isPhones => false;

  /// Why nothing can be sent while this isn't connected.
  String get notReadyText => 'Connect a board to send';

  /// The link to phones nearby or to a board, or null if there is none.
  /// Both can be there at once: a phone with a working board listens on
  /// Bluetooth too.
  NodeLink? on({required bool phones}) => isPhones == phones ? this : null;

  /// Over LoRa to people who have no board, through somebody else's phone and
  /// board (PROTOCOL.md §7.7), or null.
  NodeLink? get toGuests => null;

  /// This phone's board carries messages for phones nearby right now.
  bool get helpsNearby => false;

  /// [msgId], about to be sent, is only for phones nearby: nobody should send
  /// it on over LoRa.
  void stayNearby(int msgId) {}

  /// Whose phones are linked directly right now (user ids).
  Set<int> get near => const {};
  int get nearby => near.length;

  /// Whether [userId] can be reached phone to phone, also through others.
  bool reaches(int userId) => near.contains(userId);

  /// The same, without anybody's board in between.
  bool reachesByPhones(int userId) => near.contains(userId);

  /// Whose phones took [msgId], sent a moment ago. A board can't say.
  Set<int> tookIt(int msgId) => const {};

  /// Those of them that keep a DM for later (PROTOCOL.md §7.7).
  Set<int> carriersOf(int msgId) => const {};

  /// An SOS, or its "I'm safe", has to reach phones nearby too, whatever mode
  /// the app is in.
  void needPhones(bool needed) {}

  /// The board dropped and the link is trying to get it back, or has it back
  /// but doesn't hear who it is.
  bool get boardGone => false;

  /// Reconnect attempts that failed in a row (0 while connected).
  int get reconnectFailures => 0;

  /// Reconnecting, and the board hasn't answered for a while ("board not
  /// found": out of range or switched off).
  bool get boardNotFound => false;

  /// The app came back to the foreground: retry a dropped board now.
  void onAppResumed() {}

  /// Decoded messages from the board (RECV, TX_DONE, PEER, NODE_INFO).
  Stream<BleMessage> get messages => _messages.stream;

  /// Everything heard, on every network at once.
  Stream<LinkMessage> get heard =>
      messages.map((m) => (message: m, viaPhones: isPhones));

  Future<void> startScan();
  Future<void> stopScan();
  Future<void> connect(DiscoveredBoard board);
  Future<void> disconnect();

  /// Writes one encoded BLE message to the board.
  @protected
  Future<void> writeBytes(Uint8List bytes);

  Future<void> send(BleMessage message) => writeBytes(message.encode());

  /// Like [send], but says whether the board really got it (false: the
  /// Bluetooth write failed or timed out). For messages the user waits for.
  Future<bool> submit(BleMessage message) async {
    await send(message);
    return true;
  }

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
      case final BleNodeInfo info:
        _info = info;
        _identified = true;
        notifyListeners();
      case BleNodeName(:final name):
        _nodeName = name;
        final b = _board;
        final id = _info?.nodeId;
        if (b != null && (name.isNotEmpty || id != null)) {
          _board = DiscoveredBoard(
            id: b.id,
            name: name.isNotEmpty
                ? name
                : 'LoRaChat-${id!.toRadixString(16).toUpperCase().padLeft(4, '0')}',
            rssi: b.rssi,
          );
        }
        notifyListeners();
      case final BleRecv recv:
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
    if (b?.id != _board?.id) _nodeName = null;
    _board = b;
    if (b == null) {
      _info = null;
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
