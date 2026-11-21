/// GATT identifiers of a LoRaChat board (PROTOCOL.md §4.0).
/// Must match `firmware/lorachat_fw/ble_link.h`. Changing them breaks every board.
abstract final class BleUuids {
  static const service = '4c4f5241-4348-4154-0000-000000000000';

  /// Phone -> node: one write (without response) = one BLE message.
  static const rx = '4c4f5241-4348-4154-0000-000000000001';

  /// Node -> phone: one notification = one BLE message.
  static const tx = '4c4f5241-4348-4154-0000-000000000002';

  /// Boards advertise as `LoRaChat-XXXX` (XXXX = node ID in hex).
  static const namePrefix = 'LoRaChat-';

  /// MTU the phone asks for (Android); 244-byte messages + 3 bytes of ATT header.
  static const mtu = 247;
}
