import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/theme/app_colors.dart';
import 'package:lorachat/theme/app_theme.dart';
import 'package:lorachat/ui/screens/gallery_screen.dart';
import 'package:lorachat/ui/screens/mood_preview_screen.dart';

void main() {
  tearDown(() => AppColors.use(AppPalette.dark));

  for (final palette in [AppPalette.dark, AppPalette.light]) {
    testWidgets(
      'preview from the gallery, ${palette.isDark ? 'dark' : 'light'}, '
      'with large text',
      (tester) async {
        AppColors.use(palette);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.current(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: const GalleryScreen(),
          ),
        );
        await tester.tap(find.text('See the mood rings'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(MoodPreviewScreen), findsOneWidget);
        final list = find
            .descendant(
              of: find.byType(MoodPreviewScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Dancing'),
          200,
          scrollable: list,
        );
        await tester.ensureVisible(find.text('Dancing'));
        await tester.pump();
        // Twice the text, twice the room for the name.
        final tile = find.ancestor(
          of: find.text('Dancing'),
          matching: find.byType(InkWell),
        );
        expect(tester.getSize(tile.first).width, 208);
        await tester.tap(find.text('Dancing'));
        await tester.pump();
        await tester.scrollUntilVisible(
          find.text('Noor'),
          200,
          scrollable: list,
        );
        // A row in a list is read out as one sentence.
        expect(
          find.bySemanticsLabel(RegExp('Mood: Dancing')),
          findsWidgets,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
