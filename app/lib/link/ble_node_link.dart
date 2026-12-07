import 'dart:async';
import 'dart:typed_data';

import '../protocol/ble_message.dart';
import 'ble_transport.dart';
import 'node_link.dart';

/// What stopped the last scan or connection, for the Board screen.
enum BleProblem {
  permissionDenied,
  permissionBlocked,
  bluetoothOff,
  locationOff,
  unsupported,
  notReady,
  scanFailed,
  connectFailed,

  /// A scan ran its full time without finding a board.
  noneFound,
}

/// The real phone <-> board link over Bluetooth LE (Phase 4, PROTOCOL.md §4).
class BleNodeLink extends NodeLink {
  BleNodeLink({
    required this.transport,
    super.now,
    this.scanTimeout = const Duration(seconds: 20),
    this.connectTimeout = const Duration(seconds: 12),
  });

  final BleTransport transport;
  final Duration scanTimeout;
  final Duration connectTimeout;

  /// PROTOCOL.md §4: every message fits one write/notification at MTU 247.
  static const wantedMtu = 247;

  BleProblem? _problem;
  BleProblem? get problem => _problem;

  /// Negotiated MTU of the current connection (23 = BLE default).
  int mtu = 23;

  StreamSubscription<BleDevice>? _scanSub;
  StreamSubscription<BleConnState>? _connSub;
  StreamSubscription<List<int>>? _notifySub;
  Timer? _scanTimer;
  final Map<String, DiscoveredBoard> _found = {};
  bool _userDisconnect = false;
  int _attempt = 0; // ignores callbacks from an older connection attempt

  @override
  bool get isDemo => false;

  void _setProblem(BleProblem? p) {
    _problem = p;
    notifyListeners();
  }

  /// Opens the phone's settings (permission blocked, Bluetooth off).
  Future<void> openSettings() => transport.openSettings();

  @override
  Future<void> startScan() async {
    if (state == LinkState.connected ||
        state == LinkState.connecting ||
        state == LinkState.scanning) {
      return;
    }
    _setProblem(null);
    final p = await transport.ensurePermissions();
    if (p != BlePermission.granted) {
      _setProblem(
        p == BlePermission.blocked
            ? BleProblem.permissionBlocked
            : BleProblem.permissionDenied,
      );
      return;
    }
    final s = await transport.readyStatus();
    if (s != BleRadioStatus.ready) {
      _setProblem(switch (s) {
        BleRadioStatus.off => BleProblem.bluetoothOff,
        BleRadioStatus.locationOff => BleProblem.locationOff,
        BleRadioStatus.unauthorized => BleProblem.permissionBlocked,
        BleRadioStatus.unsupported => BleProblem.unsupported,
        _ => BleProblem.notReady,
      });
      return;
    }
    _found.clear();
    setDiscovered(const []);
    setState(LinkState.scanning);
    _scanSub = transport.scan().listen(
      (d) {
        _found[d.id] = DiscoveredBoard(
          id: d.id,
          name: d.name.isEmpty ? 'LoRaChat board' : d.name,
          rssi: d.rssi,
        );
        setDiscovered(
          _found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi)),
        );
      },
      onError: (Object _) {
        _setProblem(BleProblem.scanFailed);
        stopScan();
      },
    );
    _scanTimer = Timer(scanTimeout, () {
      if (_found.isEmpty) _setProblem(BleProblem.noneFound);
      stopScan();
    });
  }

  // Cancels are fire-and-forget: nothing here needs to wait for the
  // platform to confirm, and waiting could stall the link's state.
  void _cancelScan() {
    _scanTimer?.cancel();
    _scanTimer = null;
    unawaited(_scanSub?.cancel());
    _scanSub = null;
  }

  @override
  Future<void> stopScan() async {
    _cancelScan();
    if (state == LinkState.scanning) setState(LinkState.idle);
  }

  bool _waiting = false;
  @override
  bool get waitingForBoard => _waiting;

  @override
  Future<void> connect(DiscoveredBoard b) => _connect(b, connectTimeout);

  /// No timeout: CoreBluetooth keeps the request open and connects as soon as
  /// the board advertises, waking the app if it's in the background
  /// (DECISIONS #74).
  @override
  Future<void> connectWhenInRange(DiscoveredBoard b) => _connect(b, null);

  Future<void> _connect(DiscoveredBoard b, Duration? timeout) async {
    _cancelScan();
    _teardown();
    _userDisconnect = false;
    _setProblem(null);
    final attempt = ++_attempt;
    setBoard(b);
    setDiscovered(const []);
    setState(LinkState.connecting);
    _waiting = timeout == null;
    _connSub = transport.connect(b.id, timeout: timeout).listen((s) {
      if (attempt != _attempt) return;
      if (s == BleConnState.connected) {
        _onConnected(b.id, attempt);
      } else if (s == BleConnState.disconnected) {
        _onDropped(attempt);
      }
    }, onError: (Object _) => _onDropped(attempt));
  }

  Future<void> _onConnected(String id, int attempt) async {
    if (state == LinkState.connected) return;
    _waiting = false;
    try {
      mtu = await transport.requestMtu(id, wantedMtu);
    } catch (_) {
      mtu = 23; // iOS picks the MTU itself; keep going
    }
    if (attempt != _attempt) return;
    _notifySub = transport
        .subscribe(id)
        .listen(
          (bytes) => onBytesFromNode(Uint8List.fromList(bytes)),
          onError: (Object _) => _onDropped(attempt),
        );
    setState(LinkState.connected);
    await send(const BleGetInfo()); // ChatService asks for the peer list
  }

  void _onDropped(int attempt) {
    if (attempt != _attempt || _userDisconnect) return;
    final was = state;
    _attempt++;
    _teardown();
    if (was == LinkState.connected) {
      setState(LinkState.lost); // board kept: "Reconnect" uses it
    } else {
      _setProblem(BleProblem.connectFailed);
      setState(LinkState.idle);
    }
  }

  void _teardown() {
    _waiting = false;
    unawaited(_notifySub?.cancel());
    _notifySub = null;
    unawaited(_connSub?.cancel()); // this is what disconnects
    _connSub = null;
  }

  @override
  Future<void> disconnect() async {
    _userDisconnect = true;
    _attempt++;
    _cancelScan();
    _teardown();
    setBoard(null);
    setState(LinkState.idle);
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final b = board;
    if (state != LinkState.connected || b == null) return;
    try {
      await transport.write(b.id, bytes);
    } catch (_) {
      // A failed write shows up as a missing TX_DONE; the link watcher
      // notices a real disconnect.
    }
  }

  @override
  void dispose() {
    _attempt++;
    _scanTimer?.cancel();
    _scanSub?.cancel();
    _notifySub?.cancel();
    _connSub?.cancel();
    super.dispose();
  }
}
