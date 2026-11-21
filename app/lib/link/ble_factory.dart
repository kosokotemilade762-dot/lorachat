// The real BLE link only exists on phones. The web preview gets the stub, so
// flutter_reactive_ble (no web support) never ends up in the web build.
export 'ble_factory_stub.dart' if (dart.library.io) 'ble_factory_io.dart';
