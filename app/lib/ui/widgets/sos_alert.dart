import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../geo/geo.dart';
import '../../location/location_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';

/// Full-screen red alert for someone's SOS that you haven't acknowledged.
/// It sits above every screen and buzzes until you tap "I see it" (or the
/// sender cancels). Shown by AppShell in the root overlay (DECISIONS #88).
class SosAlert extends StatefulWidget {
  const SosAlert({
    super.key,
    required this.onFind,
    required this.onMessage,
  });

  /// Opens the Find screen for this person (after acknowledging).
  final void Function(int userId) onFind;

  /// Opens the private chat with this person (after acknowledging).
  final void Function(int userId) onMessage;

  @override
  State<SosAlert> createState() => _SosAlertState();
}

class _SosAlertState extends State<SosAlert> with WidgetsBindingObserver {
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final s = WidgetsBinding.instance.lifecycleState;
    _foreground = s == null || s == AppLifecycleState.resumed;
    if (_foreground) AppHaptics.startSosAlarm();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // In the background the notification takes over the buzzing.
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      AppHaptics.startSosAlarm();
    } else {
      AppHaptics.stopSosAlarm();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppHaptics.stopSosAlarm();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final loc = context.watch<LocationService>();
    final pending = store.unacknowledgedSos;
    if (pending.isEmpty) return const SizedBox.shrink();
    final p = pending.first;
    final l = p.location;
    final text = Theme.of(context).textTheme;
    final me = loc.fix?.point;
    final there = l.point;
    final where = there == null
        ? 'Position unknown yet'
        : me == null
        ? 'Tap Find them for directions'
        : '${Geo.formatDistance(Geo.distanceM(me, there))} '
              '${Geo.compassPoint(Geo.bearingDeg(me, there))} of you';
    final more = pending.length > 1
        ? '+${pending.length - 1} more SOS waiting'
        : null;

    void acknowledge() {
      // Someone else may still need help: then it keeps buzzing.
      if (pending.length == 1) AppHaptics.stopSosAlarm();
      store.acknowledgeSos(p.message.msgId);
    }

    final peer = store.peer(p.userId);
    final cantMessage = peer == null
        ? "You can't message ${p.name} yet: their key hasn't been heard"
        : peer.blocked
        ? 'You blocked ${p.name}. Unblock them to send a message'
        : null;
    final second = OutlinedButton.styleFrom(
      foregroundColor: AppColors.onSos,
      disabledForegroundColor: AppColors.onSos.withValues(alpha: 0.5),
      side: const BorderSide(color: AppColors.onSos, width: 2),
      minimumSize: const Size.fromHeight(AppSizes.minTapTarget * 1.2),
      textStyle: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
    final type = l.sosType;
    final room = l.sosId == null
        ? null
        : store.conversation(p.conversationId)?.title;
    final icon = Icon(
      AppIcons.sosType(type),
      size: AppSizes.sosAlertIcon,
      color: AppColors.onSos,
    );
    return Semantics(
      liveRegion: true,
      scopesRoute: true,
      explicitChildNodes: true,
      label: '${p.name} needs help. $where',
      child: Material(
        color: AppColors.sosFill,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSizes.pagePadding * 1.5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Scrolls when the text is large; the buttons stay in reach.
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: AppMotion.reduced(context)
                                ? icon
                                : icon
                                      .animate(onPlay: (c) => c.repeat(reverse: true))
                                      .scale(
                                        begin: const Offset(1, 1),
                                        end: const Offset(1.15, 1.15),
                                        duration: AppMotion.sosPulse,
                                        curve: AppMotion.standard,
                                      ),
                          ),
                          const SizedBox(height: AppSizes.gapLarge * 1.5),
                          Text(
                            [
                              'SOS',
                              if (type != SosType.none) type.label.toUpperCase(),
                            ].join(' · '),
                            textAlign: TextAlign.center,
                            style: text.titleLarge?.copyWith(
                              color: AppColors.onSos,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 4,
                            ),
                          ),
                          const SizedBox(height: AppSizes.gap),
                          Text(
                            '${p.name} needs help',
                            textAlign: TextAlign.center,
                            style: text.displaySmall?.copyWith(
                              color: AppColors.onSos,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (room != null) ...[
                            const SizedBox(height: AppSizes.gap),
                            Text(
                              'Private SOS to $room',
                              textAlign: TextAlign.center,
                              style: text.bodyLarge?.copyWith(color: AppColors.onSos),
                            ),
                          ],
                          if (l.plainNote.isNotEmpty) ...[
                            const SizedBox(height: AppSizes.gapLarge),
                            Text(
                              '"${l.plainNote}"',
                              textAlign: TextAlign.center,
                              style: text.headlineSmall?.copyWith(
                                color: AppColors.onSos,
                              ),
                            ),
                          ],
                          if (l.doubtAbout(p.name) case final doubt?) ...[
                            const SizedBox(height: AppSizes.gap),
                            Text(
                              doubt,
                              textAlign: TextAlign.center,
                              style: text.bodyLarge?.copyWith(
                                color: AppColors.onSos,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                          const SizedBox(height: AppSizes.gapLarge),
                          Text(
                            where,
                            textAlign: TextAlign.center,
                            style: text.titleLarge?.copyWith(color: AppColors.onSos),
                          ),
                          const SizedBox(height: AppSizes.gap),
                          Text(
                            'Sent ${formatLocationAge(p.message.delayed ? p.message.sentAt! : p.message.at, DateTime.now())}',
                            textAlign: TextAlign.center,
                            style: text.bodyLarge?.copyWith(color: AppColors.onSos),
                          ),
                          if (more != null) ...[
                            const SizedBox(height: AppSizes.gap),
                            Text(
                              more,
                              textAlign: TextAlign.center,
                              style: text.bodyLarge?.copyWith(
                                color: AppColors.onSos,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppSizes.gapLarge),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.onSos,
                    foregroundColor: AppColors.sosFill,
                    minimumSize: const Size.fromHeight(
                      AppSizes.minTapTarget * 1.4,
                    ),
                    textStyle: text.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  icon: Icon(AppIcons.check, size: AppSizes.icon),
                  label: const Text('I see it'),
                  onPressed: acknowledge,
                ),
                const SizedBox(height: AppSizes.gapLarge),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: second,
                        icon: Icon(AppIcons.compass, size: AppSizes.icon),
                        label: const Text('Find them'),
                        onPressed: () {
                          acknowledge();
                          widget.onFind(p.userId);
                        },
                      ),
                    ),
                    const SizedBox(width: AppSizes.gap),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: second,
                        icon: Icon(AppIcons.newMessage, size: AppSizes.icon),
                        label: const Text('Message'),
                        onPressed: cantMessage != null
                            ? null
                            : () {
                                acknowledge();
                                widget.onMessage(p.userId);
                              },
                      ),
                    ),
                  ],
                ),
                if (cantMessage != null) ...[
                  const SizedBox(height: AppSizes.gap),
                  Text(
                    cantMessage,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium?.copyWith(color: AppColors.onSos),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

