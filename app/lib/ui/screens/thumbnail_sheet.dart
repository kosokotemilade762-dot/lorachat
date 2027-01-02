import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/models.dart';
import '../../demo/demo_image.dart';
import '../../link/node_link.dart';
import '../../media/image_shrink.dart';
import '../../media/photo_encoder.dart';
import '../../media/thumbnail_encoder_native.dart';
import '../../protocol/ble_message.dart';
import '../../protocol/image_payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../format.dart';

/// The composer's picture button (DMs only, DECISIONS #67): pick a photo,
/// shrink it to a tiny WebP, show what it will cost on the air, send. The full
/// photo goes along for when the phones are close (DECISIONS #133).
///
/// Works on Android and iPhone (DECISIONS #68, #84). Demo mode (and the web
/// preview) offers a sample thumbnail instead of a photo.
Future<void> showThumbnailSheet(
  BuildContext context,
  String conversationId,
) async {
  AppHaptics.selection();
  final messenger = ScaffoldMessenger.of(context);
  final isDemo = context.read<NodeLink>().isDemo;
  final encoder = platformThumbnailEncoder();

  Future<Thumbnail?>? make;
  Future<FullPhoto?>? full;
  if (encoder != null) {
    try {
      final photo = await pickPhoto();
      if (photo == null) return; // cancelled
      make = ImageShrinker(encoder).shrink(photo);
      full = make.then((_) => PhotoEncoder(encoder).make(photo));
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
          'Sending thumbnails needs an Android phone or an iPhone. '
          'You can still receive them here.',
        ),
      ),
    );
    return;
  }
  if (!context.mounted) return;
  await showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => ThumbnailSheet(
      conversationId: conversationId,
      make: make!,
      full: full,
    ),
  );
}

/// Preview of the thumbnail with its size and airtime, and a send button.
class ThumbnailSheet extends StatelessWidget {
  const ThumbnailSheet({
    super.key,
    required this.conversationId,
    required this.make,
    this.full,
  });
  final String conversationId;
  final Future<Thumbnail?> make;

  /// The same photo in full; null if this phone can't make one.
  final Future<FullPhoto?>? full;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: FutureBuilder<Thumbnail?>(
          future: make,
          builder: (context, snap) {
            final Widget body;
            if (snap.connectionState != ConnectionState.done) {
              body = _status(
                context,
                SizedBox.square(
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
              body = FutureBuilder<FullPhoto?>(
                future: full,
                builder: (context, photo) => _ready(
                  context,
                  snap.data!,
                  photo.data,
                  busy: photo.connectionState == ConnectionState.waiting,
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  full == null ? 'Send a thumbnail' : 'Send a photo',
                  style: text.titleLarge,
                ),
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

  Widget _ready(
    BuildContext context,
    Thumbnail t,
    FullPhoto? photo, {
    required bool busy,
  }) {
    final text = Theme.of(context).textTheme;
    final service = context.read<ChatService>();
    context.watch<NodeLink>(); // they may come close, or walk away
    final conv = service.store.conversation(conversationId);
    final near =
        photo != null &&
        conv?.peerUserId != null &&
        service.isNear(conv!.peerUserId!);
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
              photo?.bytes ?? t.bytes,
              gaplessPlayback: true,
              width: aspect >= 1 ? side : side * aspect,
              height: aspect >= 1 ? side / aspect : side,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        Text(
          near
              ? 'Photo · ${formatBytes(photo.bytes.length)}'
              : 'Thumbnail · ${formatBytes(t.size)} · '
                    '$packets ${packets == 1 ? 'packet' : 'packets'} · '
                    '$time $rate',
          textAlign: TextAlign.center,
          style: text.bodyLarge,
        ),
        const SizedBox(height: 4),
        Text(
          near
              ? 'Goes straight to ${conv.title} over Bluetooth.'
              : 'A tiny ${t.width}×${t.height} picture. They tap to load it, so '
                    'it only uses airtime if they want it.'
                    '${photo == null ? '' : ' The full photo '
                              '(${formatBytes(photo.bytes.length)}) follows '
                              'once your phones are close.'}',
          textAlign: TextAlign.center,
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        if (!near && status != null && status.airRate == AirRate.kbps2_4) ...[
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
          label: Text(
            busy
                ? 'Making the photo…'
                : photo == null
                ? 'Send thumbnail'
                : 'Send photo',
          ),
          onPressed: busy
              ? null
              : () async {
            nav.pop();
            final error = await service.sendImage(
              conversationId,
              t,
              photo: photo,
            );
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
