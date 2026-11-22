import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../protocol/ble_message.dart';
import 'ble_uuids.dart';
import 'node_link.dart';

/// The real phone <-> board link over Bluetooth LE (PLAN.md §6, PROTOCOL.md §4).
///
/// Library: `flutter_reactive_ble` (DECISIONS #55). The plugin is only touched
/// once the user starts a scan, so creating this object never prompts or throws.
class BleNodeLink extends NodeLink {
  BleNodeLink({FlutterReactiveBle? ble, super.now}) : _bleOverride = ble;

  static final Uuid serviceUuid = Uuid.parse(BleUuids.service);
  static final Uuid rxUuid = Uuid.parse(BleUuids.rx);
  static final Uuid txUuid = Uuid.parse(BleUuids.tx);

  /// Android runtime permissions, handled in MainActivity.kt.
  static const _permissions = MethodChannel('lorachat/ble_permissions');

  static const scanTimeout = Duration(seconds: 20);
  static const connectTimeout = Duration(seconds: 12);

  /// How long to wait for Bluetooth to report its state (iOS asks the user
  /// for permission the first time, which can take a while).
  static const readyTimeout = Duration(seconds: 30);

  /// Time for the TX notification subscription to take effect on the board.
  static const notifySettle = Duration(milliseconds: 500);

  final FlutterReactiveBle? _bleOverride;
  FlutterReactiveBle? _bleInstance;
  FlutterReactiveBle get _ble =>
      _bleInstance ??= _bleOverride ?? FlutterReactiveBle();

  StreamSubscription<DiscoveredDevice>? _scanSub;
  StreamSubscription<ConnectionStateUpdate>? _connSub;
  StreamSubscription<List<int>>? _notifySub;
  Timer? _scanTimer;
  QualifiedCharacteristic? _rx;
  final Map<String, DiscoveredBoard> _found = {};
  bool _userDisconnect = false;

  /// Bumped by every scan/connect/disconnect, so late events from an older
  /// attempt are ignored.
  int _attempt = 0;

  @override
  bool get isDemo => false;

  // ---------------------------------------------------------------- scanning

  @override
  Future<void> startScan() async {
    if (state != LinkState.idle && state != LinkState.lost) return;
    final attempt = ++_attempt;
    setNotice(null);
    _found.clear();
    setDiscovered(const []);
    setState(LinkState.scanning);

    final sdk = await _askPermissions();
    if (attempt != _attempt) return;
    if (sdk == null) {
      _endScan(
        notice:
            'LoRaChat needs Bluetooth access to find your board. Allow '
            '"Nearby devices" (or "Location" on older phones) for LoRaChat in '
            'Android Settings → Apps, then try again.',
      );
      return;
    }
    final problem = await _bluetoothProblem();
    if (attempt != _attempt) return;
    if (problem != null) {
      _endScan(notice: problem);
      return;
    }

    _scanSub = _ble
        .scanForDevices(
          withServices: [serviceUuid],
          scanMode: ScanMode.lowLatency,
          // Android 12+ scans without location (neverForLocation in the manifest).
          requireLocationServicesEnabled: sdk > 0 && sdk < 31,
        )
        .listen(
          _onFound,
          onError: (Object e) {
            debugPrint('BleNodeLink: scan error: $e');
            if (attempt != _attempt) return;
            _endScan(
              notice:
                  'The Bluetooth scan failed. Turn Bluetooth off and on, then '
                  'try again.',
            );
          },
        );
    _scanTimer = Timer(scanTimeout, () {
      if (attempt != _attempt) return;
      if (_found.isEmpty) {
        _endScan(
          notice:
              'No board found. Check it is switched on, running LoRaChat '
              'firmware 0.4 or newer, and close to this phone.',
        );
      } else {
        // Keep the list on screen but stop using the radio.
        unawaited(_cancelScan());
      }
    });
  }

  void _onFound(DiscoveredDevice d) {
    final name = d.name.isEmpty ? '${BleUuids.namePrefix}?' : d.name;
    _found[d.id] = DiscoveredBoard(id: d.id, name: name, rssi: d.rssi);
    final boards = _found.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    setDiscovered(boards);
  }

  @override
  Future<void> stopScan() async {
    _attempt++;
    await _cancelScan();
    if (state == LinkState.scanning) setState(LinkState.idle);
  }

  void _endScan({String? notice}) {
    unawaited(_cancelScan());
    if (state != LinkState.scanning) return;
    setNotice(notice);
    setState(LinkState.idle);
  }

  Future<void> _cancelScan() async {
    _scanTimer?.cancel();
    _scanTimer = null;
    final sub = _scanSub;
    _scanSub = null;
    await sub?.cancel();
  }

  /// Android: asks for the Bluetooth runtime permissions. Returns the Android
  /// SDK level (0 on iOS, where the system asks on first use), or null if the
  /// user refused.
  Future<int?> _askPermissions() async {
    if (!Platform.isAndroid) return 0;
    try {
      final r = await _permissions.invokeMapMethod<String, Object?>('request');
      if (r?['granted'] != true) return null;
      return (r?['sdk'] as int?) ?? 31;
    } on PlatformException catch (e) {
      debugPrint('BleNodeLink: permission request failed: $e');
      return 31;
    } on MissingPluginException {
      return 31;
    }
  }

  /// Null when Bluetooth is ready, otherwise what the user should do.
  Future<String?> _bluetoothProblem() async {
    BleStatus status;
    try {
      status = await _ble.statusStream
          .firstWhere((s) => s != BleStatus.unknown)
          .timeout(readyTimeout, onTimeout: () => BleStatus.unknown);
    } catch (e) {
      debugPrint('BleNodeLink: no Bluetooth status: $e');
      status = BleStatus.unknown;
    }
    return switch (status) {
      BleStatus.ready => null,
      BleStatus.poweredOff => 'Bluetooth is off. Turn it on, then try again.',
      BleStatus.unauthorized =>
        Platform.isIOS
            ? 'Allow Bluetooth for LoRaChat in iPhone Settings → LoRaChat, '
                  'then try again.'
            : 'Allow "Nearby devices" for LoRaChat in Android Settings → Apps, '
                  'then try again.',
      BleStatus.locationServicesDisabled =>
        'Turn on Location: this Android version needs it to scan for '
            'Bluetooth boards. Then try again.',
      BleStatus.unsupported => "This phone doesn't support Bluetooth LE.",
      BleStatus.unknown => "Bluetooth isn't ready yet. Try again in a moment.",
    };
  }

  // -------------------------------------------------------------- connection

  @override
  Future<void> connect(DiscoveredBoard board) async {
    final attempt = ++_attempt;
    await _cancelScan();
    await _teardown();
    if (attempt != _attempt) return;
    _userDisconnect = false;
    setNotice(null);
    setBoard(board);
    setState(LinkState.connecting);
    _connSub = _ble
        .connectToDevice(
          id: board.id,
          servicesWithCharacteristicsToDiscover: {
            serviceUuid: [rxUuid, txUuid],
          },
          connectionTimeout: connectTimeout,
        )
        .listen(
          (u) {
            if (attempt != _attempt) return;
            switch (u.connectionState) {
              case DeviceConnectionState.connected:
                unawaited(_onConnected(board.id, attempt));
              case DeviceConnectionState.disconnected:
                _onDisconnected(attempt);
              case DeviceConnectionState.connecting:
              case DeviceConnectionState.disconnecting:
                break;
            }
          },
          onError: (Object e) {
            debugPrint('BleNodeLink: connection error: $e');
            if (attempt != _attempt) return;
            _onDisconnected(attempt);
          },
        );
  }

  Future<void> _onConnected(String deviceId, int attempt) async {
    try {
      if (Platform.isAndroid) {
        // iOS negotiates the MTU by itself; Android must ask (PLAN.md §6).
        final mtu = await _ble.requestMtu(deviceId: deviceId, mtu: BleUuids.mtu);
        if (mtu < BleUuids.mtu) debugPrint('BleNodeLink: MTU only $mtu');
      }
      final tx = QualifiedCharacteristic(
        serviceId: serviceUuid,
        characteristicId: txUuid,
        deviceId: deviceId,
      );
      final rx = QualifiedCharacteristic(
        serviceId: serviceUuid,
        characteristicId: rxUuid,
        deviceId: deviceId,
      );
      await _notifySub?.cancel();
      _notifySub = _ble
          .subscribeToCharacteristic(tx)
          .listen(
            (data) => onBytesFromNode(Uint8List.fromList(data)),
            onError: (Object e) => debugPrint('BleNodeLink: notify error: $e'),
          );
      // The plugin turns notifications on in the background after listen().
      // Wait a moment so the board's first answers after "connected" aren't lost.
      await Future<void>.delayed(notifySettle);
      if (attempt != _attempt) return;
      _rx = rx;
      setState(LinkState.connected);
      await send(const BleGetInfo());
    } catch (e) {
      debugPrint('BleNodeLink: setting up the board failed: $e');
      if (attempt != _attempt) return;
      await disconnect();
      setNotice(
        "Connected, but the board didn't answer like a LoRaChat board. "
        'Flash LoRaChat firmware 0.4 or newer, then try again.',
      );
    }
  }

  void _onDisconnected(int attempt) {
    final wasConnecting = state == LinkState.connecting;
    unawaited(_teardown());
    if (_userDisconnect || attempt != _attempt) return;
    if (wasConnecting) {
      setNotice("Couldn't connect. Move closer to the board and try again.");
    }
    setState(LinkState.lost);
  }

  /// Ends notifications and the connection (cancelling the connection stream
  /// is how flutter_reactive_ble disconnects).
  Future<void> _teardown() async {
    _rx = null;
    final notify = _notifySub;
    final conn = _connSub;
    _notifySub = null;
    _connSub = null;
    await notify?.cancel();
    await conn?.cancel();
  }

  @override
  Future<void> disconnect() async {
    _userDisconnect = true;
    _attempt++;
    await _cancelScan();
    await _teardown();
    setBoard(null);
    setState(LinkState.idle);
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final rx = _rx;
    if (rx == null || state != LinkState.connected) return;
    try {
      await _ble.writeCharacteristicWithoutResponse(rx, value: bytes);
    } catch (e) {
      debugPrint('BleNodeLink: write failed: $e');
    }
  }

  @override
  void dispose() {
    _attempt++;
    _scanTimer?.cancel();
    unawaited(_scanSub?.cancel());
    unawaited(_notifySub?.cancel());
    unawaited(_connSub?.cancel());
    super.dispose();
  }
}
