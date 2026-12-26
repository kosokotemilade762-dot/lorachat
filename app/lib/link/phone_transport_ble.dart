import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:universal_ble/universal_ble.dart' as ub;

import 'ble_transport.dart';
import 'phone_transport.dart';

PhoneTransport createPhoneTransport() => _BlePhones();

/// universal_ble (BSD-3; both roles on Android and iOS, DECISIONS #104).
class _BlePhones implements PhoneTransport {
  static const _connectTimeout = Duration(seconds: 12);
  static const _wantedMtu = 247;

  /// What fits when the connection's real size isn't known (default MTU 23).
  static const _smallestChunk = 20;

  final _events = StreamController<PhoneEvent>.broadcast();
  final List<StreamSubscription<Object?>> _subs = [];

  /// Per phone we connected to: its stream subscriptions and largest piece.
  final Map<String, List<StreamSubscription<Object?>>> _out = {};
  final Map<String, int> _chunk = {};

  static String _outId(String device) => 'out:$device';
  static String _inId(String device) => 'in:$device';
  static String _device(String linkId) =>
      linkId.substring(linkId.indexOf(':') + 1);

  @override
  Stream<PhoneEvent> get events => _events.stream;

  @override
  Future<BlePermission> ensureAdvertisePermission() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return BlePermission.granted;
    }
    final s = await Permission.bluetoothAdvertise.request();
    if (s.isPermanentlyDenied) return BlePermission.blocked;
    return s.isGranted ? BlePermission.granted : BlePermission.denied;
  }

  @override
  Future<void> start() async {
    await stop();
    _subs
      ..add(
        ub.UniversalBle.scanStream.listen(
          (d) => _events.add(PhoneFound(d.deviceId, d.rssi)),
        ),
      )
      ..add(
        ub.UniversalBlePeripheral.characteristicSubscriptionStream.listen((e) {
          if (e.characteristicId.toLowerCase() != PhoneUuids.tx) return;
          final id = _inId(e.deviceId);
          _events.add(
            e.isSubscribed
                ? PhoneOpened(id, e.deviceId, outgoing: false)
                : PhoneClosed(id),
          );
        }),
      )
      ..add(
        ub.UniversalBlePeripheral.connectionStateStream.listen((e) {
          if (!e.connected) _events.add(PhoneClosed(_inId(e.deviceId)));
        }),
      );
    ub.UniversalBlePeripheral.setWriteRequestHandlers((
      device,
      characteristic,
      _,
      value,
    ) {
      if (characteristic.toLowerCase() == PhoneUuids.rx && value != null) {
        _events.add(PhoneData(_inId(device), value));
      }
      return ub.PeripheralWriteRequestResult();
    });
    // Some Android phones can't advertise: they can still find others.
    if ((await ub.UniversalBlePeripheral.getCapabilities())
        .supportsPeripheralMode) {
      // Off, or Android would also hold on to the board's connection.
      await ub.UniversalBlePeripheral.setAutoConnect(false);
      await ub.UniversalBlePeripheral.addService(_service);
      await ub.UniversalBlePeripheral.startAdvertising(
        services: const [PhoneUuids.service],
      );
    }
    await ub.UniversalBle.startScan(
      scanFilter: ub.ScanFilter(withServices: const [PhoneUuids.service]),
    );
  }

  static final _service = ub.BlePeripheralService(
    uuid: PhoneUuids.service,
    characteristics: [
      ub.BlePeripheralCharacteristic(
        uuid: PhoneUuids.rx,
        properties: const [ub.CharacteristicProperty.write],
        permissions: const [ub.PeripheralAttributePermission.writeable],
      ),
      ub.BlePeripheralCharacteristic(
        uuid: PhoneUuids.tx,
        properties: const [ub.CharacteristicProperty.notify],
        permissions: const [ub.PeripheralAttributePermission.readable],
      ),
    ],
  );

  @override
  Future<void> stop() async {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    await _quietly(ub.UniversalBle.stopScan);
    for (final device in _out.keys.toList()) {
      await close(_outId(device));
    }
    await _quietly(ub.UniversalBlePeripheral.stopAdvertising);
    await _quietly(ub.UniversalBlePeripheral.clearServices);
  }

  /// For clean-up: with Bluetooth off there's nothing left to clean.
  static Future<void> _quietly(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      debugPrint('Phone mesh clean-up: $e');
    }
  }

  @override
  Future<void> connect(String deviceId) async {
    final id = _outId(deviceId);
    final subs = _out[deviceId] = [];
    // Dropped (or stopped) while it's being set up: listening from here on
    // would never be cancelled.
    void stillLinked() {
      if (!identical(_out[deviceId], subs)) throw StateError('link lost');
    }

    try {
      await ub.UniversalBle.connect(deviceId, timeout: _connectTimeout);
      stillLinked();
      subs.add(
        ub.UniversalBle.connectionStream(deviceId).listen((connected) {
          if (connected) return;
          _forget(deviceId);
          _events.add(PhoneClosed(id));
        }),
      );
      await ub.UniversalBle.discoverServices(deviceId);
      try {
        _chunk[deviceId] =
            await ub.UniversalBle.requestMtu(deviceId, _wantedMtu) - 3;
      } catch (_) {
        _chunk[deviceId] = _smallestChunk; // slower, but it works
      }
      stillLinked();
      subs.add(
        ub.UniversalBle.characteristicValueStream(
          deviceId,
          PhoneUuids.tx,
        ).listen((v) => _events.add(PhoneData(id, v))),
      );
      await ub.UniversalBle.subscribeNotifications(
        deviceId,
        PhoneUuids.service,
        PhoneUuids.tx,
      );
      stillLinked();
    } catch (_) {
      final newer = _out[deviceId];
      if (newer == null || identical(newer, subs)) await close(id);
      rethrow;
    }
    _events.add(PhoneOpened(id, deviceId, outgoing: true));
  }

  void _forget(String device) {
    for (final s
        in _out.remove(device) ?? const <StreamSubscription<Object?>>[]) {
      unawaited(s.cancel());
    }
    _chunk.remove(device);
  }

  @override
  Future<void> close(String linkId) async {
    final device = _device(linkId);
    if (linkId != _outId(device)) return;
    _forget(device);
    await _quietly(() => ub.UniversalBle.disconnect(device));
  }

  @override
  Future<int> maxChunk(String linkId) async {
    final device = _device(linkId);
    final n = linkId == _outId(device)
        ? _chunk[device]
        : await ub.UniversalBlePeripheral.getMaximumNotifyLength(device);
    return n == null || n < _smallestChunk ? _smallestChunk : n;
  }

  @override
  Future<void> write(String linkId, Uint8List chunk) {
    final device = _device(linkId);
    return linkId == _outId(device)
        ? ub.UniversalBle.write(
            device,
            PhoneUuids.service,
            PhoneUuids.rx,
            chunk,
          )
        : ub.UniversalBlePeripheral.updateCharacteristicValue(
            characteristicId: PhoneUuids.tx,
            value: chunk,
            deviceId: device,
          );
  }
}
