import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';

/// One page of the tour: a big icon, a title, a short line and a few tips.
class TutorialPage {
  const TutorialPage({
    required this.icon,
    required this.title,
    required this.body,
    this.tips = const [],
    this.highlight = false,
  });

  final IconData icon;
  final String title;
  final String body;
  final List<(IconData, String)> tips;

  /// Draw the icon in the SOS colour (the SOS page).
  final bool highlight;
}

/// Everything a new user needs before their first show (DECISIONS #75).
List<TutorialPage> tutorialPages() => [
  TutorialPage(
    icon: AppIcons.broadcast,
    title: 'Chat when there\'s no signal',
    body:
        'LoRaChat sends your messages by radio through a small LoRa board. '
        'No internet, no SIM, no account.',
    tips: [
      (AppIcons.loraBoard, 'Your phone talks to your board over Bluetooth'),
      (AppIcons.users, 'Boards pass messages on to each other, so more boards = more reach'),
      (AppIcons.lock, 'Private chats are encrypted on your phone'),
    ],
  ),
  TutorialPage(
    icon: AppIcons.loraBoard,
    title: 'Pair your board once',
    body:
        'Open the Board tab, tap Pair board and pick yours. After that the '
        'app finds it again by itself.',
    tips: [
      (AppIcons.edit, 'Name it, like "Zoë\'s board", so friends can tell it apart'),
      (AppIcons.lock, 'Turn on a passkey so nobody else can use your board'),
      (AppIcons.battery(100), 'Charge it before the show and keep the antenna on'),
    ],
  ),
  TutorialPage(
    icon: AppIcons.chats(active: true),
    title: 'Rooms and private chats',
    body:
        '#mesh is the public room: everyone nearby can read it. Make a room '
        'with a password for your crew, or message one person privately.',
    tips: [
      (AppIcons.room, 'Rooms with a password are only readable by people who know it'),
      (AppIcons.check, 'Watch the tick: sending, sent over radio, then delivered'),
      (AppIcons.warning, 'The radio is shared and slow, so keep messages short'),
    ],
  ),
  TutorialPage(
    icon: AppIcons.qrCode,
    title: 'Check it\'s really them',
    body:
        'The People tab shows who is nearby and how strong their signal is. '
        'Scan each other\'s code once you meet up.',
    tips: [
      (AppIcons.verified, 'A verified badge means the chat is with the right person'),
      (AppIcons.keyChanged, 'You\'ll get a warning if someone\'s key changes'),
    ],
  ),
  TutorialPage(
    icon: AppIcons.map(active: true),
    title: 'Find your friends',
    body:
        'Share your live location with friends, then use Find to get an '
        'arrow and a distance to them.',
    tips: [
      (AppIcons.download, 'Save the map of the venue before you go (needs internet)'),
      (AppIcons.compass, 'Turn your phone in a circle once if the arrow looks off'),
    ],
  ),
  TutorialPage(
    icon: AppIcons.sos,
    title: 'SOS for emergencies',
    body:
        'On the Map tab, hold the SOS button for 3 seconds. Everyone nearby '
        'gets a full-screen alarm until they tap "I see it".',
    tips: [
      (AppIcons.warning, 'Only for real emergencies. It doesn\'t call 911'),
      (AppIcons.location, 'Your location is sent with it so people can find you'),
    ],
    highlight: true,
  ),
  TutorialPage(
    icon: AppIcons.info,
    title: 'Good to know',
    body: 'A few things that keep it working all night.',
    tips: [
      (AppIcons.notification, 'Allow notifications so you feel new messages in your pocket'),
      (AppIcons.bluetooth, 'Leave Bluetooth on and don\'t swipe the app away'),
      (AppIcons.timer, 'Messages can take a few seconds. Missed ones wait on your board'),
      (AppIcons.info, 'Replay this tour any time in Settings'),
    ],
  ),
];

/// First-run tour. [onDone] runs after the last page or Skip; [doneLabel] is
/// the last button's text ("Pick your name" on first run, "Done" from Settings).
class TutorialScreen extends StatefulWidget {
  const TutorialScreen({
    super.key,
    required this.onDone,
    this.doneLabel = 'Pick your name',
  });

  final VoidCallback onDone;
  final String doneLabel;

  @override
  State<TutorialScreen> createState() => _TutorialScreenState();
}

class _TutorialScreenState extends State<TutorialScreen> {
  final _pages = tutorialPages();
  final _controller = PageController();
  int _index = 0;

  bool get _last => _index == _pages.length - 1;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _go(int i) {
    if (AppMotion.reduced(context)) {
      _controller.jumpToPage(i);
    } else {
      _controller.animateToPage(
        i,
        duration: AppMotion.slow,
        curve: AppMotion.standard,
      );
    }
  }

  void _next() {
    if (_last) {
      AppHaptics.connected();
      widget.onDone();
    } else {
      _go(_index + 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.all(AppSizes.gap),
                child: Visibility(
                  visible: !_last,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: TextButton(
                    onPressed: widget.onDone,
                    child: const Text('Skip'),
                  ),
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: _pages.length,
                onPageChanged: (i) {
                  AppHaptics.selection();
                  setState(() => _index = i);
                },
                itemBuilder: (_, i) => _PageBody(page: _pages[i]),
              ),
            ),
            _Dots(count: _pages.length, index: _index),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pagePadding,
                AppSizes.gapLarge,
                AppSizes.pagePadding,
                AppSizes.gapLarge,
              ),
              child: Row(
                children: [
                  if (_index > 0)
                    TextButton(
                      onPressed: () => _go(_index - 1),
                      child: const Text('Back'),
                    ),
                  const Spacer(),
                  FilledButton(
                    onPressed: _next,
                    child: Text(_last ? widget.doneLabel : 'Next'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PageBody extends StatelessWidget {
  const _PageBody({required this.page});

  final TutorialPage page;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final tint = page.highlight ? AppColors.sos : AppColors.accent;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSizes.pagePadding + 8,
      ),
      child: Column(
        children: [
          const SizedBox(height: AppSizes.gapLarge),
          Container(
            width: AppSizes.mascot,
            height: AppSizes.mascot,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: page.highlight ? AppColors.sosSurface : AppColors.accentMuted,
            ),
            child: Icon(page.icon, size: AppSizes.tutorialIcon, color: tint),
          ),
          const SizedBox(height: 28),
          Text(page.title, textAlign: TextAlign.center, style: text.titleLarge),
          const SizedBox(height: AppSizes.gap),
          Text(
            page.body,
            textAlign: TextAlign.center,
            style: text.bodyLarge?.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 24),
          for (final (icon, tip) in page.tips)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSizes.gapLarge),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: AppSizes.icon, color: tint),
                  const SizedBox(width: AppSizes.gapLarge),
                  Expanded(child: Text(tip, style: text.bodyMedium)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.index});

  final int count;
  final int index;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Page ${index + 1} of $count',
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: AppMotion.adaptive(context),
              curve: AppMotion.standard,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              width: i == index ? AppSizes.dotActive : AppSizes.dot,
              height: AppSizes.dot,
              decoration: BoxDecoration(
                color: i == index ? AppColors.accent : AppColors.outline,
                borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
              ),
            ),
        ],
      ),
    );
  }
}
