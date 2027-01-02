import 'ble_transport.dart';

BleTransport createBleTransport() => _NoBle();

/// Web preview: no Bluetooth (the demo board is used instead).
class _NoBle implements BleTransport {
  @override
  Future<BlePermission> ensurePermissions() async => BlePermission.granted;
  @override
  Future<BleRadioStatus> readyStatus() async => BleRadioStatus.unsupported;
  @override
  Stream<BleRadioStatus> statusChanges() => const Stream.empty();
  @override
  Stream<BleDevice> scan() => const Stream.empty();
  @override
  Stream<BleConnState> connect(String id, {required Duration? timeout}) =>
      Stream.value(BleConnState.disconnected);
  @override
  Future<int> requestMtu(String id, int mtu) async => 23;
  @override
  Stream<List<int>> subscribe(String id) => const Stream.empty();
  @override
  Future<void> write(String id, List<int> data) async {}
  @override
  Future<void> openSettings() async {}
}
