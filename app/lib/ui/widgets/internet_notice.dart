import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'phone_offer_card.dart' show PhoneModePoint;

/// Shown once, under the top bar, before the first connection to the internet
/// (DECISIONS #135). Until it is answered the app stays on radio.
class InternetNotice extends StatelessWidget {
  const InternetNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.6,
      ),
      child: AnimatedSize(
        duration: AppMotion.adaptive(context),
        curve: AppMotion.standard,
        alignment: Alignment.topCenter,
        child: settings.tellAboutInternet
            ? SingleChildScrollView(child: _card(context, settings))
            : const SizedBox(width: double.infinity),
      ),
    );
  }

  Widget _card(BuildContext context, AppSettings settings) {
    final text = Theme.of(context).textTheme;
    void answer(bool use) {
      AppHaptics.selection();
      settings.internet = use;
    }

    return Semantics(
      container: true,
      child: Card(
        color: AppColors.surfaceRaised,
        margin: const EdgeInsets.all(AppSizes.gap),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSizes.pagePadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'LoRaChat uses the internet too',
                style: text.titleMedium,
              ),
              const SizedBox(height: AppSizes.gap),
              PhoneModePoint(
                icon: AppIcons.internet,
                text: 'Friends far away get your messages when you both have '
                    'internet.',
              ),
              PhoneModePoint(
                icon: AppIcons.lock,
                text: "The public relays in between can't read them. They do "
                    'see your IP address and when you send.',
              ),
              const SizedBox(height: AppSizes.gap),
              Wrap(
                spacing: AppSizes.gap,
                runSpacing: AppSizes.gap,
                children: [
                  FilledButton(
                    onPressed: () => answer(true),
                    child: const Text('OK'),
                  ),
                  OutlinedButton(
                    onPressed: () => answer(false),
                    child: const Text('Radio only'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
