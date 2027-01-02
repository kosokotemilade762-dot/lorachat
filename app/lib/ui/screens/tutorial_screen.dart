import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';

/// One page of the first-run tutorial.
class TutorialPage {
  TutorialPage({
    required this.icon,
    required this.title,
    required this.lines,
    this.steps = const [],
    this.flow = false,
  });

  final IconData icon;
  final String title;

  /// Short paragraphs.
  final List<String> lines;

  /// Numbered steps shown under the paragraphs.
  final List<String> steps;

  /// Show the phone → Bluetooth → board → radio → board picture.
  final bool flow;
}

/// First-run tutorial (owner request 2026-12-16): shown once, before the
/// nickname screen, so someone who has never seen the app knows how it works.
/// Settings → Help → "Replay the intro" shows it again ([replay] = true).
/// Keep it in step with [HowItWorksScreen] when features change.
class TutorialScreen extends StatefulWidget {
  const TutorialScreen({super.key, this.replay = false});

  /// Opened from Settings: closing it goes back instead of starting setup.
  final bool replay;

  static List<TutorialPage> get pages => [
    TutorialPage(
      icon: AppIcons.broadcast,
      title: 'Chat with no signal',
      lines: [
        'LoRaChat sends messages between people nearby when there is no mobile '
            'signal, WiFi or internet: at a concert, a festival, a hike.',
        'No account and no phone number. It even works in airplane mode, as '
            'long as Bluetooth is on. With internet, friends far away get '
            'your messages too.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.loraBoard,
      title: 'Your phone + your board',
      flow: true,
      lines: [
        'The board is a small radio box. Your phone talks to it over '
            'Bluetooth, and boards talk to each other by radio.',
        'Messages can hop from board to board, so people further away can '
            'still get them. Everyone you want to reach needs a board.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.bluetooth,
      title: 'Get connected',
      lines: ['It takes three taps:'],
      steps: [
        'Switch your board on and keep it close, with its antenna attached.',
        'Keep the random name or type your own, then tap Find my board. '
            'Allow Bluetooth when asked.',
        'Tap your board in the list. Then pick someone nearby to write to, or '
            'make a group.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.room,
      title: 'Chats, people and rooms',
      lines: [
        'There is no public chat: you write to a person or to a group. Only an '
            'SOS goes to everyone nearby.',
        'People shows who your board has heard. Tap someone to send a private '
            'direct message that only they can read.',
        'For a private group, create a room with a password. To invite '
            'someone, open the room and show them its QR code.',
        'Keep messages short, about 140 letters. Short messages travel '
            'faster and leave room for everyone else.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.check,
      title: 'Ticks and times',
      lines: [
        'The little arrow under your message shows how far it got: waiting '
            'for your board, your board has it, sent over the air. A check '
            'mark means delivered.',
        'In rooms, "heard by N" counts the people nearby who confirmed it.',
        'Under every message you get, you see when it was sent and when it '
            'arrived, for example "sent 9:41 PM · received 9:43 PM". If it '
            'arrived more than 2 minutes late it says "delayed" in amber.',
        'If a message fails, tap it to send again. Direct messages also retry '
            'by themselves when that person is heard again.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.image,
      title: 'Photos',
      lines: [
        'In a direct message, a friend close by gets your full photo over '
            'Bluetooth.',
        'Farther away they get a tiny thumbnail, about 64 pixels across. That '
            'is all that fits through a radio. The photo follows once you are '
            'close.',
        'People who get one see "Tap to load". Nothing is sent until they '
            'tap, so thumbnails never use airtime on their own.',
        'Loading takes anywhere from a few seconds to under a minute. If it '
            'says "Incomplete", tap it to try again.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.profile,
      title: 'You and your friends',
      lines: [
        'Settings → My profile: build an avatar, pick a picture and write a '
            'short bio.',
        'When you meet a friend, scan each other\'s QR code (People tab). '
            'Then you both know it is really them, and only then do you get '
            'each other\'s picture and bio.',
        'Press and hold a chat or a message to see what you can do with it.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.warning,
      title: 'Urgent, SOS and Find',
      lines: [
        'Hold the Send button for effects, or to send as urgent. Urgent rings '
            'their phone every 30 seconds until they open it.',
        'Hold SOS on the map for 3 seconds to alert everyone nearby. A group '
            'chat has its own SOS, only for its members.',
        'Share your location with a chat, see friends on the map, and use '
            'Find for a compass arrow that points to them.',
      ],
    ),
    TutorialPage(
      icon: AppIcons.info,
      title: 'Good to know',
      lines: [
        'Range: a clear line of sight reaches furthest. Crowds, walls and '
            'keeping the board in a bag cut it down. Hold it up high.',
        'Everyone shares one radio channel. In a big crowd, short texts and '
            'few thumbnails keep it working for everybody.',
        'All boards must use the same air rate (Board tab, under Advanced) '
            'or they cannot hear each other. The default is fine.',
        'Keep Bluetooth on. If the phone drops the board, the app reconnects '
            'by itself, and the board keeps messages for up to an hour.',
        'Messages are encrypted on your phone. Boards only pass on scrambled '
            'data. You can read this again any time in Settings → Help.',
      ],
    ),
  ];

  @override
  State<TutorialScreen> createState() => _TutorialScreenState();
}

class _TutorialScreenState extends State<TutorialScreen> {
  final _controller = PageController();
  int _page = 0;

  static int get _last => TutorialScreen.pages.length - 1;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _go(int page) {
    AppHaptics.selection();
    _controller.animateToPage(
      page,
      duration: AppMotion.adaptive(context),
      curve: AppMotion.standard,
    );
  }

  Future<void> _finish() async {
    AppHaptics.connected();
    if (widget.replay) {
      Navigator.of(context).pop();
    } else {
      // The app rebuilds into the nickname screen.
      await context.read<AppSettings>().markTutorialSeen();
    }
  }

  @override
  Widget build(BuildContext context) {
    final atEnd = _page == _last;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                height: AppSizes.minTapTarget,
                child: atEnd
                    ? null
                    : TextButton(
                        onPressed: _finish,
                        child: Text(widget.replay ? 'Close' : 'Skip'),
                      ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: TutorialScreen.pages.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (_, i) => _PageView(page: TutorialScreen.pages[i]),
              ),
            ),
            Semantics(
              label: 'Page ${_page + 1} of ${TutorialScreen.pages.length}',
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSizes.gap),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < TutorialScreen.pages.length; i++)
                        AnimatedContainer(
                          duration: AppMotion.adaptive(context),
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          width: i == _page ? 20 : 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: i == _page
                                ? AppColors.accent
                                : AppColors.outline,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pagePadding,
                0,
                AppSizes.pagePadding,
                AppSizes.pagePadding,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 96,
                    height: AppSizes.minTapTarget,
                    child: _page == 0
                        ? null
                        : TextButton(
                            onPressed: () => _go(_page - 1),
                            child: const Text('Back'),
                          ),
                  ),
                  const Spacer(),
                  SizedBox(
                    height: AppSizes.minTapTarget,
                    child: FilledButton(
                      onPressed: atEnd ? _finish : () => _go(_page + 1),
                      child: Text(
                        atEnd
                            ? (widget.replay ? 'Done' : 'Get started')
                            : 'Next',
                      ),
                    ),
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

class _PageView extends StatelessWidget {
  const _PageView({required this.page});
  final TutorialPage page;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSizes.pagePadding + 8,
        vertical: AppSizes.gap,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: AppColors.surfaceRaised,
                shape: BoxShape.circle,
              ),
              child: Icon(page.icon, size: 44, color: AppColors.accent),
            ),
          ),
          const SizedBox(height: 24),
          Text(page.title, style: text.headlineSmall),
          const SizedBox(height: AppSizes.gapLarge),
          if (page.flow) ...[const _FlowPicture(), const SizedBox(height: 20)],
          for (final line in page.lines) ...[
            Text(
              line,
              style: text.bodyLarge?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSizes.gapLarge),
          ],
          for (var i = 0; i < page.steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSizes.gapLarge),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.accent,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '${i + 1}',
                      style: text.labelLarge?.copyWith(
                        color: AppColors.textOnAccent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      page.steps[i],
                      style: text.bodyLarge?.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Your phone → Bluetooth → your board → radio → their board.
class _FlowPicture extends StatelessWidget {
  const _FlowPicture();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget node(IconData icon, String label) => Expanded(
      child: Column(
        children: [
          Icon(icon, size: AppSizes.icon + 8, color: AppColors.textPrimary),
          const SizedBox(height: 4),
          Text(
            label,
            textAlign: TextAlign.center,
            style: text.labelMedium?.copyWith(color: AppColors.textSecondary),
          ),
        ],
      ),
    );
    Widget arrow(String label) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The "back" chevron, mirrored, points forward.
        Transform.flip(
          flipX: true,
          child: Icon(AppIcons.back, size: 16, color: AppColors.accent),
        ),
        Text(
          label,
          style: text.labelSmall?.copyWith(color: AppColors.accent),
        ),
      ],
    );
    return Semantics(
      label: 'Your phone, Bluetooth, your board, radio, their board',
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppSizes.radius),
            border: Border.all(color: AppColors.outline),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              node(AppIcons.user, 'Your phone'),
              arrow('Bluetooth'),
              node(AppIcons.loraBoard, 'Your board'),
              arrow('Radio'),
              node(AppIcons.loraBoard, 'Their board'),
            ],
          ),
        ),
      ),
    );
  }
}
