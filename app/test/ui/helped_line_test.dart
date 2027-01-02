import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/helped.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/protocol/frame.dart';

import 'app_flow_test.dart' show settle;
import 'phone_offer_test.dart' show OfferApp;

void main() {
  testWidgets('the Board tab says how many, and nothing before the first', (
    tester,
  ) async {
    final app = OfferApp();
    await app.start(tester);
    await tester.pumpWidget(buildApp(app.services));
    await app.connect(tester);
    await tester.tap(find.text('Board'));
    await settle(tester);
    expect(find.textContaining('You helped'), findsNothing);
    void pass(int msgId) => app.link.bridge!.helped.count(
      Frame(
        type: FrameType.dm,
        ttl: 3,
        src: 7,
        dst: 9,
        msgId: msgId,
        payload: Uint8List(4),
      ),
    );
    pass(1);
    await settle(tester);
    expect(find.text('You helped pass on 1 message today'), findsOneWidget);
    pass(2);
    await settle(tester);
    expect(find.text('You helped pass on 2 messages today'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final saved = await app.services.settings.repo.load();
    expect(saved.settings[Helped.settingKey], endsWith(':2'));
    await app.stop(tester);
  });
}
