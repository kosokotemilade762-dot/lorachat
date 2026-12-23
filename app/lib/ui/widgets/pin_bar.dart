import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';

/// The pinned messages under the chat's header (newest first, at most 3).
/// Tap to go to the message.
class PinBar extends StatelessWidget {
  const PinBar({
    super.key,
    required this.pins,
    required this.find,
    required this.onOpen,
    required this.onUnpin,
  });
  final List<MessagePin> pins;
  final ChatMessage? Function(int msgId) find;
  final void Function(int msgId) onOpen;
  final void Function(int msgId) onUnpin;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final p in pins)
          Builder(
            builder: (context) {
              final m = find(p.msgId);
              final label = m == null
                  ? "Pinned message isn't on this phone"
                  : m.preview;
              return Row(
                children: [
                  Expanded(
                    child: Semantics(
                      button: m != null,
                      label: 'Pinned: $label',
                      excludeSemantics: true,
                      onTap: m == null ? null : () => onOpen(p.msgId),
                      child: InkWell(
                        onTap: m == null ? null : () => onOpen(p.msgId),
                        child: SizedBox(
                          height: AppSizes.minTapTarget,
                          child: Row(
                            children: [
                              const SizedBox(width: AppSizes.pagePadding),
                              Icon(
                                AppIcons.pin,
                                size: AppSizes.iconDense,
                                color: AppColors.accent,
                              ),
                              const SizedBox(width: AppSizes.gap),
                              Expanded(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.bodyMedium?.copyWith(
                                    color: m == null
                                        ? AppColors.textSecondary
                                        : AppColors.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Unpin message',
                    onPressed: () => onUnpin(p.msgId),
                    constraints: const BoxConstraints.tightFor(
                      width: AppSizes.minTapTarget,
                      height: AppSizes.minTapTarget,
                    ),
                    icon: Icon(
                      AppIcons.close,
                      size: AppSizes.iconDense,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              );
            },
          ),
      ],
    );
  }
}
