import 'dart:async';
import 'dart:math';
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

  /// The board lets go every time before it answers: it only takes phones it
  /// is paired with (PROTOCOL.md §4.0).
  notPaired,
}

/// The real phone <-> board link over Bluetooth LE (Phase 4, PROTOCOL.md §4).
///
/// Auto-reconnect (fix 3, DECISIONS #77): once you've connected to a board,
/// the link keeps coming back to it until you tap Disconnect. After a drop it
/// retries after [reconnectDelays] (1, 2, 4, 8, 15, then every 30 s), at once
/// when the app comes back to the foreground or Bluetooth is turned back on,
/// and says "board not found" after [notFoundAfter] failed tries in a row.
/// Every Bluetooth call has a timeout, so a stuck call can't freeze the link.
///
/// With [waitForBoard] (iPhone, DECISIONS #116) a try to come back has no
/// timeout. iOS stops an app's timers in the background, but it keeps one open
/// request itself and wakes the app when the board is in range again.
class BleNodeLink extends NodeLink {
  BleNodeLink({
    required this.transport,
    super.now,
    this.scanTimeout = const Duration(seconds: 20),
    this.connectTimeout = const Duration(seconds: 12),
    this.callTimeout = const Duration(seconds: 5),
    this.reconnectDelays = defaultReconnectDelays,
    this.notFoundAfter = 4,
    this.pairTimeout = const Duration(seconds: 60),
    this.waitForBoard = false,
    this.notFoundAfterWaiting = const Duration(minutes: 1),
  });

  /// Bluetooth on/off is watched once there's a board to come back to.
  void _watchStatus() {
    if (_statusSub != null) return;
    try {
      _statusSub = transport.statusChanges().listen(
        _onRadioStatus,
        onError: (Object _) {}, // no status: retries still run on timers
      );
    } catch (_) {
      // Bluetooth plugin unavailable: same.
    }
  }

  final BleTransport transport;
  final Duration scanTimeout;
  final Duration connectTimeout;

  /// Longest wait for an MTU request or a write.
  final Duration callTimeout;
  final List<Duration> reconnectDelays;
  final int notFoundAfter;
  final bool waitForBoard;

  /// The same for one open request.
  final Duration notFoundAfterWaiting;

  /// Longest wait for the first answer of a board new to us: the phone may
  /// be asking its owner to pair.
  final Duration pairTimeout;

  static const defaultReconnectDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  /// PROTOCOL.md §4: every message fits one write/notification at MTU 247.
  static const wantedMtu = 247;

  BleProblem? _problem;
  BleProblem? get problem => _problem;

  /// Negotiated MTU of the current connection (23 = BLE default).
  int mtu = 23;

  StreamSubscription<BleDevice>? _scanSub;
  StreamSubscription<BleConnState>? _connSub;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BleRadioStatus>? _statusSub;
  Timer? _scanTimer;
  Timer? _connectWatchdog;
  Timer? _retryTimer;
  final Map<String, DiscoveredBoard> _found = {};
  int _scanRun = 0; // the same for a scan that's still being prepared
  int _attempt = 0; // ignores callbacks from an older connection attempt

  /// The board to keep coming back to (null after Disconnect).
  DiscoveredBoard? _wanted;
  int _failures = 0;

  /// Runs while a request without a timeout is open.
  Timer? _waitTimer;
  bool _waitedLong = false;

  /// This board has answered since [connect] or [resume].
  bool _answered = false;

  /// Connections in a row that ended before the board answered.
  int _refusals = 0;

  @override
  bool get isDemo => false;

  @override
  int get reconnectFailures => _failures;

  @override
  bool get boardNotFound =>
      state == LinkState.reconnecting &&
      (_failures >= notFoundAfter || _waitedLong);

  @override
  bool get boardGone =>
      state == LinkState.reconnecting ||
      (state == LinkState.connected && !identified);

  /// When the next automatic try starts (null when none is scheduled).
  Duration? nextRetryIn;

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
    final scan = ++_scanRun;
    final p = await transport.ensurePermissions();
    if (scan != _scanRun) return; // stopped or switched away meanwhile
    if (p != BlePermission.granted) {
      _setProblem(
        p == BlePermission.blocked
            ? BleProblem.permissionBlocked
            : BleProblem.permissionDenied,
      );
      return;
    }
    final s = await transport.readyStatus();
    if (scan != _scanRun) return;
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
    // Scanning for another board: stop chasing the old one.
    _stopReconnecting();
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
    _scanRun++;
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

  /// Connects to [b] and keeps coming back to it after drops.
  @override
  Future<void> connect(DiscoveredBoard b) async {
    _cancelScan();
    _watchStatus();
    _wanted = b;
    _failures = 0;
    _answered = false;
    _refusals = 0;
    _setProblem(null);
    setBoard(b);
    setDiscovered(const []);
    _try(b, reconnecting: false);
  }

  /// Starts coming back to a board from an earlier session (app start).
  void resume(DiscoveredBoard b) {
    if (_wanted != null || state != LinkState.idle) return;
    _watchStatus();
    _wanted = b;
    _failures = 0;
    _answered = false;
    _refusals = 0;
    setBoard(b);
    _try(b, reconnecting: true);
  }

  void _try(DiscoveredBoard b, {required bool reconnecting}) {
    _retryTimer?.cancel();
    _retryTimer = null;
    nextRetryIn = null;
    _teardown();
    final attempt = ++_attempt;
    setState(reconnecting ? LinkState.reconnecting : LinkState.connecting);
    final wait = reconnecting && waitForBoard;
    if (wait) {
      _waitTimer = Timer(notFoundAfterWaiting, () {
        _waitedLong = true;
        notifyListeners();
      });
    } else {
      // Belt and braces: a connect that never reports back counts as failed.
      _connectWatchdog = Timer(
        connectTimeout + callTimeout,
        () => _onDropped(attempt),
      );
    }
    final timeout = wait ? null : connectTimeout;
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
    _connectWatchdog?.cancel();
    _endWait();
    try {
      mtu = await transport.requestMtu(id, wantedMtu).timeout(callTimeout);
    } catch (_) {
      mtu = 23; // iOS picks the MTU itself; keep going
    }
    if (attempt != _attempt) return;
    _notifySub = transport.subscribe(id).listen((bytes) {
      onBytesFromNode(Uint8List.fromList(bytes));
      if (!identified || (_answered && _refusals == 0)) return;
      _answered = true;
      _refusals = 0;
      if (_problem == BleProblem.notPaired) _setProblem(null);
    }, onError: (Object _) => _onDropped(attempt));
    _failures = 0;
    if (_problem != BleProblem.notPaired) _setProblem(null);
    setState(LinkState.connected);
    // Nothing can be sent without the board's node id: ask twice, then start
    // the connection over instead of sitting there connected and useless.
    _connectWatchdog = Timer(callTimeout * 2, () {
      if (attempt != _attempt || identified) return;
      send(const BleGetInfo());
      _connectWatchdog = Timer(_answered ? callTimeout * 2 : pairTimeout, () {
        if (attempt == _attempt && !identified) _onDropped(attempt);
      });
    });
    await send(const BleGetInfo()); // ChatService asks for the peer list
  }

  void _onDropped(int attempt) {
    if (attempt != _attempt) return;
    final was = state;
    final refused = was == LinkState.connected && !identified;
    _attempt++;
    _teardown();
    final wanted = _wanted;
    if (wanted == null) return; // the user disconnected
    if (refused && ++_refusals >= 2) {
      // Keeps trying, slower: holding the button on the board is enough.
      _setProblem(BleProblem.notPaired);
    }
    if (was == LinkState.connecting) {
      // The first connect the user asked for: say so, don't retry blindly.
      _wanted = null;
      _setProblem(BleProblem.connectFailed);
      setState(LinkState.idle);
      return;
    }
    if (was == LinkState.reconnecting) _failures++;
    _scheduleRetry(wanted);
  }

  void _scheduleRetry(DiscoveredBoard b) {
    final i = max(
      _failures,
      _refusals - 1,
    ).clamp(0, reconnectDelays.length - 1);
    final wait = reconnectDelays[i];
    nextRetryIn = wait;
    setState(LinkState.reconnecting);
    notifyListeners();
    _retryTimer?.cancel();
    _retryTimer = Timer(wait, () => _try(b, reconnecting: true));
  }

  /// Try now (Board tab "Try now", app resumed, Bluetooth back on).
  void retryNow() {
    final b = _wanted;
    if (b == null) return;
    if (state != LinkState.reconnecting && state != LinkState.lost) return;
    if (state == LinkState.reconnecting && _retryTimer == null) {
      return; // an attempt is running
    }
    _try(b, reconnecting: true);
  }

  @override
  void onAppResumed() => retryNow();

  void _onRadioStatus(BleRadioStatus s) {
    final b = _wanted;
    if (b == null) return;
    if (s == BleRadioStatus.off) {
      // Nothing to retry until Bluetooth is back.
      _retryTimer?.cancel();
      _retryTimer = null;
      nextRetryIn = null;
      _connectWatchdog?.cancel();
      _attempt++;
      _teardown();
      _setProblem(BleProblem.bluetoothOff);
      setState(LinkState.lost);
    } else if (s == BleRadioStatus.ready && state == LinkState.lost) {
      _failures = 0;
      _setProblem(null);
      _try(b, reconnecting: true);
    }
  }

  void _stopReconnecting() {
    _wanted = null;
    _failures = 0;
    _retryTimer?.cancel();
    _retryTimer = null;
    nextRetryIn = null;
    _attempt++;
    _teardown();
  }

  void _endWait() {
    _waitTimer?.cancel();
    _waitTimer = null;
    _waitedLong = false;
  }

  void _teardown() {
    forgetIdentity();
    _endWait();
    _connectWatchdog?.cancel();
    _connectWatchdog = null;
    unawaited(_notifySub?.cancel());
    _notifySub = null;
    unawaited(_connSub?.cancel()); // this is what disconnects
    _connSub = null;
  }

  /// Disconnects and forgets the board: no more automatic reconnects.
  @override
  Future<void> disconnect() async {
    _cancelScan();
    _stopReconnecting();
    setBoard(null);
    setState(LinkState.idle);
  }

  @override
  Future<void> writeBytes(Uint8List bytes) => _write(bytes);

  @override
  Future<bool> submit(BleMessage message) => _write(message.encode());

  /// False if the board didn't get it. The link watcher notices a real
  /// disconnect by itself.
  Future<bool> _write(Uint8List bytes) async {
    final b = board;
    if (state != LinkState.connected || b == null) return false;
    try {
      await transport.write(b.id, bytes).timeout(callTimeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _attempt++;
    _scanRun++;
    _scanTimer?.cancel();
    _waitTimer?.cancel();
    _retryTimer?.cancel();
    _connectWatchdog?.cancel();
    _scanSub?.cancel();
    _notifySub?.cancel();
    _connSub?.cancel();
    _statusSub?.cancel();
    super.dispose();
  }
}
