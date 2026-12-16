import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../protocol/ble_message.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';

/// The board's LoRa air rate (PROTOCOL.md §6.1, DECISIONS #67): faster rates
/// send thumbnails sooner but reach less far, and every board in the mesh
/// must use the same rate.
class AirRateCard extends StatelessWidget {
  const AirRateCard({super.key});

  static const codes = [
    AirRate.kbps2_4,
    AirRate.kbps4_8,
    AirRate.kbps9_6,
    AirRate.kbps19_2,
  ];

  @override
  Widget build(BuildContext context) {
    final service = context.read<ChatService>();
    return ValueListenableBuilder<BleStatus?>(
      valueListenable: service.boardStatus,
      builder: (context, status, _) {
        final text = Theme.of(context).textTheme;
        return Card(
          color: AppColors.surface,
          child: Padding(
            padding: const EdgeInsets.all(AppSizes.pagePadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Air rate', style: text.titleMedium),
                const SizedBox(height: AppSizes.gap),
                if (status == null)
                  Text(
                    'Update the board\'s firmware to see and change its air '
                    'rate.',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  )
                else ...[
                  Wrap(
                    spacing: AppSizes.gap,
                    runSpacing: AppSizes.gap,
                    children: [
                      for (final code in codes)
                        ChoiceChip(
                          label: Text(airRateLabel(code, status.radio)),
                          selected: status.airRate == code,
                          onSelected: (_) {
                            if (status.airRate != code) {
                              _confirm(context, service, code, status.radio);
                            }
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Text(
                    'One full packet takes ${status.airtimeMs} ms on air.',
                    style: text.bodyMedium,
                  ),
                ],
                const SizedBox(height: AppSizes.gap),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      AppIcons.warning,
                      size: AppSizes.iconDense,
                      color: AppColors.warning,
                    ),
                    const SizedBox(width: AppSizes.gap),
                    Expanded(
                      child: Text(
                        'Every board must use the same rate, or they can\'t '
                        'hear each other. Faster rates reach less far.',
                        style: text.bodyMedium?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirm(
    BuildContext context,
    ChatService service,
    int code,
    int radio,
  ) async {
    AppHaptics.selection();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppColors.surfaceRaised,
        title: Text('Switch to ${airRateLabel(code, radio)}?'),
        content: const Text(
          'Boards on a different rate won\'t hear this one. Change every '
          'board in your group to the same rate.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(d).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(d).pop(true),
            child: const Text('Switch'),
          ),
        ],
      ),
    );
    if (ok == true) await service.setAirRate(code);
  }
}
