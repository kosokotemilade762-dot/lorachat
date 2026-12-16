import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';

/// Settings → Help → How LoRaChat works: every feature in plain words.
/// Keep it in step with the app when features change.
class HowItWorksScreen extends StatelessWidget {
  const HowItWorksScreen({super.key});

  static List<(IconData, String, List<String>)> get topics => [
    (
      AppIcons.loraBoard,
      'The basics',
      [
        'Your phone talks to your LoRaChat board over Bluetooth. Boards pass '
            'messages to each other by radio, hopping from board to board.',
        'No internet, mobile signal or account needed. It works in airplane '
            'mode as long as Bluetooth is on.',
      ],
    ),
    (
      AppIcons.bluetooth,
      'Getting started',
      [
        'Keep the random name or type your own, tap Find my board, then tap '
            'your board. You land in #mesh, the open chat for everyone nearby.',
        'The bar at the top always shows whether your board is connected.',
      ],
    ),
    (
      AppIcons.room,
      'Private rooms',
      [
        'Create a room with a name and password. Only people with the '
            'password can read it.',
        'To invite someone, open the room and tap the QR button. They tap '
            'Scan invite and point their camera at your screen.',
        'Messages from rooms you are not in are never shown, but your board '
            'still passes them on for others.',
      ],
    ),
    (
      AppIcons.user,
      'Direct messages and photos',
      [
        'Open someone in People to message them privately.',
        'In a direct message, the photo button sends a small thumbnail. It '
            'takes a few packets, so it arrives a little slower than text.',
      ],
    ),
    (
      AppIcons.check,
      'Ticks and times',
      [
        'The little arrow under your message grows as it goes: small = '
            'waiting for your board, medium = your board has it, full size = '
            'sent over the air. A check mark means delivered (direct '
            'messages). A retry icon means it didn\'t get through: tap to '
            'send again.',
        'In rooms and #mesh, "heard by N" tells you how many people nearby '
            'confirmed it.',
        'Every message shows when it was sent and when you got it. If it '
            'arrived more than 2 minutes late, it says "delayed · sent 9:41 PM" '
            'in amber.',
        'If a direct message fails, the app retries by itself as soon as it '
            'hears that person again.',
      ],
    ),
    (
      AppIcons.warning,
      'Urgent messages',
      [
        'Press and hold the Send button to send a message as urgent. It gets '
            'an amber border and an "Urgent" tag.',
        'Their phone rings and vibrates, shows it on the lock screen, and '
            'repeats every 30 seconds until they open the chat (for up to '
            '10 minutes).',
        'Each person can send one urgent alert every 10 minutes; more arrive '
            'as normal messages. Urgent works in direct messages and private '
            'rooms, not in #mesh.',
      ],
    ),
    (
      AppIcons.bluetoothOff,
      'When Bluetooth drops',
      [
        'While your phone is away, your board keeps the messages it hears '
            '(up to an hour) and hands them over when you reconnect.',
        'The app reconnects by itself: when you come back in range, open the '
            'app, or turn Bluetooth back on. If it can\'t find the board, tap '
            'Try now.',
      ],
    ),
    (
      AppIcons.sos,
      'Map, Find and SOS',
      [
        'Share your location with a chat: a one-time pin, live for an hour, '
            'or live until you stop it. A live-location icon in the top bar shows while '
            'you are sharing live. See friends on the map and use Find for a '
            'compass arrow and distance to them.',
        'Hold SOS for 3 seconds to alert everyone nearby.',
        'The map works offline for areas you save with the download button. '
            'That download is the only time LoRaChat uses the internet.',
      ],
    ),
    (
      AppIcons.advanced,
      'Your board',
      [
        'Board tab: battery level and connection. Under Advanced: hops, air '
            'rate, transmit power, and how much the board has sent.',
        'Lower transmit power saves battery but reaches less far. Every board '
            'must use the same air rate to hear each other.',
      ],
    ),
    (
      AppIcons.lock,
      'Privacy',
      [
        'Messages are encrypted on your phone. Boards only pass on scrambled '
            'data and never see what you write.',
        'There are no servers, accounts or tracking. Your chats stay on your '
            'phone, in an encrypted database.',
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('How LoRaChat works')),
      body: ListView(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        children: [
          for (final (icon, title, lines) in topics) ...[
            Card(
              color: AppColors.surface,
              child: Padding(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          icon,
                          size: AppSizes.icon,
                          color: AppColors.accent,
                        ),
                        const SizedBox(width: AppSizes.gap),
                        Expanded(child: Text(title, style: text.titleMedium)),
                      ],
                    ),
                    for (final line in lines) ...[
                      const SizedBox(height: AppSizes.gap),
                      Text(line, style: text.bodyMedium),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSizes.gap),
          ],
        ],
      ),
    );
  }
}
