import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/ui/format.dart';

void main() {
  test('E220 rate labels', () {
    expect(airRateLabel(AirRate.kbps2_4), '2.4 kbps');
    expect(airRateLabel(AirRate.kbps19_2, RadioKind.e220), '19.2 kbps');
  });

  test('RAK3172 presets are labelled with their LoRa bit rate', () {
    expect(airRateLabel(0, RadioKind.rak3172), '1.8 kbps');
    expect(airRateLabel(1, RadioKind.rak3172), '3.1 kbps');
    expect(airRateLabel(2, RadioKind.rak3172), '5.5 kbps');
    expect(airRateLabel(3, RadioKind.rak3172), '10.9 kbps');
    expect(airRateLabel(9, RadioKind.rak3172), 'unknown rate');
  });
}
