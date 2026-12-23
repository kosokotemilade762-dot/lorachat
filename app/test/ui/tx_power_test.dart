// Fix 8: battery percent, on-air time and the TX power card.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/ui/format.dart';
import 'package:lorachat/ui/widgets/tx_power_card.dart';

BleStatus status(int radio, {int? power = 22}) => BleStatus(
  queueDepth: 0,
  imgQueued: 0,
  radio: radio,
  airRate: 2,
  maxFrame: 200,
  airtimeMs: 318,
  txPower: power,
  txCount: power == null ? null : 42,
  airS: power == null ? null : 3725,
);

Future<void> pump(WidgetTester t, BleStatus? s, List<int> set) => t.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: TxPowerView(status: s, onSetPower: set.add),
    ),
  ),
);

void main() {
  test('battery percent follows the LiPo curve (4.2 V full, 3.6 V ~10 %)', () {
    expect(batteryPercent(null), isNull);
    expect(batteryPercent(0), isNull);
    expect(batteryPercent(4250), 100);
    expect(batteryPercent(4200), 100);
    expect(batteryPercent(3800), 51);
    expect(batteryPercent(3600), 10);
    expect(batteryPercent(3625), 15);
    expect(batteryPercent(3200), 0);
  });

  test('on-air time reads naturally', () {
    expect(formatDurationShort(12), '12 s');
    expect(formatDurationShort(240), '4 min');
    expect(formatDurationShort(3725), '1 h 2 min');
  });

  testWidgets('RAK3172: pick a power level; usage shown', (t) async {
    final set = <int>[];
    await pump(t, status(RadioKind.rak3172), set);
    expect(find.text('22 dBm (max)'), findsOneWidget);
    expect(find.textContaining('42 packets, 1 h 2 min on air'), findsOneWidget);
    await t.tap(find.text('14 dBm'));
    expect(set, [14]);
    await t.tap(find.text('22 dBm (max)')); // already selected: no-op
    expect(set, [14]);
  });

  testWidgets('E220: power is fixed, no picker', (t) async {
    await pump(t, status(RadioKind.e220), []);
    expect(find.text('This radio always sends at 22 dBm.'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
  });

  testWidgets('old firmware: asks for an update', (t) async {
    await pump(t, status(RadioKind.rak3172, power: null), []);
    expect(find.textContaining('Update the board'), findsOneWidget);
  });
}
