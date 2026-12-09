import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/theme/app_theme.dart';
import 'package:lorachat/ui/screens/tutorial_screen.dart';

Widget _host(VoidCallback onDone, {String label = 'Done'}) => MaterialApp(
  theme: AppTheme.dark(),
  home: TutorialScreen(onDone: onDone, doneLabel: label),
);

void main() {
  testWidgets('Skip finishes the tour from the first page', (tester) async {
    var done = 0;
    await tester.pumpWidget(_host(() => done++));
    await tester.tap(find.text('Skip'));
    expect(done, 1);
  });

  testWidgets('swiping through every page ends on the done button', (
    tester,
  ) async {
    var done = 0;
    await tester.pumpWidget(_host(() => done++));
    final pages = tutorialPages();
    for (var i = 0; i < pages.length - 1; i++) {
      expect(find.text(pages[i].title), findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(-500, 0));
      await tester.pumpAndSettle();
    }
    expect(find.text(pages.last.title), findsOneWidget);
    expect(find.text('Skip').hitTestable(), findsNothing);
    await tester.tap(find.text('Done'));
    expect(done, 1);
  });

  testWidgets('reduce motion jumps between pages', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _host(() {}),
      ),
    );
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(find.text(tutorialPages()[1].title), findsOneWidget);
  });
}
