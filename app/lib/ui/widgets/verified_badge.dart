import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';

/// Small solid seal shown next to the name of a verified contact.
class VerifiedBadge extends StatelessWidget {
  const VerifiedBadge({super.key, this.size = AppSizes.iconDense});
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Verified',
    child: Icon(AppIcons.verified, size: size, color: AppColors.success),
  );
}

/// Name + badge in one row, used by every list and header.
class PersonName extends StatelessWidget {
  const PersonName({
    super.key,
    required this.name,
    required this.verified,
    this.style,
  });
  final String name;
  final bool verified;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(name, style: style, overflow: TextOverflow.ellipsis),
      ),
      if (verified) ...[const SizedBox(width: 6), const VerifiedBadge()],
    ],
  );
}
