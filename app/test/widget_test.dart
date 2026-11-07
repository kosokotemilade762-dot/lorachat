import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/main.dart';

void main() {
  testWidgets('placeholder home shows app name and version', (tester) async {
    await tester.pumpWidget(const LoRaChatApp());
    expect(find.text('LoRaChat'), findsOneWidget);
    expect(find.text('LoRaChat v$appVersion'), findsOneWidget);
  });
}
