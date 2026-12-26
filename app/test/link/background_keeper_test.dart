// What keeps the board connected with the screen off (DECISIONS #117).
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/background_keeper.dart';
import 'package:lorachat/link/background_service.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/node_link.dart';

import 'ble_node_link_test.dart' show FakeTransport;

class FakeService implements BackgroundService {
  final calls = <String?>[]; // null: hidden
  String? get text => calls.isEmpty ? null : calls.last;

  @override
  Future<bool> show(String text) async {
    calls.add(text);
    return true;
  }

  @override
  Future<void> hide() async => calls.add(null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('runs from connecting until Disconnect, and only then', () {
    fakeAsync((fake) {
      final t = FakeTransport();
      final link = BleNodeLink(transport: t);
      final service = FakeService();
      final keeper = BackgroundKeeper(link: link, service: service);
      fake.elapse(const Duration(seconds: 1));
      expect(service.calls, isEmpty, reason: 'no board yet');

      link.connect(const DiscoveredBoard(id: 'aa', name: 'Mine', rssi: 0));
      fake.elapse(const Duration(seconds: 1));
      expect(service.calls, ['Connected to Mine']);
      t.failConnect = true;
      t.drop();
      fake.elapse(const Duration(minutes: 5));
      expect(service.calls.skip(1), ['Looking for Mine…']);
      t.statusCtrl.add(BleRadioStatus.off);
      fake.elapse(const Duration(seconds: 1));
      expect(service.text, 'Bluetooth is off');
      t.failConnect = false;
      t.statusCtrl.add(BleRadioStatus.ready);
      fake.elapse(const Duration(seconds: 1));
      expect(service.text, 'Connected to Mine');

      keeper.enabled = false;
      fake.flushMicrotasks();
      expect(service.text, isNull);
      keeper.enabled = true;
      fake.flushMicrotasks();
      expect(service.text, 'Connected to Mine');

      link.disconnect();
      fake.flushMicrotasks();
      expect(service.text, isNull);
      keeper.dispose();
    });
  });

  testWidgets('a board that stays away: stops after 30 min, until you look', (
    tester,
  ) async {
    final t = FakeTransport();
    final link = BleNodeLink(transport: t);
    final service = FakeService();
    final keeper = BackgroundKeeper(link: link, service: service);
    void appIs(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    await link.connect(const DiscoveredBoard(id: 'aa', name: 'Mine', rssi: 0));
    await tester.pump(const Duration(seconds: 1));
    appIs([AppLifecycleState.inactive, AppLifecycleState.hidden]);
    t.failConnect = true;
    t.drop();
    await tester.pump(const Duration(minutes: 29));
    expect(service.text, 'Looking for Mine…');
    await tester.pump(const Duration(minutes: 2));
    expect(service.text, isNull);
    appIs([AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await tester.pump();
    expect(service.text, 'Looking for Mine…');
    t.failConnect = false;
    await tester.pump(const Duration(seconds: 31));
    await tester.pump(const Duration(seconds: 1));
    expect(service.text, 'Connected to Mine');
    await link.disconnect();
    keeper.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('asks again when the app is back on screen', (tester) async {
    final t = FakeTransport();
    final link = BleNodeLink(transport: t);
    final service = FakeService();
    final keeper = BackgroundKeeper(link: link, service: service);
    await link.connect(const DiscoveredBoard(id: 'aa', name: 'Mine', rssi: 0));
    await tester.pump(const Duration(seconds: 1));
    expect(service.calls, hasLength(1));
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(service.calls, ['Connected to Mine', 'Connected to Mine']);
    await link.disconnect();
    keeper.dispose();
    await tester.pump(const Duration(seconds: 1));
  });
}
