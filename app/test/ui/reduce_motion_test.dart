import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/theme/app_motion.dart';
import 'package:lorachat/ui/screens/app_shell.dart';

import 'inbox_flow_test.dart' show startApp, stopApp;

void main() {
  bool reduced(WidgetTester tester) =>
      AppMotion.reduced(tester.element(find.byType(AppShell)));

  for (final (name, features) in const [
    ('iPhone Reduce Motion', FakeAccessibilityFeatures(reduceMotion: true)),
    (
      'Android Remove animations',
      FakeAccessibilityFeatures(disableAnimations: true),
    ),
  ]) {
    testWidgets('$name calms the app, also when switched while it is open', (
      tester,
    ) async {
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      final s = await startApp(tester);
      expect(reduced(tester), isFalse);

      dispatcher.accessibilityFeaturesTestValue = features;
      await tester.pump();
      expect(reduced(tester), isTrue);

      // Screens and sheets on top of the first one too.
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      nav.push(
        MaterialPageRoute<void>(builder: (_) => const Text('on top')),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(AppMotion.reduced(tester.element(find.text('on top'))), isTrue);
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      await tester.pump();
      expect(reduced(tester), isFalse);
      await stopApp(tester, s);
    });
  }
}
