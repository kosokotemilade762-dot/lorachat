import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../protocol/ble_message.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';

/// The board's transmit power and how much it has sent (fix 8,
/// DECISIONS #80). Lower power saves battery and reaches less far.
class TxPowerCard extends StatelessWidget {
  const TxPowerCard({super.key});

  @override
  Widget build(BuildContext context) {
    final service = context.read<ChatService>();
    return ValueListenableBuilder<BleStatus?>(
      valueListenable: service.boardStatus,
      builder: (context, status, _) =>
          TxPowerView(status: status, onSetPower: service.setTxPower),
    );
  }
}

/// The card's content for a given STATUS (separate for tests).
class TxPowerView extends StatelessWidget {
  const TxPowerView({
    super.key,
    required this.status,
    required this.onSetPower,
  });

  static const levels = [22, 20, 17, 14, 10, 5];

  final BleStatus? status;
  final void Function(int dbm) onSetPower;

  @override
  Widget build(BuildContext context) {
    final status = this.status;
    final text = Theme.of(context).textTheme;
    final secondary = text.bodyMedium?.copyWith(color: AppColors.textSecondary);
    final power = status?.txPower;
    final adjustable = status?.radio == RadioKind.rak3172;
    return Card(
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Transmit power', style: text.titleMedium),
            const SizedBox(height: AppSizes.gap),
            if (status == null || power == null)
              Text(
                'Update the board\'s firmware to see its power and '
                'usage.',
                style: secondary,
              )
            else ...[
              if (adjustable) ...[
                Wrap(
                  spacing: AppSizes.gap,
                  runSpacing: AppSizes.gap,
                  children: [
                    for (final dbm in levels)
                      ChoiceChip(
                        label: Text(dbm == 22 ? '$dbm dBm (max)' : '$dbm dBm'),
                        selected: power == dbm,
                        onSelected: (_) {
                          if (power == dbm) return;
                          AppHaptics.selection();
                          onSetPower(dbm);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: AppSizes.gap),
                Text(
                  'Lower power saves battery but reaches less far. '
                  'Every 3 dB less is about half the power.',
                  style: secondary,
                ),
              ] else
                Text(
                  'This radio always sends at $power dBm.',
                  style: secondary,
                ),
              const SizedBox(height: AppSizes.gap),
              Text(
                'Since it was switched on: ${status.txCount} packets, '
                '${formatDurationShort(status.airS!)} on air.',
                style: text.bodyMedium,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
