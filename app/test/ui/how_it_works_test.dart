import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/ui/screens/how_it_works_screen.dart';

void main() {
  testWidgets('How LoRaChat works covers the features, incl. the new ones', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: HowItWorksScreen()));
    final titles = HowItWorksScreen.topics.map((t) => t.$2).toList();
    expect(
      titles,
      containsAll([
        'Urgent messages',
        'Ticks and times',
        'When Bluetooth drops',
        'Private rooms',
        'Missed messages',
        'Your board',
      ]),
    );
    final all = HowItWorksScreen.topics.expand((t) => t.$3).join(' ');
    expect(all, contains('Press and hold the Send button'));
    expect(all, contains('delayed · sent'));
    expect(all, contains('heard by N'));
    expect(all, contains('Scan invite'));
    expect(all, contains('transmit power'));
    expect(all, contains('Mark places for a group'));
    expect(all, contains('There is no public chat'));
    expect(all, contains('Get the last 5'));
    expect(find.text('The basics'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Urgent messages'), 300);
    expect(find.text('Urgent messages'), findsOneWidget);
  });
}
