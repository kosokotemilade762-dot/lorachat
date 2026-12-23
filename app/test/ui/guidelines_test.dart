// Enforces the UI_GUIDELINES.md checklist mechanically: screens and widgets must
// get colors, durations, curves, haptics and icons from lib/theme/ only.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final files = [
    File('lib/app.dart'),
    ...Directory('lib/ui').listSync(recursive: true).whereType<File>(),
  ].where((f) => f.path.endsWith('.dart')).toList();

  final rules = <String, RegExp>{
    'Material Icons (use AppIcons)': RegExp(r'\bIcons\.'),
    'Phosphor directly (use AppIcons)': RegExp(
      r'Phosphor(Icons|Light|Fill)\b|theme/phosphor\.dart',
    ),
    'Colors.* (use AppColors)': RegExp(r'\bColors\.'),
    'Color literal (use AppColors)': RegExp(r'\bColor\(0x'),
    'Curves.* (use AppMotion)': RegExp(r'\bCurves\.'),
    'HapticFeedback directly (use AppHaptics)': RegExp(r'\bHapticFeedback\.'),
    'Vibration directly (use AppHaptics)': RegExp(r'\bVibration\.'),
    'Duration literal (use AppMotion)': RegExp(r'\bDuration\('),
  };
  // The design gallery scripts a demo timeline; that's test data, not UI timing.
  const durationAllowed = {'gallery_screen.dart'};

  test('found UI files to check', () => expect(files, isNotEmpty));

  for (final f in files) {
    test('guidelines: ${f.path}', () {
      final lines = f.readAsLinesSync();
      final problems = <String>[];
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        rules.forEach((name, re) {
          if (name.startsWith('Duration') &&
              durationAllowed.any(f.path.endsWith)) {
            return;
          }
          if (re.hasMatch(line)) {
            problems.add('${f.path}:${i + 1}: $name\n    $line');
          }
        });
      }
      expect(problems, isEmpty, reason: problems.join('\n'));
    });
  }
}
