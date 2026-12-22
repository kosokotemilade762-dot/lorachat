import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../chat/room_invite.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';

/// Shows a room's invite QR code (PROTOCOL.md §5.12, fix 1): a friend scans
/// it from Join room → Scan invite and is in the room, no typing.
Future<void> showRoomInviteSheet(BuildContext context, RoomInvite invite) =>
    showGlassSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _RoomInviteSheet(invite: invite),
    );

class _RoomInviteSheet extends StatelessWidget {
  const _RoomInviteSheet({required this.invite});
  final RoomInvite invite;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSizes.pagePadding,
          0,
          AppSizes.pagePadding,
          AppSizes.pagePadding,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Invite to ${invite.name}', style: text.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Your friend opens New message → Join or create a room → '
              'Scan invite, and points the camera here.',
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSizes.gapLarge),
            Center(
              child: Container(
                padding: const EdgeInsets.all(AppSizes.gapLarge),
                decoration: BoxDecoration(
                  color: AppColors.qrBackground,
                  borderRadius: BorderRadius.circular(AppSizes.radius),
                ),
                child: Semantics(
                  label: 'Invite QR code for ${invite.name}',
                  image: true,
                  child: QrImageView(
                    data: invite.encode(),
                    size: 232,
                    padding: EdgeInsets.zero,
                    backgroundColor: AppColors.qrBackground,
                    eyeStyle: const QrEyeStyle(
                      eyeShape: QrEyeShape.square,
                      color: AppColors.qrModules,
                    ),
                    dataModuleStyle: const QrDataModuleStyle(
                      dataModuleShape: QrDataModuleShape.square,
                      color: AppColors.qrModules,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSizes.gapLarge),
            Text(
              invite.protectedRoom
                  ? 'This code works like the password: anyone who scans it '
                        'can read ${invite.name}. Only show it to people you '
                        'want in the room.'
                  : 'This room has no password: anyone who knows its name '
                        'can join anyway.',
              style: text.bodyMedium?.copyWith(color: AppColors.warning),
            ),
          ],
        ),
      ),
    );
  }
}
