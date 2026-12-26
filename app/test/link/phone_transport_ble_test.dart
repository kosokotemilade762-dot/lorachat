import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/phone_transport.dart';
import 'package:lorachat/link/phone_transport_ble.dart';
import 'package:universal_ble/universal_ble.dart';

/// The plugin's platform side, with one phone that can drop at any moment.
class FakePlatform extends UniversalBlePlatform {
  Completer<int>? slowMtu;
  bool connected = false;

  @override
  Future<void> connect(
    String deviceId, {
    Duration? connectionTimeout,
    bool autoConnect = false,
    ConnectionPlatformConfig? platformConfig,
  }) async {
    connected = true;
    updateConnection(deviceId, true);
  }

  @override
  Future<void> disconnect(String deviceId) async {
    connected = false;
    updateConnection(deviceId, false);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async =>
      connected
      ? BleConnectionState.connected
      : BleConnectionState.disconnected;

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors, {
    DiscoverServicesPlatformConfig? platformConfig,
  }) async => [
    BleService(PhoneUuids.service, [
      BleCharacteristic(PhoneUuids.tx, const [
        CharacteristicProperty.notify,
      ], const []),
    ]),
  ];

  @override
  Future<int> requestMtu(String deviceId, int expectedMtu) async =>
      await slowMtu?.future ?? expectedMtu;

  @override
  Future<void> setNotifiable(
    String deviceId,
    String service,
    String characteristic,
    BleInputProperty bleInputProperty,
  ) async {}

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('a drop while linking leaves nothing listening', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final platform = FakePlatform();
    UniversalBle.setInstance(platform);
    const id = 'aa:bb';
    final phones = createPhoneTransport();
    final got = <PhoneEvent>[];
    phones.events.listen(got.add);

    platform.slowMtu = Completer();
    final first = phones.connect(id);
    final failed = expectLater(first, throwsA(anything));
    await pumpEventQueue();
    await platform.disconnect(id);
    await pumpEventQueue();
    platform.slowMtu!.complete(100);
    await failed;

    platform.slowMtu = null;
    await phones.connect(id);
    await pumpEventQueue();
    expect(got.last, isA<PhoneOpened>());
    got.clear();
    platform.updateCharacteristicValue(
      id,
      PhoneUuids.tx,
      Uint8List.fromList([1]),
      0,
    );
    await pumpEventQueue();
    expect(got.whereType<PhoneData>(), hasLength(1));
  });
}
