import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../demo/demo_image.dart';
import '../../link/node_link.dart';
import '../../media/image_shrink.dart';
import '../../media/thumbnail_encoder_android.dart';
import '../../protocol/ble_message.dart';
import '../../protocol/image_payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';

/// The composer's thumbnail button (DMs only, DECISIONS #67): pick a photo,
/// shrink it to a tiny WebP, show what it will cost on the air, send.
///
/// Android only for now: iOS has no WebP encoder we can use without
/// CocoaPods (DECISIONS #68). Demo mode (and the web preview) offers a sample
/// thumbnail instead of a photo.
Future<void> showThumbnailSheet(
  BuildContext context,
  String conversationId,
) async {
  AppHaptics.selection();
  final messenger = ScaffoldMessenger.of(context);
  final isDemo = context.read<NodeLink>().isDemo;
  final encoder = platformThumbnailEncoder();

  Future<Thumbnail?>? make;
  if (encoder != null) {
    try {
      final photo = await pickPhotoAndroid();
      if (photo == null) return; // cancelled
      make = ImageShrinker(encoder).shrink(photo);
    } on PlatformException {
      messenger.showSnackBar(
        const SnackBar(content: Text('Couldn\'t read that photo')),
      );
      return;
    } on MissingPluginException {
      make = null; // no picker here (tests): same as other platforms
    }
  }
  if (make == null && isDemo) {
    make = Future.value(
      Thumbnail(
        bytes: demoThumbnail,
        width: demoThumbnailWidth,
        height: demoThumbnailHeight,
      ),
    );
  }
  if (make == null) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Sending thumbnails works on Android for now. '
          'You can still receive them here.',
        ),
      ),
    );
    return;
  }
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => ThumbnailSheet(conversationId: conversationId, make: make!),
  );
}

/// Preview of the thumbnail with its size and airtime, and a send button.
class ThumbnailSheet extends StatelessWidget {
  const ThumbnailSheet({
    super.key,
    required this.conversationId,
    required this.make,
  });
  final String conversationId;
  final Future<Thumbnail?> make;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: FutureBuilder<Thumbnail?>(
          future: make,
          builder: (context, snap) {
            final Widget body;
            if (snap.connectionState != ConnectionState.done) {
              body = _status(
                context,
                const SizedBox.square(
                  dimension: AppSizes.icon + 8,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: AppColors.accent,
                  ),
                ),
                'Making a thumbnail…',
              );
            } else if (snap.data == null) {
              body = _status(
                context,
                Icon(
                  AppIcons.imageIncomplete,
                  size: AppSizes.icon + 8,
                  color: AppColors.warning,
                ),
                'This photo can\'t be made small enough to send. '
                'Try a simpler picture.',
              );
            } else {
              body = _ready(context, snap.data!);
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Send a thumbnail', style: text.titleLarge),
                const SizedBox(height: AppSizes.gapLarge),
                body,
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _status(BuildContext context, Widget icon, String line) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSizes.gapLarge),
      child: Column(
        children: [
          icon,
          const SizedBox(height: AppSizes.gap),
          Text(
            line,
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _ready(BuildContext context, Thumbnail t) {
    final text = Theme.of(context).textTheme;
    final service = context.read<ChatService>();
    final status = service.boardStatus.value;
    final rate = status == null
        ? 'at the board\'s rate'
        : 'at ${airRateLabel(status.airRate, status.radio)}';
    final packets = imageChunkCount(t.size);
    final time = formatAbout(service.images.estimateSendTime(t.size));
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final aspect = t.width / t.height;
    const side = 160.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
            child: Image.memory(
              t.bytes,
              width: aspect >= 1 ? side : side * aspect,
              height: aspect >= 1 ? side / aspect : side,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        Text(
          'Thumbnail · ${formatBytes(t.size)} · '
          '$packets ${packets == 1 ? 'packet' : 'packets'} · '
          '$time $rate',
          textAlign: TextAlign.center,
          style: text.bodyLarge,
        ),
        const SizedBox(height: 4),
        Text(
          'A tiny ${t.width}×${t.height} picture. They tap to load it, so it '
          'only uses airtime if they want it.',
          textAlign: TextAlign.center,
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        if (status != null && status.airRate == AirRate.kbps2_4) ...[
          const SizedBox(height: AppSizes.gap),
          Text(
            'Your board is on the slowest rate, '
            '${airRateLabel(status.airRate, status.radio)}: this takes a '
            'while and keeps the channel busy.',
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: AppColors.warning),
          ),
        ],
        const SizedBox(height: AppSizes.gapLarge),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(AppSizes.minTapTarget),
          ),
          icon: Icon(AppIcons.send, size: AppSizes.icon),
          label: const Text('Send thumbnail'),
          onPressed: () async {
            nav.pop();
            final error = await service.sendImage(conversationId, t);
            if (error != null) {
              messenger.showSnackBar(SnackBar(content: Text(error)));
            } else {
              AppHaptics.send();
            }
          },
        ),
      ],
    );
  }
}
