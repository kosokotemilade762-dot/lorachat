import 'package:flutter/material.dart';

import '../../protocol/payloads.dart' show DisappearTimer, MessageEffect;
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';

/// How to send the message you typed (long-press on Send).
typedef SendChoice = ({MessageEffect effect, bool urgent});

/// Asks for an effect or Urgent. In #mesh ([public]) only the small effects.
Future<SendChoice?> showSendOptions(
  BuildContext context, {
  required bool public,
}) => showGlassSheet<SendChoice>(
  context: context,
  isScrollControlled: true,
  builder: (sheet) {
    final text = Theme.of(sheet).textTheme;
    Widget option(
      IconData icon,
      String label,
      String detail,
      SendChoice choice, {
      Color? color,
    }) => ListTile(
      minTileHeight: 56,
      leading: Icon(
        icon,
        size: AppSizes.icon,
        color: color ?? AppColors.accent,
      ),
      title: Text(label, style: text.bodyLarge),
      subtitle: Text(
        detail,
        style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
      ),
      onTap: () => Navigator.of(sheet).pop(choice),
    );
    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSizes.pagePadding,
        AppSizes.gap,
        AppSizes.pagePadding,
        0,
      ),
      child: Text(
        s,
        style: text.labelLarge?.copyWith(color: AppColors.textSecondary),
      ),
    );
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheet).height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pagePadding,
              ),
              child: Text('Send with…', style: text.titleLarge),
            ),
            if (!public)
              option(
                AppIcons.warning,
                'Urgent',
                'Rings and repeats until they open it',
                (effect: MessageEffect.none, urgent: true),
                color: AppColors.warning,
              ),
            heading('Bubble'),
            for (final (e, d) in const [
              (MessageEffect.slam, 'Lands hard'),
              (MessageEffect.loud, 'Big and wobbly'),
              (MessageEffect.gentle, 'Fades in softly'),
              (MessageEffect.hidden, 'Blurred until they tap it'),
            ])
              option(
                e == MessageEffect.hidden ? AppIcons.hide : AppIcons.effect,
                e.label,
                d,
                (effect: e, urgent: false),
              ),
            if (!public) ...[
              heading('Full screen'),
              for (final (e, d) in const [
                (MessageEffect.confetti, 'Falls over the whole screen'),
                (MessageEffect.fireworks, 'Bursts at the top'),
                (MessageEffect.lasers, 'Sweeping light beams'),
              ])
                option(AppIcons.party, e.label, d, (
                  effect: e,
                  urgent: false,
                )),
            ] else
              Padding(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                child: Text(
                  'Urgent and full-screen effects work in direct messages and '
                  'private rooms. For an emergency here, use SOS on the map.',
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            const SizedBox(height: AppSizes.gap),
          ],
        ),
      ),
    );
  },
);

/// Picks how long messages stay after they're read.
Future<DisappearTimer?> showTimerSheet(
  BuildContext context,
  DisappearTimer current,
) => showGlassSheet<DisappearTimer>(
  context: context,
  isScrollControlled: true,
  builder: (sheet) {
    final text = Theme.of(sheet).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pagePadding,
              ),
              child: Text('Disappearing messages', style: text.titleLarge),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pagePadding,
                4,
                AppSizes.pagePadding,
                AppSizes.gap,
              ),
              child: Text(
                'New messages go away this long after each person reads them. '
                'It applies to everyone in the chat. People can still take '
                "screenshots, and older versions of the app don't show these "
                'messages at all.',
                style: text.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            for (final t in DisappearTimer.values)
              ListTile(
                minTileHeight: 52,
                selected: t == current,
                leading: Icon(
                  t == current ? AppIcons.selected : AppIcons.unselected,
                  size: AppSizes.icon,
                  color: t == current
                      ? AppColors.accent
                      : AppColors.textSecondary,
                ),
                title: Text(
                  t.label,
                  style: text.bodyLarge?.copyWith(color: AppColors.textPrimary),
                ),
                onTap: () => Navigator.of(sheet).pop(t),
              ),
            const SizedBox(height: AppSizes.gap),
          ],
        ),
      ),
    );
  },
);
