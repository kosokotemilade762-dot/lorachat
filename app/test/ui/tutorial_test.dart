import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/ui/screens/tutorial_screen.dart';

void main() {
  Widget host() => MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const TutorialScreen(replay: true),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );

  testWidgets('every page can be reached with Next, then Done closes', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final pages = TutorialScreen.pages;
    expect(pages.length, greaterThanOrEqualTo(6));
    expect(find.text(pages.first.title), findsOneWidget);
    expect(find.text('Back'), findsNothing);

    for (var i = 1; i < pages.length; i++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text(pages[i].title), findsOneWidget, reason: 'page $i');
      expect(find.text('Back'), findsOneWidget);
    }

    // Last page: no Skip/Close, and the button says Done in replay mode.
    expect(find.text('Close'), findsNothing);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('Back goes to the previous page', (tester) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text(TutorialScreen.pages.first.title), findsOneWidget);
  });

  testWidgets('Close leaves a replay early', (tester) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('tutorial covers the things a new user must know', (
    tester,
  ) async {
    final all = TutorialScreen.pages
        .expand((p) => [p.title, ...p.lines, ...p.steps])
        .join(' ')
        .toLowerCase();
    for (final word in [
      'bluetooth',
      'find my board',
      'no public chat',
      'room',
      'direct message',
      'tap to load',
      'urgent',
      'sos',
      'air rate',
      'sent',
      'received',
      'delayed',
    ]) {
      expect(all, contains(word), reason: 'tutorial should mention "$word"');
    }
  });
}
