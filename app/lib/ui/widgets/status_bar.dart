import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../link/node_link.dart';
import '../../link/phone_offer.dart';
import '../../link/switchable_node_link.dart';
import '../../location/location_service.dart';
import '../../net/internet_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import 'signal_bars.dart';

/// Compact, always-visible connection bar: board, LoRa signal (+ how long ago a
/// packet was heard), board battery (UI_GUIDELINES.md "Context").
class StatusBar extends StatefulWidget {
  const StatusBar({super.key});

  @override
  State<StatusBar> createState() => _StatusBarState();
}

class _StatusBarState extends State<StatusBar> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // "heard 12s ago" and signal staleness need a clock tick.
    _tick = Timer.periodic(AppMotion.uiTick, (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final link = context.watch<NodeLink>();
    final text = Theme.of(context).textTheme;
    final now = link.now();
    final state = link.state;
    final connected = state == LinkState.connected;
    final online = context.watch<InternetLink?>()?.online ?? false;

    final phones = phoneLinkOf(link);
    final bridge = phones?.loraVia;
    final via = bridge == null
        ? null
        : context.read<ChatStore?>()?.peer(bridge)?.displayName ?? 'a friend';
    final (IconData btIcon, Color btColor, String label) = switch (state) {
      LinkState.connected when phones != null => (
        AppIcons.bluetoothConnected,
        AppColors.accent,
        via == null
            ? 'Bluetooth mode · ${phonesNearby(phones.nearby)}'
            : '${phonesNearby(phones.nearby)} · LoRa through $via',
      ),
      LinkState.scanning when phones != null => (
        AppIcons.bluetooth,
        AppColors.textSecondary,
        'Bluetooth mode · looking…',
      ),
      LinkState.connected => (
        AppIcons.bluetoothConnected,
        AppColors.accent,
        (link.nodeName ?? '').isNotEmpty
            ? link.nodeName!
            : 'Board ${hex4(link.nodeInfo?.nodeId ?? 0)}',
      ),
      LinkState.scanning => (
        AppIcons.bluetooth,
        AppColors.textSecondary,
        'Scanning…',
      ),
      LinkState.connecting => (
        AppIcons.bluetooth,
        AppColors.textSecondary,
        'Connecting…',
      ),
      LinkState.reconnecting when link.boardNotFound => (
        AppIcons.bluetoothOff,
        AppColors.error,
        'Board not found',
      ),
      LinkState.reconnecting => (
        AppIcons.bluetooth,
        AppColors.warning,
        'Reconnecting…',
      ),
      LinkState.lost => (AppIcons.bluetoothOff, AppColors.error, 'Signal lost'),
      LinkState.idle when online => (
        AppIcons.internet,
        AppColors.accent,
        'No board · internet',
      ),
      LinkState.idle => (
        AppIcons.bluetoothOff,
        AppColors.textSecondary,
        'No board',
      ),
    };

    final level = connected
        ? rssiLevel(link.lastRssi, link.lastHeardAt, now)
        : 0;
    final heard = link.lastHeardAt;
    final ago = connected && heard != null
        ? formatAgo(now.difference(heard))
        : '—';
    final pct = connected ? batteryPercent(link.batteryMv) : null;
    // Always visible while you share your live location (DECISIONS #83).
    LiveShare? live;
    try {
      live = context.watch<LocationService>().live;
    } on ProviderNotFoundException {
      live = null; // screens tested without location
    }
    // The board is gone and you said "Not now": the way in stays here.
    final offer = context.watch<PhoneOffer?>();
    final offered = offer != null && offer.declined;
    final roomy = offered || phones != null;
    final low = pct != null && pct < lowBatteryPercent;

    return Semantics(
      container: true,
      label: 'Connection status',
      child: Container(
        height: offered ? AppSizes.minTapTarget : AppSizes.statusBarHeight,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border(bottom: BorderSide(color: AppColors.outline)),
        ),
        child: Row(
          children: [
            Icon(btIcon, size: AppSizes.iconDense, color: btColor),
            const SizedBox(width: 6),
            Flexible(
              // Without signal and battery there's room for the whole text.
              fit: roomy ? FlexFit.tight : FlexFit.loose,
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge?.copyWith(
                  fontSize: 15,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            if (link.isDemo) ...[const SizedBox(width: 6), const _DemoPill()],
            if (online && state != LinkState.idle && !link.isDemo) ...[
              const SizedBox(width: 8),
              Semantics(
                label: 'Internet too',
                child: Icon(
                  AppIcons.internet,
                  size: AppSizes.iconDense,
                  color: AppColors.accent,
                ),
              ),
            ],
            if (live != null) ...[
              const SizedBox(width: 8),
              Semantics(
                label: live.untilStopped
                    ? 'Sharing your live location until you stop it'
                    : 'Sharing your live location',
                child: Icon(
                  AppIcons.liveLocation,
                  size: AppSizes.iconDense,
                  color: AppColors.accent,
                ),
              ),
            ],
            if (!roomy) const Spacer(),
            if (offered)
              TextButton(
                onPressed: () {
                  AppHaptics.selection();
                  offer.use();
                },
                child: const Text('Use Bluetooth'),
              ),
            // Signal and battery are the board's: nothing to show without it.
            if (!roomy) ...[
              Semantics(
                label: heard == null
                    ? 'No packets heard yet'
                    : 'Last packet $ago ago',
                child: Row(
                  children: [
                    SignalBars(level: level),
                    const SizedBox(width: 6),
                    Text(
                      ago,
                      style: text.labelMedium?.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Semantics(
                label: pct == null
                    ? 'Board battery unknown'
                    : 'Board battery $pct percent',
                child: Row(
                  children: [
                    Icon(
                      AppIcons.battery(pct),
                      size: AppSizes.iconDense,
                      color: low
                          ? AppColors.error
                          : (pct == null
                                ? AppColors.textSecondary
                                : AppColors.textPrimary),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      pct == null ? '--' : '$pct%',
                      style: text.labelMedium?.copyWith(
                        color: low ? AppColors.error : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DemoPill extends StatelessWidget {
  const _DemoPill();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: AppColors.accentMuted,
      borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
    ),
    child: Text(
      'DEMO',
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: AppColors.accent,
        fontSize: 11,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}
