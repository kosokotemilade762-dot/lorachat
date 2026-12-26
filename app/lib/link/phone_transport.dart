import 'dart:typed_data';

import 'ble_transport.dart';
import 'phone_transport_stub.dart'
    if (dart.library.io) 'phone_transport_ble.dart';

/// GATT layout of a phone (PROTOCOL.md §7.1). A different service from the
/// boards', so a board scan never lists phones.
abstract final class PhoneUuids {
  static const service = '4c6f5261-1001-4699-ab10-94e7f7cc31b1';
  static const rx = '4c6f5261-1002-4699-ab10-94e7f7cc31b1';
  static const tx = '4c6f5261-1003-4699-ab10-94e7f7cc31b1';
}

sealed class PhoneEvent {
  const PhoneEvent();
}

/// Another phone is advertising. Repeats while it's in range.
class PhoneFound extends PhoneEvent {
  const PhoneFound(this.deviceId, this.rssi);
  final String deviceId;
  final int? rssi;
}

/// Pieces can flow both ways. [outgoing]: this phone made the connection.
class PhoneOpened extends PhoneEvent {
  const PhoneOpened(this.linkId, this.deviceId, {required this.outgoing});
  final String linkId;
  final String deviceId;
  final bool outgoing;
}

class PhoneClosed extends PhoneEvent {
  const PhoneClosed(this.linkId);
  final String linkId;
}

class PhoneData extends PhoneEvent {
  const PhoneData(this.linkId, this.chunk);
  final String linkId;
  final Uint8List chunk;
}

/// The phone's Bluetooth in both roles at once, reduced to what PhoneMeshLink
/// needs. The real one wraps universal_ble (DECISIONS #104); tests use a fake.
abstract class PhoneTransport {
  factory PhoneTransport() => createPhoneTransport();

  /// Android 12+ asks separately for being visible to other phones.
  Future<BlePermission> ensureAdvertisePermission();

  Stream<PhoneEvent> get events;

  /// Advertises and scans until [stop], which also closes our connections.
  Future<void> start();
  Future<void> stop();

  /// Ends in a [PhoneOpened] event, or throws.
  Future<void> connect(String deviceId);

  /// Only works on outgoing links; the other phone closes incoming ones.
  Future<void> close(String linkId);

  /// Longest piece [linkId] takes right now.
  Future<int> maxChunk(String linkId);
  Future<void> write(String linkId, Uint8List chunk);
}
