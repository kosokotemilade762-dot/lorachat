import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../link/ble_node_link.dart';
import '../../link/board_name.dart';
import '../../link/node_link.dart';
import '../../link/phone_mesh_link.dart';
import '../../link/switchable_node_link.dart';
import '../../settings/app_settings.dart';
import '../../protocol/ble_message.dart' show fitBoardName, maxBoardName;
import '../../theme/app_haptics.dart';
import '../routes.dart';
import 'phone_mode_help_screen.dart';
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
import '../widgets/helped_line.dart';
import '../widgets/mascot_view.dart';
import '../widgets/name_dialog.dart';
import '../widgets/scan_pulse.dart';
import '../widgets/signal_bars.dart';
import '../widgets/snap_in.dart';

/// Pairing flow and connected-board details.
class BoardScreen extends StatelessWidget {
  const BoardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final link = context.watch<NodeLink>();
    final phones = phoneLinkOf(link);
    if (phones != null) return _PhoneMode(phones: phones);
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
    final notPaired = bleLinkOf(link)?.problem == BleProblem.notPaired;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            EmptyState(
              illustration: MascotView(
                pose: notFound || notPaired
                    ? MascotPose.lost
                    : MascotPose.searching,
              ),
              title: notPaired
                  ? '$name needs to pair'
                  : notFound
                  ? "Can't find $name"
                  : 'Reconnecting to $name…',
              actionLabel: 'Try now',
              onAction: () => bleLinkOf(link)?.retryNow(),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pagePadding,
              ),
              child: Text(
                notPaired
                    ? _Idle.problemText(BleProblem.notPaired)
                    : notFound
                    ? 'Is it switched on and within a few metres? LoRaChat '
                          'keeps trying by itself. Messages it hears '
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
            _PhoneModeSwitch(link: link),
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
      'LoRaChat needs Bluetooth permission to find boards and phones.',
    BleProblem.permissionBlocked =>
      'Bluetooth permission is off for LoRaChat. Turn it on in Settings.',
    BleProblem.bluetoothOff => 'Bluetooth is off. Turn it on and try again.',
    BleProblem.locationOff =>
      'Turn on Location: older Android phones need it to use Bluetooth.',
    BleProblem.unsupported =>
      'This phone has no Bluetooth LE. You can still try the demo board.',
    BleProblem.notReady => "Bluetooth isn't ready yet. Try again.",
    BleProblem.scanFailed =>
      'Scanning failed. Wait 30 seconds and try again '
          '(Android limits how often apps can scan).',
    BleProblem.connectFailed =>
      "Couldn't connect. Move closer to the board and try again.",
    BleProblem.notPaired =>
      'This board only talks to phones it is paired with. Hold its BOOT '
          'button for 3 seconds, tap Try now, and say yes when your phone '
          'asks to pair. If it never asks, remove the board in your phone\'s '
          'Bluetooth settings first.',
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
          _PhoneModeSwitch(link: link),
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

/// Turns Bluetooth mode on or off (docs/design/bluetooth-phone-mesh.md).
/// Hidden where it can't work: the web preview and the demo board.
class _PhoneModeSwitch extends StatelessWidget {
  const _PhoneModeSwitch({required this.link});
  final NodeLink link;

  @override
  Widget build(BuildContext context) {
    final l = link;
    if (l is! SwitchableNodeLink || l.phones == null || l.usingDemo) {
      return const SizedBox.shrink();
    }
    final text = Theme.of(context).textTheme;
    return SwitchListTile(
      secondary: Icon(AppIcons.bluetooth, size: AppSizes.icon),
      title: Text('Bluetooth mode', style: text.bodyLarge),
      subtitle: Text(
        'No board? Message LoRaChat phones near you directly',
        style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
      ),
      value: l.usingPhones,
      onChanged: (v) {
        AppHaptics.selection();
        l.setUsePhones(v);
      },
    );
  }
}

/// The Board tab in Bluetooth mode: who is in reach, and the way back.
class _PhoneMode extends StatelessWidget {
  const _PhoneMode({required this.phones});
  final PhoneMeshLink phones;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final dim = text.bodyMedium?.copyWith(color: AppColors.textSecondary);
    final problem = phones.problem;
    final connected = phones.state == LinkState.connected;
    return ListView(
      padding: const EdgeInsets.all(AppSizes.pagePadding),
      children: [
        const SizedBox(height: AppSizes.gapLarge),
        EmptyState(
          illustration: MascotView(
            pose: problem != null
                ? MascotPose.lost
                : (connected ? MascotPose.waiting : MascotPose.searching),
          ),
          title: problem != null
              ? "Bluetooth mode couldn't start"
              : (connected
                    ? phonesNearby(phones.nearby)
                    : 'Looking for LoRaChat phones…'),
          actionLabel: problem == null ? null : 'Try again',
          onAction: problem == null ? null : phones.startScan,
        ),
        if (problem != null) ...[
          Text(
            _Idle.problemText(problem),
            textAlign: TextAlign.center,
            style: text.bodyLarge,
          ),
          TextButton(
            onPressed: phones.openSettings,
            child: const Text('Open settings'),
          ),
        ],
        const SizedBox(height: AppSizes.gap),
        Text(
          'Your phone messages nearby LoRaChat phones directly. When your '
          'board reconnects, LoRaChat goes back to LoRa by itself.',
          textAlign: TextAlign.center,
          style: dim,
        ),
        TextButton(
          onPressed: () => Navigator.of(
            context,
          ).push(slideRoute<void>(const PhoneModeHelpScreen())),
          child: const Text('How it works'),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        HelpedLine(helped: helpedOf(context.read<NodeLink>())),
        _PhoneModeSwitch(link: context.read<NodeLink>()),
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

/// Asks for a name and saves it on the board (DECISIONS #115).
Future<void> _nameBoard(BuildContext context, NodeLink link) async {
  final messenger = ScaffoldMessenger.of(context);
  final now = link.nodeName ?? '';
  final nickname = context.read<ChatStore>().me.nickname;
  final typed = await askName(
    context,
    title: 'Name your board',
    hint: "Temi's board",
    initial: now.isNotEmpty ? now : fitBoardName("$nickname's board"),
    maxBytes: maxBoardName,
    allowEmpty: now.isNotEmpty,
    helper: now.isEmpty
        ? 'Every phone that looks for boards nearby can see this.'
        : 'Every phone that looks for boards nearby can see this. Leave it '
              'empty to remove the name.',
  );
  final name = typed == null ? null : fitBoardName(typed);
  if (name == null || name == now) return;
  final ok = await setBoardName(link, name);
  if (ok) AppHaptics.delivered();
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        !ok
            ? "The board didn't answer, so its name may not have changed."
            : name.isEmpty
            ? 'Name removed'
            : 'Your board is now called "$name"',
      ),
    ),
  );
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
        if (link.nodeName case final name?)
          Center(
            child: TextButton.icon(
              icon: Icon(AppIcons.edit, size: AppSizes.iconDense),
              label: Text(name.isEmpty ? 'Name this board' : 'Rename'),
              onPressed: () => _nameBoard(context, link),
            ),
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
        HelpedLine(helped: helpedOf(link)),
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
