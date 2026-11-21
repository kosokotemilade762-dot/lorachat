import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/ble_uuids.dart';

// The app and the firmware must agree on the GATT service (PROTOCOL.md §4.0),
// the same way both codecs must pass protocol/vectors.json.
void main() {
  test('app and firmware use the same GATT UUIDs and board name', () {
    final header = File('../firmware/lorachat_fw/ble_link.h').readAsStringSync();
    final source = File(
      '../firmware/lorachat_fw/ble_link.cpp',
    ).readAsStringSync();
    expect(header, contains('kService = "${BleUuids.service}"'));
    expect(header, contains('kRx = "${BleUuids.rx}"'));
    expect(header, contains('kTx = "${BleUuids.tx}"'));
    expect(source, contains('"${BleUuids.namePrefix}%s"'));
  });

  test('UUIDs are distinct, lowercase 128-bit', () {
    final ids = [BleUuids.service, BleUuids.rx, BleUuids.tx];
    final shape = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    );
    for (final id in ids) {
      expect(shape.hasMatch(id), isTrue, reason: id);
    }
    expect(ids.toSet(), hasLength(3));
  });
}
