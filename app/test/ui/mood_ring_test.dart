import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/mood/mood.dart';
import 'package:lorachat/theme/app_colors.dart';
import 'package:lorachat/theme/app_motion.dart';
import 'package:lorachat/ui/widgets/mood_ring.dart';

Widget ring(
  Mood? mood, {
  RingMotion motion = RingMotion.onChange,
  bool reduced = false,
}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: child!,
  ),
  home: Center(
    child: MoodRing(
      mood: mood,
      size: 48,
      motion: motion,
      child: const ColoredBox(color: Colors.white),
    ),
  ),
);

void main() {
  tearDown(() => AppColors.use(AppPalette.dark));

  // Does the ring ask for more frames?
  bool moving(WidgetTester tester) => tester.binding.hasScheduledFrame;

  test('every mood has its own color, words and movement', () {
    for (final p in [AppPalette.dark, AppPalette.light]) {
      expect(p.moods, hasLength(MoodKind.values.length));
      expect(p.moods.toSet(), hasLength(MoodKind.values.length));
    }
    expect({
      for (final k in MoodKind.values) k.label,
    }, hasLength(MoodKind.values.length));
    expect({
      for (final k in MoodKind.values) AppMotion.ring(k),
    }, hasLength(MoodKind.values.length));
  });

  for (final (name, p) in [
    ('dark', AppPalette.dark),
    ('light', AppPalette.light),
  ]) {
    test('$name: mood colors stand out, and none looks like an SOS', () {
      for (final k in MoodKind.values) {
        final c = p.moods[k.index];
        for (final behind in [p.background, p.surface]) {
          expect(
            AppColors.contrast(c, behind),
            greaterThanOrEqualTo(3),
            reason: k.label,
          );
        }
        final hue = HSVColor.fromColor(c).hue;
        for (final sos in [AppColors.sos, AppColors.sosFill]) {
          final d = (hue - HSVColor.fromColor(sos).hue).abs();
          expect(d > 180 ? 360 - d : d, greaterThan(25), reason: k.label);
        }
      }
    });
  }

  test('a ring never swells more than 3 times a second', () {
    for (final k in MoodKind.values) {
      final s = AppMotion.ring(k);
      for (final turn in [s.turn, AppMotion.ringOnce]) {
        final perSecond = s.swells * 1000 / turn.inMilliseconds;
        expect(perSecond, lessThanOrEqualTo(3), reason: k.label);
      }
    }
  });

  testWidgets('chat list: still, and one turn when the mood changes', (
    tester,
  ) async {
    await tester.pumpWidget(ring(const Mood(MoodKind.chill)));
    await tester.pump();
    expect(moving(tester), isFalse);
    await tester.pumpWidget(ring(const Mood(MoodKind.chill)));
    await tester.pump();
    expect(moving(tester), isFalse);

    await tester.pumpWidget(ring(const Mood(MoodKind.hyped)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(moving(tester), isTrue);
    await tester.pump(AppMotion.ringOnce);
    await tester.pump();
    expect(moving(tester), isFalse);
  });

  testWidgets('chat header: one turn when it appears, then still', (
    tester,
  ) async {
    await tester.pumpWidget(
      ring(const Mood(MoodKind.happy), motion: RingMotion.once),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(moving(tester), isTrue);
    await tester.pump(AppMotion.ringOnce);
    await tester.pump();
    expect(moving(tester), isFalse);
  });

  testWidgets('a big ring keeps moving, until the phone asks for less', (
    tester,
  ) async {
    const mood = Mood(MoodKind.tired);
    await tester.pumpWidget(ring(mood, motion: RingMotion.always));
    await tester.pump(const Duration(seconds: 30));
    expect(moving(tester), isTrue);
    await tester.pumpWidget(
      ring(mood, motion: RingMotion.always, reduced: true),
    );
    await tester.pump();
    expect(moving(tester), isFalse);
    await tester.pumpWidget(ring(mood, motion: RingMotion.always));
    await tester.pump();
    expect(moving(tester), isTrue);
    await tester.pumpWidget(ring(null, motion: RingMotion.always));
    await tester.pump();
    expect(moving(tester), isFalse);
  });

  testWidgets('a ring takes no extra room and says its mood', (tester) async {
    await tester.pumpWidget(ring(null));
    final bare = tester.getSize(find.byType(MoodRing));
    expect(find.bySemanticsLabel(RegExp('Mood')), findsNothing);
    await tester.pumpWidget(
      ring(
        const Mood.custom(
          ownLabel: 'Dancing',
          color: MoodKind.chill,
          symbol: MoodKind.hyped,
        ),
      ),
    );
    expect(tester.getSize(find.byType(MoodRing)), bare);
    expect(find.bySemanticsLabel('Mood: Dancing'), findsOneWidget);
  });
}
