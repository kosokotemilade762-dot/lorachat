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

/// Phase 4 radio test (PLAN.md §10): your board sends a PING over LoRa, every
/// board that hears it answers (PROTOCOL.md §3.5), and every frame your board
/// passes to the phone is listed with its signal strength.
class RadioTestScreen extends StatefulWidget {
  const RadioTestScreen({super.key});

  @override
  State<RadioTestScreen> createState() => _RadioTestScreenState();
}

enum _Kind { sent, accepted, refused, answer, ping, other }

class _Event {
  const _Event(this.kind, this.title, this.detail, this.at);
  final _Kind kind;
  final String title;
  final String detail;
  final DateTime at;
}

class _RadioTestScreenState extends State<RadioTestScreen> {
  static const _maxEvents = 60;

  final _rng = Random.secure();
  final _events = <_Event>[];

  /// msg_id of each ping we sent -> when.
  final _sentAt = <int, DateTime>{};
  late final NodeLink _link;
  StreamSubscription<BleMessage>? _sub;

  @override
  void initState() {
    super.initState();
    _link = context.read<NodeLink>();
    _sub = _link.messages.listen(_onMessage);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _add(_Kind kind, String title, String detail) {
    if (!mounted) return;
    setState(() {
      _events.insert(0, _Event(kind, title, detail, _link.now()));
      if (_events.length > _maxEvents) _events.removeLast();
    });
  }

  Future<void> _ping() async {
    final id = _rng.nextInt(0xFFFFFFFF);
    _sentAt[id] = _link.now();
    AppHaptics.send();
    _add(
      _Kind.sent,
      'Ping sent',
      'id ${id.toRadixString(16).toUpperCase().padLeft(8, '0')} · '
          'to every board in range',
    );
    await _link.send(
      BleSend(
        type: FrameType.ping,
        dst: broadcastId,
        ttl: _link.nodeInfo?.defaultTtl ?? 3,
        msgId: id,
        payload: const PingPayload().encode(),
      ),
    );
  }

  void _onMessage(BleMessage m) {
    switch (m) {
      case BleTxDone t when _sentAt.containsKey(t.msgId):
        if (t.status == TxStatus.sent) {
          _add(_Kind.accepted, 'Your board transmitted it', 'Waiting for answers…');
        } else {
          AppHaptics.failed();
          _add(_Kind.refused, 'Your board refused it', _txProblem(t.status));
        }
      case BleRecv r:
        _onFrame(r);
      default:
        break;
    }
  }

  void _onFrame(BleRecv r) {
    final Frame f;
    try {
      f = Frame.decode(r.frame);
    } on FrameFormatException {
      return;
    }
    final from = hex4(f.src);
    if (f.type != FrameType.ping) {
      _add(
        _Kind.other,
        '${_typeName(f.type)} from board $from',
        '${r.rssi} dBm · ${f.payload.length} bytes · ttl ${f.ttl}',
      );
      return;
    }
    final PingPayload ping;
    try {
      ping = PingPayload.decode(f.payload);
    } on PayloadFormatException {
      return;
    }
    final replyTo = ping.replyTo;
    if (replyTo == null) {
      _add(
        _Kind.ping,
        'Ping from board $from',
        '${r.rssi} dBm · your board answered it',
      );
      return;
    }
    final sentAt = _sentAt[replyTo];
    if (sentAt == null) return; // an answer to someone else's ping
    AppHaptics.delivered();
    final ms = _link.now().difference(sentAt).inMilliseconds;
    _add(
      _Kind.answer,
      'Answer from board $from',
      '${r.rssi} dBm · round trip $ms ms',
    );
  }

  static String _txProblem(int status) => switch (status) {
    TxStatus.queueFull => 'Its queue is full. Wait a few seconds and try again.',
    TxStatus.invalid => "It couldn't build the frame.",
    TxStatus.radioError => 'Radio error. Check the E220 wiring and antenna.',
    _ => 'Status $status',
  };

  static String _typeName(int type) => switch (type) {
    FrameType.announce => 'Announce',
    FrameType.roomMsg => 'Room message',
    FrameType.dm => 'Direct message',
    FrameType.dmAck => 'Delivery receipt',
    15 => 'Console text',
    _ => 'Frame type $type',
  };

  static (IconData, Color) _look(_Kind kind) => switch (kind) {
    _Kind.sent => (AppIcons.send, AppColors.textSecondary),
    _Kind.accepted => (AppIcons.check, AppColors.textSecondary),
    _Kind.refused => (AppIcons.warning, AppColors.error),
    _Kind.answer => (AppIcons.loraBoard, AppColors.success),
    _Kind.ping => (AppIcons.broadcast, AppColors.accent),
    _Kind.other => (AppIcons.broadcast, AppColors.textSecondary),
  };

  @override
  Widget build(BuildContext context) {
    final link = context.watch<NodeLink>();
    final text = Theme.of(context).textTheme;
    final connected = link.state == LinkState.connected;
    final info = link.nodeInfo;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(
              title: 'Radio test',
              subtitle: 'Ping the boards in range over LoRa',
            ),
            Padding(
              padding: const EdgeInsets.all(AppSizes.pagePadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    connected
                        ? 'Your board${info == null ? '' : ' ${hex4(info.nodeId)}'} '
                              'sends a ping. Every board that hears it answers, '
                              'and the phones on those boards see your ping.'
                        : 'Connect your board first.',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  FilledButton.icon(
                    onPressed: connected ? _ping : null,
                    icon: Icon(AppIcons.broadcast, size: AppSizes.icon),
                    label: const Text('Send ping'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _events.isEmpty
                  ? const Center(
                      child: EmptyState(
                        compact: true,
                        illustration: MascotView(
                          pose: MascotPose.waiting,
                          size: 96,
                        ),
                        title: 'Nothing heard yet',
                      ),
                    )
                  : ListView.builder(
                      itemCount: _events.length,
                      itemBuilder: (context, i) {
                        final e = _events[i];
                        final (icon, color) = _look(e.kind);
                        return ListTile(
                          minTileHeight: 60,
                          leading: Icon(icon, size: AppSizes.icon, color: color),
                          title: Text(e.title, style: text.bodyLarge),
                          subtitle: Text(
                            e.detail,
                            style: text.bodyMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                          trailing: Text(
                            formatTime(e.at),
                            style: text.labelMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
