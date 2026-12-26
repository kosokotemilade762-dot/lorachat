import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../link/node_link.dart';
import '../../protocol/ble_message.dart';
import '../../protocol/frame.dart';
import '../../protocol/payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/screen_header.dart';
import '../widgets/signal_bars.dart';

/// A board that answered our ping.
class _Pong {
  _Pong(this.node, this.rssi, this.hopsLeft, this.roundTrip);
  final int node;
  final int rssi;
  final int hopsLeft;
  final Duration roundTrip;
}

/// Phase 4's raw debug screen: ping every board within reach and see who
/// answers, how strong, and how fast; plus a log of every frame the board
/// passes to the phone (PROTOCOL.md §3.5, §4).
class RadioTestScreen extends StatefulWidget {
  const RadioTestScreen({super.key});

  @override
  State<RadioTestScreen> createState() => _RadioTestScreenState();
}

class _RadioTestScreenState extends State<RadioTestScreen> {
  static const _maxLog = 60;
  final _rng = Random.secure();
  StreamSubscription<BleMessage>? _sub;
  int? _pingId;
  DateTime? _pingAt;
  String? _pingStatus;
  final List<_Pong> _pongs = [];
  final List<String> _log = [];

  @override
  void initState() {
    super.initState();
    _sub = context.read<NodeLink>().messages.listen(_onMessage);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  static String _typeName(int t) => switch (t) {
    FrameType.announce => 'ANNOUNCE',
    FrameType.roomMsg => 'ROOM_MSG',
    FrameType.dm => 'DM',
    FrameType.dmAck => 'DM_ACK',
    FrameType.ping => 'PING',
    15 => 'DEBUG',
    _ => 'TYPE $t',
  };

  static String _statusName(int s) => switch (s) {
    TxStatus.sent => 'sent',
    TxStatus.queueFull => 'queue full',
    TxStatus.invalid => 'invalid',
    TxStatus.radioError => 'radio error',
    _ => 'status $s',
  };

  void _addLog(String line) {
    final now = context.read<NodeLink>().now();
    _log.insert(
      0,
      '${formatTime(now)}:${now.second.toString().padLeft(2, '0')}  $line',
    );
    if (_log.length > _maxLog) _log.removeLast();
  }

  void _onMessage(BleMessage m) {
    if (!mounted) return;
    final now = context.read<NodeLink>().now();
    setState(() {
      switch (m) {
        case final BleTxDone t when t.msgId == _pingId:
          _pingStatus = t.status == TxStatus.sent
              ? 'Sent over LoRa. Waiting for answers…'
              : 'Board refused it (${_statusName(t.status)}). Try again.';
          _addLog('TX_DONE ping: ${_statusName(t.status)}');
        case final BleRecv r:
          Frame f;
          try {
            f = Frame.decode(r.frame);
          } on FrameFormatException {
            _addLog('RX bad frame (${r.frame.length} B)');
            return;
          }
          _addLog(
            'RX ${_typeName(f.type)} from ${hex4(f.src)}  ${r.rssi} dBm  '
            '${f.payload.length} B  ttl ${f.ttl}',
          );
          if (f.type == FrameType.ping && _pingId != null) {
            try {
              final p = PingPayload.decode(f.payload);
              if (p.replyTo == _pingId) {
                _pongs.removeWhere((x) => x.node == f.src);
                _pongs.add(
                  _Pong(f.src, r.rssi, f.ttl, now.difference(_pingAt!)),
                );
                _pongs.sort((a, b) => b.rssi.compareTo(a.rssi));
                AppHaptics.delivered();
              }
            } on PayloadFormatException {
              // not a pong
            }
          }
        default:
          break;
      }
    });
  }

  Future<void> _ping(NodeLink link) async {
    AppHaptics.send();
    final id = _rng.nextInt(0xFFFFFFFF) + 1;
    setState(() {
      _pingId = id;
      _pingAt = link.now();
      _pingStatus = 'Sending…';
      _pongs.clear();
      _addLog('PING sent, id ${id.toRadixString(16).padLeft(8, '0')}');
    });
    final ok = await link.submit(
      BleSend(
        type: FrameType.ping,
        dst: broadcastId,
        ttl: link.nodeInfo?.defaultTtl ?? 3,
        msgId: id,
        payload: const PingPayload().encode(),
      ),
    );
    if (ok || !mounted || _pingId != id) return;
    AppHaptics.failed();
    setState(() {
      _pingStatus = 'Your board did not take it. Try again.';
      _addLog('PING not sent');
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final link = context.watch<NodeLink>();
    final connected = link.state == LinkState.connected;
    final info = link.nodeInfo;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            ScreenHeader(
              title: 'Radio test',
              subtitle: info == null
                  ? null
                  : 'Board ${hex4(info.nodeId)} · fw ${info.fwVersion} · '
                        'hops ${info.defaultTtl}',
            ),
            Expanded(
              child: !connected
                  ? const Center(
                      child: EmptyState(
                        illustration: MascotView(pose: MascotPose.lost),
                        title: 'Connect a board first',
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.all(AppSizes.pagePadding),
                      children: [
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              AppSizes.minTapTarget + 8,
                            ),
                          ),
                          onPressed: () => _ping(link),
                          icon: Icon(AppIcons.broadcast, size: AppSizes.icon),
                          label: const Text('Ping all boards in range'),
                        ),
                        if (_pingStatus != null) ...[
                          const SizedBox(height: AppSizes.gap),
                          Text(
                            _pingStatus!,
                            textAlign: TextAlign.center,
                            style: text.bodyMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                        const SizedBox(height: AppSizes.gapLarge),
                        for (final p in _pongs) _pongTile(context, p),
                        if (_pingId != null && _pongs.isEmpty)
                          Text(
                            'No answers yet. Other boards must be powered on, '
                            'running fw 0.3.0 or newer.',
                            textAlign: TextAlign.center,
                            style: text.bodyMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        const SizedBox(height: AppSizes.gapLarge),
                        Text(
                          'Everything the board passes on',
                          style: text.titleMedium,
                        ),
                        const SizedBox(height: AppSizes.gap),
                        if (_log.isEmpty)
                          Text(
                            'Nothing yet.',
                            style: text.bodyMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        for (final l in _log)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(
                              l,
                              style: text.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                                color: AppColors.textSecondary,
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

  Widget _pongTile(BuildContext context, _Pong p) {
    final text = Theme.of(context).textTheme;
    final now = link(context).now();
    return Card(
      color: AppColors.surfaceRaised,
      child: ListTile(
        minTileHeight: 64,
        leading: SignalBars(level: rssiLevel(p.rssi, now, now)),
        title: Text('Board ${hex4(p.node)}', style: text.titleMedium),
        subtitle: Text(
          // ttl left: each relay takes one off, so lower = more hops.
          '${p.rssi} dBm · ttl left ${p.hopsLeft}',
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        trailing: Text(
          '${(p.roundTrip.inMilliseconds / 1000).toStringAsFixed(1)} s',
          style: text.titleMedium,
        ),
      ),
    );
  }

  static NodeLink link(BuildContext context) => context.read<NodeLink>();
}
