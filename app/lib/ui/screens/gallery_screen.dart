import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/delivery_status_indicator.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/message_bubble.dart';
import '../widgets/scan_pulse.dart';
import '../widgets/signal_bars.dart';
import 'mood_preview_screen.dart';

/// Design review page: every state side by side, plus "play" buttons that run
/// the real transitions (UI_GUIDELINES.md §1 "build every state as a static widget first").
class GalleryScreen extends StatefulWidget {
  const GalleryScreen({super.key});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  static final _at = DateTime(2026, 11, 8, 21, 42);
  DeliveryStatus _liveA = DeliveryStatus.queued;
  DeliveryStatus _liveB = DeliveryStatus.queued;
  int _signal = 0;
  final List<Timer> _timers = [];

  static ChatMessage _msg(String text, {bool outgoing = true, int id = 1}) =>
      ChatMessage(
        msgId: id,
        text: text,
        outgoing: outgoing,
        at: _at,
        senderUserId: 1,
        senderName: outgoing ? 'You' : 'Ada',
        rssi: outgoing ? null : -91,
      );

  void _play() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    setState(() {
      _liveA = DeliveryStatus.queued;
      _liveB = DeliveryStatus.queued;
    });
    void at(int ms, VoidCallback f) => _timers.add(
      Timer(Duration(milliseconds: ms), () => mounted ? setState(f) : null),
    );
    at(900, () => _liveA = DeliveryStatus.transmitted);
    at(900, () => _liveB = DeliveryStatus.transmitted);
    at(2200, () => _liveA = DeliveryStatus.delivered);
    at(3000, () => _liveB = DeliveryStatus.failed);
  }

  @override
  void dispose() {
    for (final t in _timers) {
      t.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(0, 24, 0, 10),
      child: Text(
        s,
        style: text.titleMedium?.copyWith(color: AppColors.accent),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(AppIcons.back, size: AppSizes.icon),
        ),
        title: const Text('Design gallery'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        children: [
          heading('Mood rings'),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const MoodPreviewScreen(),
                ),
              ),
              child: const Text('See the mood rings'),
            ),
          ),
          heading('Delivery states (static)'),
          for (final s in DeliveryStatus.values) ...[
            Text(
              s.name,
              style: text.labelMedium?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 4),
            MessageBubble(
              message: _msg('Meet at the left bar'),
              status: s,
              onRetry: () {},
            ),
            const SizedBox(height: 12),
          ],
          MessageBubble(
            message: _msg('anyone near the sound desk?', outgoing: false),
            status: DeliveryStatus.delivered,
            showSender: true,
          ),
          heading('Replies and reactions'),
          MessageBubble(
            message: ChatMessage(
              msgId: 10,
              text: 'gate C, no queue',
              outgoing: false,
              at: _at,
              senderUserId: 2,
              senderName: 'Ada',
              rssi: -88,
              replyTo: 11,
              reactions: {1: 1, 3: 1, 4: 4},
            ),
            status: DeliveryStatus.delivered,
            showSender: true,
            hasQuote: true,
            quoted: _msg('anyone know where the water is?', id: 11),
            myUserId: 1,
            onReply: () {},
          ),
          const SizedBox(height: 12),
          MessageBubble(
            message: ChatMessage(
              msgId: 12,
              text: 'thanks!!',
              outgoing: true,
              at: _at,
              senderUserId: 1,
              senderName: 'You',
              status: DeliveryStatus.delivered,
              replyTo: 99,
              reactions: {2: 2},
            ),
            status: DeliveryStatus.delivered,
            hasQuote: true,
            myUserId: 1,
            onReply: () {},
          ),
          heading('Delivery transitions (live)'),
          MessageBubble(
            message: _msg('This one gets delivered', id: 2),
            status: _liveA,
          ),
          const SizedBox(height: 12),
          MessageBubble(
            message: _msg('This one fails', id: 3),
            status: _liveB,
            onRetry: _play,
          ),
          const SizedBox(height: 12),
          Center(
            child: FilledButton(
              onPressed: _play,
              child: const Text('Play transitions'),
            ),
          ),
          heading('Status indicator'),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (final s in DeliveryStatus.values)
                Container(
                  padding: const EdgeInsets.all(8),
                  color: AppColors.bubbleOutgoing,
                  child: DeliveryStatusIndicator(status: s),
                ),
            ],
          ),
          heading('Signal bars'),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [for (var i = 0; i <= 4; i++) SignalBars(level: i)],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SignalBars(level: _signal),
              const SizedBox(width: 16),
              TextButton(
                onPressed: () => setState(() => _signal = (_signal + 1) % 5),
                child: Text('Animate to ${(_signal + 1) % 5}'),
              ),
            ],
          ),
          heading('Scanning'),
          const Center(
            child: ScanPulse(
              extent: 200,
              child: MascotView(
                pose: MascotPose.searching,
                size: 88,
                wiggle: true,
              ),
            ),
          ),
          heading('Empty states'),
          for (final (pose, title, action) in const [
            (MascotPose.searching, "Let's find your radio", 'Pair board'),
            (MascotPose.searching, 'Looking for nearby boards...', 'Cancel'),
            (MascotPose.waiting, "Nobody's said anything yet", 'New message'),
            (MascotPose.lost, 'Lost the signal', 'Reconnect'),
            (MascotPose.sleepy, 'Your board needs a charge', null),
            (MascotPose.celebrating, "You're on the air", null),
          ])
            Card(
              color: AppColors.surface,
              margin: const EdgeInsets.only(bottom: 12),
              child: EmptyState(
                illustration: MascotView(pose: pose, size: 96),
                title: title,
                actionLabel: action,
                onAction: action == null ? null : () {},
              ),
            ),
        ],
      ),
    );
  }
}
