import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../link/phone_offer.dart';
import '../../location/location_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../routes.dart';
import '../screens/phone_mode_help_screen.dart';

/// Under the top bar when the board has been gone for a while: switch to
/// Bluetooth mode? Never in the way of an SOS that's running.
class PhoneOfferCard extends StatefulWidget {
  const PhoneOfferCard({super.key});

  /// Also shown on the help screen.
  static List<(IconData, String)> get points => [
    (
      AppIcons.bluetooth,
      'Works at short range. Messages can hop through other LoRaChat phones '
          'to go farther.',
    ),
    (
      AppIcons.lock,
      'Your chats stay the same, and private messages stay private.',
    ),
    (AppIcons.phone, 'Keep LoRaChat open. It uses more battery.'),
  ];

  @override
  State<PhoneOfferCard> createState() => _PhoneOfferCardState();
}

class _PhoneOfferCardState extends State<PhoneOfferCard>
    with WidgetsBindingObserver {
  /// The keyboard is open. The screen around this has already taken it out of
  /// MediaQuery, so ask the phone.
  bool get _keyboard => View.of(context).viewInsets.bottom > 0;

  /// The height above the keyboard.
  double get _free {
    final view = View.of(context);
    return (view.physicalSize.height - view.viewInsets.bottom) /
        view.devicePixelRatio;
  }

  /// With less than this above the keyboard there's no room for both the
  /// question and the chat. It's back once the keyboard is closed.
  static const _minHeight = 360.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final offer = context.watch<PhoneOffer?>();
    final sos = context.select<LocationService?, bool>(
      (l) => l?.sosRunning ?? false,
    );
    if (_keyboard && _free < _minHeight) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: _free * 0.6),
      child: AnimatedSize(
        duration: AppMotion.adaptive(context),
        curve: AppMotion.standard,
        alignment: Alignment.topCenter,
        child: offer == null || !offer.asking || sos
            ? const SizedBox(width: double.infinity)
            : SingleChildScrollView(child: _card(context, offer)),
      ),
    );
  }

  Widget _card(BuildContext context, PhoneOffer offer) {
    final text = Theme.of(context).textTheme;
    // Only the question while you're typing: the chat needs the room.
    final typing = _keyboard;
    return Semantics(
      liveRegion: true,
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
              Text("Your board isn't connected", style: text.titleMedium),
              if (!typing) ...[
                const SizedBox(height: AppSizes.gap / 2),
                Text(
                  'Switch to Bluetooth mode? Your phone will message nearby '
                  'LoRaChat phones directly.',
                  style: text.bodyLarge,
                ),
                const SizedBox(height: AppSizes.gap),
                for (final (icon, line) in PhoneOfferCard.points)
                  PhoneModePoint(icon: icon, text: line),
              ],
              const SizedBox(height: AppSizes.gap),
              Wrap(
                spacing: AppSizes.gap,
                runSpacing: AppSizes.gap,
                children: [
                  FilledButton(
                    onPressed: () {
                      AppHaptics.selection();
                      offer.use();
                    },
                    child: const Text('Use Bluetooth'),
                  ),
                  OutlinedButton(
                    onPressed: () {
                      AppHaptics.selection();
                      offer.notNow();
                    },
                    child: const Text('Not now'),
                  ),
                  if (!typing)
                    TextButton(
                      onPressed: () => Navigator.of(context)
                          .push(slideRoute<void>(const PhoneModeHelpScreen())),
                      child: const Text('How it works'),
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

/// One line about Bluetooth mode, with its icon.
class PhoneModePoint extends StatelessWidget {
  const PhoneModePoint({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSizes.gap / 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: AppSizes.iconDense, color: AppColors.accent),
        const SizedBox(width: AppSizes.gap),
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ],
    ),
  );
}
