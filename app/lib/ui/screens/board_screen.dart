import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../link/auto_reconnect.dart';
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
import '../../theme/app_motion.dart';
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            EmptyState(
              illustration: const MascotView(pose: MascotPose.lost),
              title: 'Lost the signal',
              actionLabel: 'Reconnect',
              onAction: () => link.connect(link.board!),
            ),
            if (context.watch<AutoReconnect>().active)
              Padding(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                child: Text(
                  'Reconnecting by itself when the board is back in range.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
          ],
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
    final auto = context.watch<AutoReconnect>();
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
        if (auto.active) ...[
          // Phase 7 (DECISIONS #72): it keeps trying on its own.
          Card(
            color: AppColors.surfaceRaised,
            child: ListTile(
              leading: Icon(AppIcons.bluetooth, size: AppSizes.icon),
              title: Text(
                'Looking for ${auto.board!.name}',
                style: text.bodyLarge,
              ),
              subtitle: Text(
                'Reconnects by itself when it\'s in range.',
                style: text.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              trailing: TextButton(
                onPressed: auto.disconnectByUser,
                child: const Text('Stop'),
              ),
            ),
          ),
        ],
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
          link.waitingForBoard
              ? 'Waiting for ${link.board?.name ?? 'your board'}'
              : connecting
              ? 'Connecting…'
              : 'Looking for nearby boards...',
          textAlign: TextAlign.center,
          style: text.titleLarge,
        ),
        if (link.waitingForBoard)
          Padding(
            padding: const EdgeInsets.only(top: AppSizes.gap),
            child: Text(
              'It connects by itself as soon as the board is in range, even '
              'with LoRaChat in the background.',
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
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
            onPressed: connecting
                ? context.read<AutoReconnect>().disconnectByUser
                : link.stopScan,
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
    final owner = ownsBoard(link, me);
    final sec = link.nodeSecurity;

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
                row('Firmware', v(info?.fwVersion ?? '…')),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        // Phase 7: board settings from the app (PLAN.md §6, DECISIONS #71).
        Card(
          color: AppColors.surface,
          child: Column(
            children: [
              ListTile(
                leading: Icon(AppIcons.broadcast, size: AppSizes.icon),
                title: Text('Hops', style: text.bodyLarge),
                subtitle: Text(
                  'How many boards pass your messages on',
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                trailing: info == null
                    ? v('…')
                    : DropdownButton<int>(
                        value: info.defaultTtl.clamp(1, 7).toInt(),
                        underline: const SizedBox.shrink(),
                        items: [
                          for (var i = 1; i <= 7; i++)
                            DropdownMenuItem(value: i, child: Text('$i')),
                        ],
                        onChanged: (t) {
                          if (t == null) return;
                          AppHaptics.selection();
                          link.send(BleSetTtl(t));
                        },
                      ),
              ),
              ListTile(
                leading: Icon(AppIcons.lock, size: AppSizes.icon),
                title: Text('Passkey lock', style: text.bodyLarge),
                subtitle: Text(
                  sec == null
                      ? 'Needs board firmware 0.5.0 or newer'
                      : sec.passkeyOn
                      ? 'On: phones need the 6-digit code'
                      : owner
                      ? 'Off: any phone can use this board'
                      : named
                      ? 'Off. Only the owner can turn it on'
                      : 'Off. Name the board first to lock it',
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                trailing: sec != null && owner
                    ? TextButton(
                        onPressed: () => lockBoard(context, link, sec.passkeyOn),
                        child: Text(sec.passkeyOn ? 'Change' : 'Turn on'),
                      )
                    : null,
              ),
            ],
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
            // Stays disconnected until you pair again (no auto-reconnect).
            onPressed: context.read<AutoReconnect>().disconnectByUser,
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

/// Sets, changes or clears the passkey lock (PROTOCOL.md §4.6). Owner only.
Future<void> lockBoard(BuildContext context, NodeLink link, bool isOn) async {
  final store = context.read<ChatStore>();
  final messenger = ScaffoldMessenger.of(context);
  final code = await showDialog<int>(
    context: context,
    builder: (_) => _PasskeyDialog(isOn: isOn),
  );
  if (code == null) return;
  final result = await setBoardPasskey(link, store.me.userId, code);
  if (result == BoardNameResult.saved) AppHaptics.delivered();
  final off = code == passkeyOff;
  messenger.showSnackBar(
    SnackBar(
      duration: AppMotion.longSnackBar,
      content: Text(switch (result) {
        BoardNameResult.saved when off =>
          'Lock off. The board restarts and reconnects in a few seconds.',
        BoardNameResult.saved =>
          'Lock on. The board restarts; type ${code.toString().padLeft(6, '0')} '
              'when your phone asks to pair.',
        BoardNameResult.notOwner =>
          'Only the phone that named this board can lock it.',
        BoardNameResult.noAnswer =>
          'The board didn\'t answer. Flash firmware 0.5.0 or newer.',
      }),
    ),
  );
}

class _PasskeyDialog extends StatefulWidget {
  const _PasskeyDialog({required this.isOn});
  final bool isOn;

  @override
  State<_PasskeyDialog> createState() => _PasskeyDialogState();
}

class _PasskeyDialogState extends State<_PasskeyDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  bool get _valid => _ctrl.text.length == 6;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AlertDialog(
      title: Text(widget.isOn ? 'Change the passkey' : 'Lock your board'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Pick a 6-digit code. Other phones can still see your board, but '
            "can't use it without the code. The board restarts, and every "
            'phone (yours too) asks for the code once. Forgot it? Type '
            '"passkey off" in the board\'s serial monitor.',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSizes.gap),
          TextField(
            controller: _ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(hintText: '6 digits'),
          ),
        ],
      ),
      actions: [
        if (widget.isOn)
          TextButton(
            onPressed: () => Navigator.of(context).pop(passkeyOff),
            child: const Text('Turn off'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _valid
              ? () => Navigator.of(context).pop(int.parse(_ctrl.text))
              : null,
          child: const Text('Lock'),
        ),
      ],
    );
  }
}
