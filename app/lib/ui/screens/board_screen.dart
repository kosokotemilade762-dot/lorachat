import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../link/ble_node_link.dart';
import '../../link/node_link.dart';
import '../../link/switchable_node_link.dart';
import '../../settings/app_settings.dart';
import '../../theme/app_haptics.dart';
import '../routes.dart';
import 'radio_test_screen.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../widgets/advanced_section.dart';
import '../widgets/air_rate_card.dart';
import '../widgets/clock_tick.dart';
import '../widgets/tx_power_card.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/scan_pulse.dart';
import '../widgets/signal_bars.dart';
import '../widgets/snap_in.dart';

/// Pairing flow and connected-board details.
class BoardScreen extends StatelessWidget {
  const BoardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final link = context.watch<NodeLink>();
    return switch (link.state) {
      LinkState.idle => _Idle(link: link),
      LinkState.scanning || LinkState.connecting => _Scanning(link: link),
      LinkState.reconnecting => _Reconnecting(link: link),
      LinkState.lost => Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.lost),
          title: 'Lost the signal',
          actionLabel: 'Reconnect',
          onAction: () => link.connect(link.board!),
        ),
      ),
      LinkState.connected => ClockTick(
        every: AppMotion.uiTick,
        builder: (_) => _Connected(link: link),
      ),
    };
  }
}

/// The board dropped: the link retries on its own (fix 3). "Try now" skips
/// the wait; "Forget this board" stops it (and lets you pair another).
class _Reconnecting extends StatelessWidget {
  const _Reconnecting({required this.link});
  final NodeLink link;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final name = link.board?.name ?? 'your board';
    final notFound = link.boardNotFound;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            EmptyState(
              illustration: MascotView(
                pose: notFound ? MascotPose.lost : MascotPose.searching,
              ),
              title: notFound ? "Can't find $name" : 'Reconnecting to $name…',
              actionLabel: 'Try now',
              onAction: () => bleLinkOf(link)?.retryNow(),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pagePadding,
              ),
              child: Text(
                notFound
                    ? 'Is it switched on and within a few metres? LoRaChat '
                          'keeps trying every 30 seconds. Messages it hears '
                          'meanwhile wait on the board.'
                    : 'Messages the board hears meanwhile wait on it and '
                          'arrive when you reconnect.',
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: AppSizes.gap),
            TextButton(
              onPressed: link.disconnect,
              child: const Text('Forget this board'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Not connected: pair button, what went wrong last time, demo switch.
class _Idle extends StatelessWidget {
  const _Idle({required this.link});
  final NodeLink link;

  static String problemText(BleProblem p) => switch (p) {
    BleProblem.permissionDenied =>
      'LoRaChat needs Bluetooth permission to find your board.',
    BleProblem.permissionBlocked =>
      'Bluetooth permission is off for LoRaChat. Turn it on in Settings.',
    BleProblem.bluetoothOff => 'Bluetooth is off. Turn it on and try again.',
    BleProblem.locationOff =>
      'Turn on Location: older Android phones need it to scan for boards.',
    BleProblem.unsupported =>
      'This phone has no Bluetooth LE. You can still try the demo board.',
    BleProblem.notReady => "Bluetooth isn't ready yet. Try again.",
    BleProblem.scanFailed =>
      'Scanning failed. Wait 30 seconds and try again '
          '(Android limits how often apps can scan).',
    BleProblem.connectFailed =>
      "Couldn't connect. Move closer to the board and try again.",
    BleProblem.noneFound =>
      'No boards found. Is the board powered on and within a few metres?',
  };

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final ble = bleLinkOf(link);
    final problem = ble?.problem;
    final switchable = link is SwitchableNodeLink
        ? link as SwitchableNodeLink
        : null;
    final settings = context.read<AppSettings>();
    final blocked =
        problem == BleProblem.permissionBlocked ||
        problem == BleProblem.bluetoothOff ||
        problem == BleProblem.locationOff;
    return ListView(
      padding: const EdgeInsets.all(AppSizes.pagePadding),
      children: [
        const SizedBox(height: AppSizes.gapLarge),
        EmptyState(
          illustration: const MascotView(pose: MascotPose.searching),
          title: "Let's find your radio",
          actionLabel: 'Pair board',
          onAction: link.startScan,
        ),
        if (ble != null && problem == null)
          Text(
            'Your phone may ask to use Bluetooth so LoRaChat can find '
            'your board.',
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
        if (problem != null)
          Card(
            color: AppColors.warningSurface,
            child: Padding(
              padding: const EdgeInsets.all(AppSizes.pagePadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        AppIcons.warning,
                        size: AppSizes.icon,
                        color: AppColors.warning,
                      ),
                      const SizedBox(width: AppSizes.gap),
                      Expanded(
                        child: Text(
                          problemText(problem),
                          style: text.bodyLarge,
                        ),
                      ),
                    ],
                  ),
                  if (blocked)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: ble!.openSettings,
                        child: const Text('Open settings'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (switchable != null) ...[
          const SizedBox(height: AppSizes.gapLarge),
          SwitchListTile(
            secondary: Icon(AppIcons.loraBoard, size: AppSizes.icon),
            title: Text('Use the demo board', style: text.bodyLarge),
            subtitle: Text(
              switchable.demoOnly
                  ? 'The web preview has no Bluetooth, so it always uses the demo.'
                  : 'Simulated board and people, no hardware needed',
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            value: switchable.usingDemo,
            onChanged: switchable.demoOnly
                ? null
                : (v) async {
                    AppHaptics.selection();
                    final messenger = ScaffoldMessenger.of(context);
                    final error = await settings.setDemoMode(v);
                    if (error == null) return;
                    messenger.showSnackBar(SnackBar(content: Text(error)));
                  },
          ),
        ],
      ],
    );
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
          Text(
            label,
            style: text.bodyLarge?.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(width: AppSizes.gap),
          // Narrow phones (360 dp): the value shrinks instead of overflowing.
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: FittedBox(fit: BoxFit.scaleDown, child: value),
            ),
          ),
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
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSizes.gap),
        // Fix 1: everything a first-time user doesn't need, folded away.
        AdvancedSection(
          children: [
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
                      'Hops (TTL)',
                      v(info == null ? '…' : '${info.defaultTtl}'),
                    ),
                    row('Firmware', v(info?.fwVersion ?? '…')),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSizes.gap),
            const AirRateCard(),
            const SizedBox(height: AppSizes.gap),
            const TxPowerCard(),
            const SizedBox(height: AppSizes.gapLarge),
            OutlinedButton.icon(
              onPressed: () =>
                  Navigator.of(context)
                      .push(slideRoute<void>(const RadioTestScreen())),
              icon: Icon(AppIcons.broadcast, size: AppSizes.icon),
              label: const Text('Radio test (ping other boards)'),
            ),
          ],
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
