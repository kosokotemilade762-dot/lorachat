import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';

/// The title above a group of settings.
class SettingsHeading extends StatelessWidget {
  const SettingsHeading(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSizes.pagePadding,
      20,
      AppSizes.pagePadding,
      6,
    ),
    child: Text(
      title,
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(color: AppColors.textSecondary),
    ),
  );
}

/// A settings row you tap. Greyed out without [onTap], unless [enabled] says
/// it's only there to be read.
class SettingsAction extends StatelessWidget {
  const SettingsAction(
    this.icon,
    this.title,
    this.onTap, {
    super.key,
    this.subtitle,
    this.enabled,
  });
  final IconData icon;
  final String title;
  final VoidCallback? onTap;
  final String? subtitle;
  final bool? enabled;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return ListTile(
      minTileHeight: 60,
      enabled: enabled ?? onTap != null,
      leading: Icon(icon, size: AppSizes.icon),
      title: Text(title, style: text.bodyLarge),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
      onTap: onTap,
    );
  }
}
