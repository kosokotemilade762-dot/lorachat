import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../net/internet_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';
import '../routes.dart';
import '../widgets/glass.dart';
import '../widgets/sos_button.dart';
import 'sos_screen.dart';

/// Starts a private SOS: only this room's members get it (DECISIONS #92).
/// Goes straight to the SOS screen when one is already on.
Future<void> startGroupSos(BuildContext context, Conversation room) => _start(
  context,
  groupId: room.id,
  title: 'SOS to ${room.title}',
  about:
      'Everyone in ${room.title} gets a loud full-screen alarm and your '
      'location every minute, until you say you are safe. '
      "People outside the group can't read it. For help from anyone nearby, "
      'use the SOS on the map.',
);

/// The same for the SOS to everyone nearby (the Home Screen widget).
Future<void> startPublicSos(BuildContext context) => _start(
  context,
  title: 'SOS to everyone nearby',
  about:
      'Everyone with a LoRaChat board in range gets a loud full-screen alarm '
      'and your location every minute, until you say you are safe.',
);

Future<void> _start(
  BuildContext context, {
  String? groupId,
  required String title,
  required String about,
}) async {
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final loc = context.read<LocationService>();
  void open() => nav.push(slideRoute<void>(SosScreen(groupId: groupId)));
  if (loc.sosIn(groupId) != null) return open();
  final go = await showGlassSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) {
      final text = Theme.of(sheet).textTheme;
      final group = sheet.read<ChatStore>().conversation(groupId ?? '');
      sheet.watch<InternetLink?>();
      final connected =
          sheet.watch<NodeLink>().state == LinkState.connected ||
          group != null && sheet.read<ChatService>().worksOnline(group);
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: AppSizes.pagePadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: text.titleLarge),
              const SizedBox(height: AppSizes.gap),
              Text(
                about,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              if (!connected) ...[
                const SizedBox(height: AppSizes.gap),
                Text(
                  'Your board is not connected, so nobody would be alerted '
                  'until it is.',
                  textAlign: TextAlign.center,
                  style: text.bodyLarge?.copyWith(color: AppColors.warning),
                ),
              ],
              const SizedBox(height: AppSizes.gapLarge),
              SosButton(onTriggered: () => Navigator.of(sheet).pop(true)),
              const SizedBox(height: AppSizes.gap),
              Text('Hold for 3 seconds', style: text.bodyMedium),
              const SizedBox(height: AppSizes.gapLarge),
            ],
          ),
        ),
      );
    },
  );
  if (go != true) return;
  // Not awaited: the screen shows how the sending goes.
  final started = loc.startSos(groupId: groupId);
  if (loc.sosIn(groupId) != null) return open();
  final error = await started;
  if (error != null) messenger?.showSnackBar(SnackBar(content: Text(error)));
}
