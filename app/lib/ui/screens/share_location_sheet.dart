import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../location/position_source.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../format.dart';

/// The composer's pin button: send where you are now, or share it live.
/// Only people in this chat can read it (it's encrypted like messages).
Future<void> showShareLocationSheet(
  BuildContext context,
  String conversationId,
) {
  AppHaptics.selection();
  // Ask for location now, while the user can see why.
  context.read<LocationService>().start();
  return showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ShareSheet(conversationId),
  );
}

class _ShareSheet extends StatefulWidget {
  const _ShareSheet(this.conversationId);
  final String conversationId;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  /// Snap to a ~1 km grid before sending (DECISIONS #66).
  bool _approximate = false;

  @override
  Widget build(BuildContext context) {
    final conversationId = widget.conversationId;
    final text = Theme.of(context).textTheme;
    final loc = context.watch<LocationService>();
    final store = context.read<ChatStore>();
    final now = context.read<NodeLink>().now();
    final conv = store.conversation(conversationId);
    final title = conv?.title ?? 'this chat';
    final live = loc.live;
    final liveHere = live?.conversationId == conversationId;
    final liveElsewhere = live != null && !liveHere;
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);

    Future<void> run(Future<String?> Function() action) async {
      nav.pop();
      final error = await action();
      if (error != null) {
        messenger.showSnackBar(SnackBar(content: Text(error)));
      } else {
        AppHaptics.send();
      }
    }

    final fix = loc.fix;
    final denied = loc.access != null && loc.access != LocationAccess.granted;
    final gps = fix == null
        ? (denied ? 'Location is off for LoRaChat' : 'Finding your position…')
        : loc.usingDemoPosition
        ? 'Demo position (no GPS)'
        : 'GPS ready · ±${fix.accuracyM.round()} m';

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: AppSizes.gapLarge),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pagePadding,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Share your location', style: text.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    conversationId == ChatService.meshRoomId
                        ? '#mesh is public: everyone nearby will see it.'
                        : 'Only people in $title can see it.',
                    style: text.bodyMedium?.copyWith(
                      color: conversationId == ChatService.meshRoomId
                          ? AppColors.warning
                          : AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        AppIcons.gps,
                        size: AppSizes.iconDense,
                        color: fix == null
                            ? AppColors.warning
                            : AppColors.success,
                      ),
                      const SizedBox(width: AppSizes.gap),
                      Text(gps, style: text.labelLarge),
                      if (denied) ...[
                        const Spacer(),
                        TextButton(
                          onPressed: loc.openSettings,
                          child: const Text('Settings'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSizes.gap),
            if (!liveHere)
              SwitchListTile(
                secondary: Icon(AppIcons.hide, size: AppSizes.icon),
                title: const Text('Approximate (about 1 km)'),
                subtitle: const Text(
                  'Shows the area you are in, not the exact spot',
                ),
                value: _approximate,
                onChanged: (v) {
                  AppHaptics.selection();
                  setState(() => _approximate = v);
                },
              ),
            ListTile(
              leading: Icon(AppIcons.location, size: AppSizes.icon),
              title: Text(
                _approximate
                    ? 'Send my approximate location'
                    : 'Send my current location',
              ),
              subtitle: const Text('A one-time pin'),
              onTap: () => run(
                () => loc.sendPin(conversationId, approximate: _approximate),
              ),
            ),
            if (liveHere)
              ListTile(
                leading: Icon(AppIcons.stop, size: AppSizes.icon),
                title: const Text('Stop sharing live'),
                subtitle: Text(
                  live!.untilStopped
                      ? 'Sharing until you stop'
                      : formatTimeLeft(live.until.difference(now)),
                ),
                onTap: () => run(() async {
                  await loc.stopLive();
                  return null;
                }),
              )
            else
              ListTile(
                leading: Icon(AppIcons.liveLocation, size: AppSizes.icon),
                title: const Text('Share live for 1 hour'),
                subtitle: Text(
                  liveElsewhere
                      ? 'Stops sharing in '
                            '${store.conversation(live.conversationId)?.title ?? 'the other chat'}'
                      : 'Updates every 2 minutes while LoRaChat is open',
                ),
                onTap: () => run(
                  () =>
                      loc.startLive(conversationId, approximate: _approximate),
                ),
              ),
            if (!liveHere)
              ListTile(
                leading: Icon(AppIcons.liveLocation, size: AppSizes.icon),
                title: const Text('Share live until I stop'),
                subtitle: const Text(
                  'No time limit: keeps updating every 2 minutes while '
                  'LoRaChat is open, until you tap Stop',
                ),
                onTap: () => run(
                  () => loc.startLive(
                    conversationId,
                    approximate: _approximate,
                    untilStopped: true,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
