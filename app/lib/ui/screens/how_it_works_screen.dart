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
        'No account needed. Without mobile signal or internet it works just '
            'the same, also in airplane mode, as long as Bluetooth is on.',
      ],
    ),
    (
      AppIcons.bluetooth,
      'Getting started',
      [
        'Keep the random name or type your own, tap Find my board, then tap '
            'your board. Then pick someone nearby to write to, or make a group.',
        'The bar at the top always shows whether your board is connected.',
      ],
    ),
    (
      AppIcons.internet,
      'Internet',
      [
        'When your phone has internet, your messages go that way too. So '
            'friends at home get them, and you can chat without a board.',
        '"On the internet" under a message means it waits there for them, for '
            'a day at most. "Delivered" means their phone has it.',
        'The public relays in between can\'t read your messages or see who '
            'they are for. They do see your IP address and when you send.',
        'If you have a board too, your phone passes messages of your groups '
            'to friends nearby without signal, and theirs back. "Through Ada" '
            'in a chat means Ada\'s phone does that for you.',
        'Never on the internet: the SOS to everyone, photos, live locations '
            'and chats with disappearing messages. Turn it off in Settings, or '
            'for one group in Chat options: Radio only.',
      ],
    ),
    (
      AppIcons.room,
      'Private rooms',
      [
        'Create a room with a name and password. Only people with the '
            'password can read it.',
        'To invite someone, open the room and tap the QR button. They tap '
            'Scan invite and point their camera at your screen. They can also '
            'read the last 6 hours.',
        'There is no public chat. The only thing everyone nearby gets is an '
            'SOS.',
        'Messages from rooms you are not in are never shown, but your board '
            'still passes them on for others.',
      ],
    ),
    (
      AppIcons.user,
      'Direct messages and photos',
      [
        'Open someone in People to message them privately.',
        'In a direct message, the photo button sends a small preview. The '
            'full photo goes from phone to phone, once you are close together.',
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
        'In rooms, "heard by N" tells you how many people nearby '
            'confirmed it.',
        'Every message shows when it was sent and when you got it. If it '
            'arrived more than 2 minutes late, it says "delayed · sent 9:41 PM" '
            'in amber.',
        'If a direct message fails, the app retries by itself as soon as it '
            'hears that person again.',
      ],
    ),
    (
      AppIcons.search,
      'Tidy your inbox',
      [
        'Press and hold a chat to pin it to the top, mute it, put it in a '
            'folder or change its style. Search at the top finds people, rooms '
            'and message text.',
        'In someone\'s profile you can give them your own name for them, or '
            'block them. Only you see that. An SOS from a blocked person still '
            'shows, because it could be real.',
        'Press and hold a message to delete it. That is only on your phone: '
            'others keep their copy.',
      ],
    ),
    (
      AppIcons.profile,
      'Profiles',
      [
        'Settings → My profile: build an avatar, choose a picture and write a '
            'bio. Only people who scanned your QR code get them, so scan each '
            'other when you meet.',
        'Tap a name or picture to see someone\'s profile and all the photos '
            'you sent each other.',
        'If a photo of your code gets around, use Reset my QR code under My '
            'code.',
      ],
    ),
    (
      AppIcons.party,
      'Effects, pins, polls and timers',
      [
        'Press and hold Send to add an effect, like slam, confetti or hidden '
            'until tapped.',
        'Press and hold a message and tap Pin: everyone in the chat sees it at '
            'the top.',
        'In a group chat, the bar chart button sends a poll. It counts the '
            'votes your phone has heard, so two phones can differ a little '
            'until the poll is closed.',
        'Chat options → Disappearing messages: new messages go away some time '
            'after each person reads them. People can still take screenshots.',
        'Everyone in a chat needs this version of the app. Older versions '
            'don\'t show messages with an effect or timer, pins or polls.',
      ],
    ),
    (
      AppIcons.warning,
      'Urgent messages',
      [
        'Press and hold the Send button and tap Urgent. The message gets '
            'an amber border and an "Urgent" tag.',
        'Their phone rings and vibrates, shows it on the lock screen, and '
            'repeats every 30 seconds until they open the chat (for up to '
            '10 minutes).',
        'Each person can send one urgent alert every 10 minutes; more arrive '
            'as normal messages. Urgent works in direct messages and private '
            'rooms.',
      ],
    ),
    (
      AppIcons.timer,
      'Missed messages',
      [
        'Were you away? When someone from your group comes within Bluetooth '
            'range, their phone gives yours what you missed in the last 6 '
            'hours, up to 60 messages. It happens by itself, with one quiet '
            'notification.',
        'Nobody close by? A line in the group offers "Get the last 5". It '
            'asks over LoRa, only when you tap it.',
        'Chats with disappearing messages are left out of both.',
        'If a direct message can\'t get through, other boards that heard it '
            'keep a locked copy for up to 30 minutes and try again when they '
            'hear your friend\'s board. That needs a third board nearby.',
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
        'With the screen off: Android keeps the board connected and shows a '
            'small notification (Settings → Notifications). An iPhone '
            'reconnects when the board is near again. Neither works after '
            'you swipe LoRaChat away.',
      ],
    ),
    (
      AppIcons.bluetooth,
      'Bluetooth mode',
      [
        'Is your board off or empty? After about 30 seconds LoRaChat asks if '
            'you want Bluetooth mode. Your phone then messages LoRaChat '
            'phones near you directly, in the same chats.',
        'Each hop is short, but messages can go on through other LoRaChat '
            'phones in between. LoRaChat has to stay open. Friends with '
            'a working board can still get your messages when they are near.',
        'If somebody near you has a working board, your messages also go out '
            'over LoRa through it. They can\'t read your private messages. To '
            'stop your own phone helping others: Settings → Help nearby '
            'phones reach LoRa.',
        '"Carried by 2 phones" under a private message means it hasn\'t '
            'arrived, but phones that were near you keep a locked copy for a '
            'day and pass it on when they can.',
        'When your board is back, LoRaChat goes back to it by itself.',
        'An SOS never waits for that question: it goes to phones near you '
            'right away, and over LoRa as soon as your board is back.',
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
        'Mark places for a group, like the bathrooms or where you parked: '
            'hold a spot on the street map, or tap Places. Everyone in the '
            'group sees them until somebody removes them, and anyone can.',
        'A meet-up is a place with a time: the group gets a notification, and '
            'a reminder 10 minutes before, unless it is sooner than that. '
            'Muted chats get neither. On Android the reminder can be some '
            'minutes late while LoRaChat is closed.',
        'Hold SOS on the map for 3 seconds to alert everyone nearby. It goes '
            'out at once; then you can say what kind of help you need.',
        'For help from your friends only: open the group chat, Chat options, '
            'SOS to this group. You see who has seen it.',
        'An SOS covers the whole screen and buzzes until "I see it" is tapped, '
            'also in muted chats. Android 14 and newer may ask you to allow '
            'that in Settings → Notifications. An iPhone can\'t be covered '
            'while it is locked: it gets repeated notifications instead.',
        'If an SOS says "not confirmed", LoRaChat can\'t prove who sent it. '
            'Take it seriously, but it may not be the person it names.',
        'The map works offline for areas you save with the download button.',
      ],
    ),
    (
      AppIcons.advanced,
      'Your board',
      [
        'Board tab: battery level, connection and the board\'s name. Under Advanced: hops, air '
            'rate, transmit power, and how much the board has sent.',
        'Lower transmit power saves battery but reaches less far. Every board '
            'must use the same air rate to hear each other.',
      ],
    ),
    (
      AppIcons.download,
      'Home Screen widgets',
      [
        'Android: Settings → Home Screen widgets. Choose unread messages, '
            'board status, pinned chats or an SOS shortcut.',
        'Widgets show what the app last knew, with the time. They show names '
            'and counts, and message text only if you turn that on.',
      ],
    ),
    (
      AppIcons.lock,
      'Privacy',
      [
        'Messages are encrypted on your phone. Boards only pass on scrambled '
            'data and never see what you write.',
        'Direct messages are always from who they say. In groups '
            'someone else in there could use a friend\'s name. If something '
            'seems off, ask them in a direct message.',
        'There are no accounts and no tracking. Your chats stay on your '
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
