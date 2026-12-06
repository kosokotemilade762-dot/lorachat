import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../link/board_name.dart';
import '../../link/ble_node_link.dart';
import '../../link/node_link.dart';
import '../../protocol/ble_message.dart';
import '../../link/switchable_node_link.dart';
import '../../theme/app_haptics.dart';
import '../routes.dart';
import 'radio_test_screen.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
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
      LinkState.lost => Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.lost),
          title: 'Lost the signal',
          actionLabel: 'Reconnect',
          onAction: () => link.connect(link.board!),
        ),
      ),
      LinkState.connected => _Connected(link: link),
    };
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
        // Demo mode is gone from phones (DECISIONS #68); the web preview has
        // no Bluetooth, so it explains why it runs on the demo board.
        if (switchable != null && switchable.demoOnly) ...[
          const SizedBox(height: AppSizes.gapLarge),
          ListTile(
            leading: Icon(AppIcons.loraBoard, size: AppSizes.icon),
            title: Text('Demo board', style: text.bodyLarge),
            subtitle: Text(
              'The web preview has no Bluetooth, so it always uses the demo.',
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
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
    final me = context.read<ChatStore>().me.userId;
    final nameInfo = link.nodeName;
    final named = nameInfo != null && nameInfo.name.isNotEmpty;
    final mine = canNameBoard(link, me);
    final unnamed = nameInfo != null && nameInfo.name.isEmpty && mine;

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
          link.boardLabel,
          textAlign: TextAlign.center,
          style: text.titleLarge,
        ),
        Text(
          link.isDemo
              ? 'Demo board (simulated, no radio)'
              : named && !mine
              ? 'Connected · named by its owner'
              : 'Connected',
          textAlign: TextAlign.center,
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        if (named && mine)
          Center(
            child: TextButton.icon(
              icon: Icon(AppIcons.edit, size: AppSizes.iconDense),
              label: const Text('Rename'),
              onPressed: () => nameBoard(context, link),
            ),
          ),
        // Like naming your earbuds: the first phone to name a board owns the
        // name, and every phone scanning sees it (DECISIONS #69).
        if (unnamed) ...[
          const SizedBox(height: AppSizes.gap),
          Card(
            color: AppColors.surfaceRaised,
            child: Padding(
              padding: const EdgeInsets.all(AppSizes.pagePadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Name this board', style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Other phones will see this name instead of '
                    '"${link.board?.name ?? 'LoRaChat'}". Only your phone can '
                    'change it later.',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  FilledButton(
                    onPressed: () => nameBoard(context, link),
                    child: const Text('Name it'),
                  ),
                ],
              ),
            ),
          ),
        ],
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
        OutlinedButton.icon(
          onPressed: () =>
              Navigator.of(context)
                  .push(slideRoute<void>(const RadioTestScreen())),
          icon: Icon(AppIcons.broadcast, size: AppSizes.icon),
          label: const Text('Radio test (ping other boards)'),
        ),
        const SizedBox(height: AppSizes.gap),
        OutlinedButton.icon(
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

/// Asks for a name and saves it on the board (PROTOCOL.md §4.4).
Future<void> nameBoard(BuildContext context, NodeLink link) async {
  final store = context.read<ChatStore>();
  final messenger = ScaffoldMessenger.of(context);
  final current = link.nodeName?.name ?? '';
  final suggested = current.isNotEmpty
      ? current
      : fitBoardName("${store.me.nickname}'s board");
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _NameBoardDialog(initial: suggested),
  );
  if (name == null) return;
  final fitted = fitBoardName(name);
  if (fitted.isEmpty || fitted == current) return;
  final result = await setBoardName(link, store.me.userId, fitted);
  if (result == BoardNameResult.saved) AppHaptics.delivered();
  messenger.showSnackBar(
    SnackBar(
      content: Text(switch (result) {
        BoardNameResult.saved =>
          'Named "$fitted". Phones nearby now see this name.',
        BoardNameResult.notOwner =>
          'Someone else named this board. Only their phone can rename it.',
        BoardNameResult.noAnswer =>
          'The board didn\'t answer. Flash firmware 0.4.2 or newer to name it.',
      }),
    ),
  );
}

class _NameBoardDialog extends StatefulWidget {
  const _NameBoardDialog({required this.initial});
  final String initial;

  @override
  State<_NameBoardDialog> createState() => _NameBoardDialogState();
}

class _NameBoardDialogState extends State<_NameBoardDialog> {
  late final _ctrl = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.length,
    );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _save() => Navigator.of(context).pop(_ctrl.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Name your board'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        inputFormatters: [_BoardNameFormatter()],
        decoration: const InputDecoration(
          hintText: "Temi's board",
          helperText: 'Up to 20 letters (emoji count as 4)',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// Stops typing once the name would be over 20 bytes (PROTOCOL.md §4.4).
class _BoardNameFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final t = newValue.text;
    if (t.runes.any((r) => r < 0x20 || r == 0x7F)) return oldValue;
    return utf8.encode(t).length > maxBoardName ? oldValue : newValue;
  }
}
