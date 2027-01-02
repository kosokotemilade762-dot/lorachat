import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/phone_offer_card.dart';

/// "How it works" for Bluetooth mode: a simple picture and the same few
/// points as the card that offers it.
class PhoneModeHelpScreen extends StatelessWidget {
  const PhoneModeHelpScreen({super.key});

  static List<(IconData, String)> get _more => [
    (
      AppIcons.loraBoard,
      'LoRaChat keeps looking for your board. When it is back, you go back to '
          'LoRa. Nothing to tap.',
    ),
    (
      AppIcons.users,
      'A friend whose board still works gets your messages too, if they are '
          'near you with LoRaChat open.',
    ),
    (
      AppIcons.broadcast,
      'If somebody near you has a working board, your messages go on over LoRa '
          'through it, and answers come back. The bar at the top then says '
          '"LoRa through" and their name.',
    ),
    (
      AppIcons.timer,
      'Nobody can reach your friend? Phones near you can carry a private '
          'message, locked, for up to a day, and pass it on when they meet '
          'somebody who can. It says "carried by 2 phones" until it arrives.',
    ),
    (
      AppIcons.sos,
      'An SOS goes out over Bluetooth right away when your board is dead, '
          'without asking first.',
    ),
    (
      AppIcons.users,
      'Your phone passes messages on for others too, as long as LoRaChat is '
          "open. It can't read their private messages.",
    ),
    (
      AppIcons.image,
      'In a direct message, a photo goes in full straight to a friend next '
          'to you. Farther away they get a tiny preview, and the photo '
          'follows once your phones are close.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('How Bluetooth mode works')),
      body: ListView(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        children: [
          _Way(
            title: 'Normally',
            stops: [
              (AppIcons.phone, 'You'),
              (AppIcons.loraBoard, 'Your board'),
              (AppIcons.loraBoard, 'Their board'),
              (AppIcons.phone, 'Friend'),
            ],
          ),
          _Way(
            title: 'Bluetooth mode',
            stops: [(AppIcons.phone, 'You'), (AppIcons.phone, 'Friend')],
          ),
          _Way(
            title: 'Friend too far away',
            stops: [
              (AppIcons.phone, 'You'),
              (AppIcons.phone, 'Someone between'),
              (AppIcons.phone, 'Friend'),
            ],
          ),
          _Way(
            title: 'Somebody near you has a board',
            stops: [
              (AppIcons.phone, 'You'),
              (AppIcons.phone, 'Sam'),
              (AppIcons.loraBoard, "Sam's board"),
              (AppIcons.loraBoard, 'Their board'),
              (AppIcons.phone, 'Friend'),
            ],
          ),
          const SizedBox(height: AppSizes.gap),
          Text(
            'Your phone messages nearby LoRaChat phones directly.',
            style: text.titleMedium,
          ),
          const SizedBox(height: AppSizes.gap),
          for (final (icon, line) in [...PhoneOfferCard.points, ..._more])
            PhoneModePoint(icon: icon, text: line),
        ],
      ),
    );
  }
}

/// The way a message goes, from left to right.
class _Way extends StatelessWidget {
  const _Way({required this.title, required this.stops});
  final String title;
  final List<(IconData, String)> stops;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Card(
      color: AppColors.surface,
      margin: const EdgeInsets.only(bottom: AppSizes.gap),
      child: Padding(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: text.titleMedium),
            const SizedBox(height: AppSizes.gap),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, (icon, label)) in stops.indexed)
                  Expanded(
                    child: Column(
                      children: [
                        Row(
                          children: [
                            _line(i > 0),
                            Icon(
                              icon,
                              size: AppSizes.icon,
                              color: AppColors.accent,
                            ),
                            _line(i < stops.length - 1),
                          ],
                        ),
                        Text(
                          label,
                          textAlign: TextAlign.center,
                          style: text.labelMedium,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Half of the line between two stops.
  Widget _line(bool shown) => Expanded(
    child: Divider(
      color: shown ? AppColors.accent : AppColors.surface,
      thickness: 2,
    ),
  );
}
