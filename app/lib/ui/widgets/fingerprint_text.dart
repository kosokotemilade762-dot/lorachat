import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../crypto/identity.dart';
import '../../theme/app_colors.dart';

/// The full fingerprint as 4 lines of 4 groups, monospaced so two phones held
/// side by side line up group for group.
class FingerprintText extends StatelessWidget {
  const FingerprintText({super.key, required this.publicKey, this.color});
  final Uint8List publicKey;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final groups = fingerprintTextOf(publicKey).split(' ');
    final lines = [
      for (var i = 0; i < groups.length; i += 4)
        groups.sublist(i, i + 4).join('   '),
    ];
    return Text(
      lines.join('\n'),
      style: Theme.of(context).textTheme.titleMedium?.copyWith(
        // Tabular digits keep the columns lined up without a monospace
        // font (none is bundled, and the web preview has no system one).
        fontFeatures: const [FontFeature.tabularFigures()],
        height: 1.5,
        letterSpacing: 0.5,
        color: color ?? AppColors.textPrimary,
      ),
    );
  }
}
