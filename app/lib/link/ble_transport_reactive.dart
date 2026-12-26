import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:permission_handler/permission_handler.dart';

import 'ble_transport.dart';

BleTransport createBleTransport() => _ReactiveBle();

/// flutter_reactive_ble (MIT; Android + iOS via Swift Package Manager).
class _ReactiveBle implements BleTransport {
  // Created on first use: creating it is what triggers iOS's Bluetooth prompt.
  FlutterReactiveBle? _bleInstance;
  FlutterReactiveBle get _ble => _bleInstance ??= FlutterReactiveBle();

  static final _service = Uuid.parse(BleUuids.service);
  static final _rx = Uuid.parse(BleUuids.rx);
  static final _tx = Uuid.parse(BleUuids.tx);

  bool get _android => defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<BlePermission> ensurePermissions() async {
    if (!_android) return BlePermission.granted; // iOS prompts on first use
    try {
      final r = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
      ].request();
      if (r.values.any((s) => s.isPermanentlyDenied)) {
        return BlePermission.blocked;
      }
      if (!r.values.every((s) => s.isGranted)) return BlePermission.denied;
      // Android 11 and older scan only with location permission.
      if (await readyStatus() == BleRadioStatus.unauthorized) {
        final l = await Permission.locationWhenInUse.request();
        if (l.isPermanentlyDenied) return BlePermission.blocked;
        if (!l.isGranted) return BlePermission.denied;
      }
      return BlePermission.granted;
    } catch (_) {
      return BlePermission.denied;
    }
  }

  static BleRadioStatus _map(BleStatus s) => switch (s) {
    BleStatus.ready => BleRadioStatus.ready,
    BleStatus.poweredOff => BleRadioStatus.off,
    BleStatus.unauthorized => BleRadioStatus.unauthorized,
    BleStatus.locationServicesDisabled => BleRadioStatus.locationOff,
    BleStatus.unsupported => BleRadioStatus.unsupported,
    BleStatus.unknown => BleRadioStatus.unknown,
  };

  @override
  Future<BleRadioStatus> readyStatus() async {
    try {
      await _ble.initialize();
      if (_ble.status != BleStatus.unknown) return _map(_ble.status);
      // iOS: unknown until the user answers the Bluetooth prompt.
      final s = await _ble.statusStream
          .firstWhere((s) => s != BleStatus.unknown)
          .timeout(const Duration(seconds: 20));
      return _map(s);
    } catch (_) {
      return _map(_ble.status);
    }
  }

  @override
  Stream<BleRadioStatus> statusChanges() => _ble.statusStream.map(_map);

  @override
  Stream<BleDevice> scan() => _ble
      .scanForDevices(
        withServices: [_service],
        scanMode: ScanMode.lowLatency,
        requireLocationServicesEnabled: false,
      )
      .map((d) => BleDevice(d.id, d.name, d.rssi));

  @override
  Stream<BleConnState> connect(String id, {required Duration? timeout}) => _ble
      .connectToDevice(
        id: id,
        servicesWithCharacteristicsToDiscover: {
          _service: [_rx, _tx],
        },
        connectionTimeout: timeout,
      )
      .map(
        (u) => switch (u.connectionState) {
          DeviceConnectionState.connecting => BleConnState.connecting,
          DeviceConnectionState.connected => BleConnState.connected,
          DeviceConnectionState.disconnecting ||
          DeviceConnectionState.disconnected => BleConnState.disconnected,
        },
      );

  QualifiedCharacteristic _char(String id, Uuid c) => QualifiedCharacteristic(
    serviceId: _service,
    characteristicId: c,
    deviceId: id,
  );

  @override
  Future<int> requestMtu(String id, int mtu) =>
      _ble.requestMtu(deviceId: id, mtu: mtu);

  @override
  Stream<List<int>> subscribe(String id) =>
      _ble.subscribeToCharacteristic(_char(id, _tx));

  @override
  Future<void> write(String id, List<int> data) =>
      _ble.writeCharacteristicWithoutResponse(_char(id, _rx), value: data);

  @override
  Future<void> openSettings() async {
    try {
      await openAppSettings();
    } catch (_) {}
  }
}
