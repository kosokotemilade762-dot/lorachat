import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/scan_pulse.dart';
import '../widgets/signal_bars.dart';
import '../widgets/snap_in.dart';
import 'radio_test_screen.dart';

/// Pairing flow and connected-board details.
class BoardScreen extends StatelessWidget {
  const BoardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final link = context.watch<NodeLink>();
    return switch (link.state) {
      LinkState.idle => Center(
        child: EmptyState(
          illustration: MascotView(
            pose: link.notice == null ? MascotPose.searching : MascotPose.lost,
          ),
          // e.g. "Bluetooth is off" after a failed scan (BleNodeLink).
          title: link.notice ?? "Let's find your radio",
          actionLabel: link.notice == null ? 'Pair board' : 'Try again',
          onAction: link.startScan,
        ),
      ),
      LinkState.scanning || LinkState.connecting => _Scanning(link: link),
      LinkState.lost => Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.lost),
          title: link.notice ?? 'Lost the signal',
          actionLabel: 'Reconnect',
          onAction: () => link.connect(link.board!),
        ),
      ),
      LinkState.connected => _Connected(link: link),
    };
  }
}

class _Scanning extends StatelessWidget {
  const _Scanning({required this.link});
  final NodeLink link;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final connecting = link.state == LinkState.connecting;
    return ListView(
      padding: const EdgeInsets.all(AppSizes.pagePadding),
      children: [
        Center(
          child: ScanPulse(
            child: MascotView(
              pose: MascotPose.searching,
              size: 112,
              wiggle: !connecting,
            ),
          ),
        ),
        Text(
          connecting ? 'Connecting…' : 'Looking for nearby boards...',
          textAlign: TextAlign.center,
          style: text.titleLarge,
        ),
        const SizedBox(height: AppSizes.gapLarge),
        if (!connecting)
          for (final b in link.discovered)
            Card(
              color: AppColors.surfaceRaised,
              margin: const EdgeInsets.only(bottom: AppSizes.gap),
              child: ListTile(
                minTileHeight: 64,
                leading: Icon(
                  AppIcons.loraBoard,
                  size: AppSizes.icon,
                  color: AppColors.accent,
                ),
                title: Text(b.name, style: text.titleMedium),
                subtitle: Text(
                  'Bluetooth ${b.rssi} dBm',
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                trailing: Text(
                  'Connect',
                  style: text.labelLarge?.copyWith(color: AppColors.accent),
                ),
                onTap: () => link.connect(b),
              ),
            ),
        const SizedBox(height: AppSizes.gap),
        Center(
          child: TextButton(
            onPressed: connecting ? link.disconnect : link.stopScan,
            child: const Text('Cancel'),
          ),
        ),
      ],
    );
  }
}

class _Connected extends StatelessWidget {
  const _Connected({required this.link});
  final NodeLink link;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final info = link.nodeInfo;
    final pct = batteryPercent(link.batteryMv);
    final low = pct != null && pct < lowBatteryPercent;
    final now = link.now();
    final heard = link.lastHeardAt;

    Widget row(String label, Widget value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: text.bodyLarge?.copyWith(color: AppColors.textSecondary),
            ),
          ),
          value,
        ],
      ),
    );
    Text v(String s) => Text(s, style: text.bodyLarge);

    return ListView(
      padding: const EdgeInsets.all(AppSizes.pagePadding),
      children: [
        if (low)
          Card(
            color: AppColors.surfaceRaised,
            child: const EmptyState(
              compact: true,
              illustration: MascotView(pose: MascotPose.sleepy, size: 80),
              title: 'Your board needs a charge',
            ),
          ),
        const SizedBox(height: AppSizes.gap),
        Center(
          child: SnapIn(
            child: Container(
              width: 112,
              height: 112,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.accentMuted,
                border: Border.all(color: AppColors.accent, width: 2),
              ),
              child: Icon(
                AppIcons.loraBoard,
                size: 56,
                color: AppColors.accent,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        Text(
          link.board?.name ?? 'Board',
          textAlign: TextAlign.center,
          style: text.titleLarge,
        ),
        Text(
          link.isDemo ? 'Demo board (simulated, no radio)' : 'Connected',
          textAlign: TextAlign.center,
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        Card(
          color: AppColors.surface,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSizes.pagePadding,
              vertical: 4,
            ),
            child: Column(
              children: [
                row('Node ID', v(info == null ? '…' : hex4(info.nodeId))),
                row(
                  'LoRa signal',
                  Row(
                    children: [
                      SignalBars(level: rssiLevel(link.lastRssi, heard, now)),
                      const SizedBox(width: AppSizes.gap),
                      v(
                        heard == null
                            ? 'nothing heard yet'
                            : '${link.lastRssi} dBm · ${formatAgo(now.difference(heard))} ago',
                      ),
                    ],
                  ),
                ),
                row(
                  'Battery',
                  Row(
                    children: [
                      Icon(
                        AppIcons.battery(pct),
                        size: AppSizes.icon,
                        color: low ? AppColors.error : AppColors.textPrimary,
                      ),
                      const SizedBox(width: 6),
                      v(
                        pct == null
                            ? 'unknown'
                            : '$pct% · ${link.batteryMv} mV',
                      ),
                    ],
                  ),
                ),
                row('Hops (TTL)', v(info == null ? '…' : '${info.defaultTtl}')),
                row('Firmware', v(info?.fwVersion ?? '…')),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        Center(
          child: OutlinedButton.icon(
            icon: Icon(AppIcons.broadcast, size: AppSizes.icon),
            label: const Text('Radio test'),
            onPressed: () => Navigator.of(
              context,
            ).push(slideRoute<void>(const RadioTestScreen())),
          ),
        ),
        const SizedBox(height: AppSizes.gap),
        Center(
          child: OutlinedButton.icon(
            icon: Icon(AppIcons.user, size: AppSizes.icon),
            label: const Text('Announce now'),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              final sent = await context.read<ChatService>().announceNow();
              if (sent) AppHaptics.selection();
              messenger.showSnackBar(
                SnackBar(
                  content: Text(
                    sent
                        ? 'Sent your name to everyone in range'
                        : 'Connect your board first',
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: AppSizes.gap),
        Center(
          child: TextButton(
            onPressed: link.disconnect,
            child: const Text('Disconnect'),
          ),
        ),
      ],
    );
  }
}
