import 'ble_node_link.dart';
import 'node_link.dart';

/// Phones: the real Bluetooth LE link to a LoRaChat board.
NodeLink? createBleNodeLink() => BleNodeLink();
