import 'dart:async';

import 'ble_transport_stub.dart'
    if (dart.library.io) 'ble_transport_reactive.dart';

/// GATT layout (PROTOCOL.md §4.0). Must match firmware/lorachat_fw/ble_phone.h.
abstract final class BleUuids {
  static const service = '4c6f5261-0001-4699-ab10-94e7f7cc31b1';
  static const rx = '4c6f5261-0002-4699-ab10-94e7f7cc31b1';
  static const tx = '4c6f5261-0003-4699-ab10-94e7f7cc31b1';
}

/// Why the phone can't use Bluetooth right now.
enum BleRadioStatus {
  ready,
  off,
  unauthorized,
  locationOff,
  unsupported,
  unknown,
}

enum BlePermission { granted, denied, blocked }

enum BleConnState { connecting, connected, disconnected }

class BleDevice {
  const BleDevice(this.id, this.name, this.rssi);
  final String id;
  final String name;
  final int rssi;
}

/// The phone's Bluetooth, reduced to what [BleNodeLink] needs. The real one
/// wraps flutter_reactive_ble (DECISIONS #62); tests use a fake.
abstract class BleTransport {
  /// The real transport on phones; a stub in the web preview.
  factory BleTransport() => createBleTransport();

  /// Asks for the runtime permissions scanning needs (Android 12+:
  /// Bluetooth scan/connect; older Android: location). iOS asks by itself.
  Future<BlePermission> ensurePermissions();

  /// Current radio status, waiting briefly while it's still unknown.
  Future<BleRadioStatus> readyStatus();

  /// Status changes (Bluetooth turned off / back on).
  Stream<BleRadioStatus> statusChanges();

  /// Boards advertising the LoRaChat service.
  Stream<BleDevice> scan();

  /// Connects; cancelling the subscription disconnects. Without a [timeout] it
  /// waits until the device is in range.
  Stream<BleConnState> connect(String id, {required Duration? timeout});

  Future<int> requestMtu(String id, int mtu);

  /// Notifications from the board's TX characteristic.
  Stream<List<int>> subscribe(String id);

  /// One write (without response) to the board's RX characteristic.
  Future<void> write(String id, List<int> data);

  Future<void> openSettings();
}
