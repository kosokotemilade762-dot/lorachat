import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../media/thumbnail_enhancements.dart';
import '../../profile/avatar_code.dart';
import '../../profile/profile_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../routes.dart';
import 'avatar_art.dart';
import 'empty_state.dart';
import 'mascot_view.dart';

/// Every loaded photo in your chat with [userId], both directions, newest
/// first. Deleted and disappeared ones are gone from here too.
List<ChatMessage> photosWith(ChatStore store, int userId) {
  final c = store.conversation('dm:$userId');
  if (c == null) return const [];
  return [
    for (final m in store.visibleMessages(c).toList().reversed)
      if (m.image?.bytes != null) m,
  ];
}

/// The picture to show for [m]: the enhanced one if you made it.
ImageProvider photoImage(ChatMessage m) {
  final e = ThumbnailEnhancements.instance.of(m);
  final better = e?.status == EnhanceStatus.done && e!.showEnhanced
      ? e.result?.png
      : null;
  return MemoryImage(better ?? m.image!.bytes!);
}

/// The photos you two sent each other as a mosaic, or both avatars at a show
/// until there are any (DECISIONS #93).
class PhotoCollage extends StatelessWidget {
  const PhotoCollage({super.key, required this.userId, required this.photos});
  final int userId;
  final List<ChatMessage> photos;

  static const _columns = 3;
  static const _gap = 4.0;

  @override
  Widget build(BuildContext context) {
    if (photos.isEmpty) {
      final profiles = context.watch<ProfileService?>();
      final me = context.read<ChatStore>().me.userId;
      AvatarCode of(int id) =>
          profiles?.avatarOf(id) ?? AvatarCode.fromUserId(id);
      return Semantics(
        image: true,
        label: 'Both of your avatars at a show together. No photos yet',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(AppSizes.radius),
              child: HangoutArt(left: of(me), right: of(userId)),
            ),
            const SizedBox(height: 4),
            Text(
              'Photos you send each other show up here.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final cell = (box.maxWidth - _gap * (_columns - 1)) / _columns;
        final big = cell * 2 + _gap;
        Widget tile(int i, double w, double h) => _tile(context, i, w, h);
        // One wide picture, two next to each other, or a big one with a
        // column beside it and rows of three below.
        return switch (photos.length) {
          1 => tile(0, box.maxWidth, box.maxWidth * 0.62),
          2 => Row(
            children: [
              tile(0, (box.maxWidth - _gap) / 2, big * 0.8),
              const SizedBox(width: _gap),
              tile(1, (box.maxWidth - _gap) / 2, big * 0.8),
            ],
          ),
          _ => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  tile(0, big, big),
                  const SizedBox(width: _gap),
                  Column(
                    children: [
                      tile(1, cell, cell),
                      const SizedBox(height: _gap),
                      tile(2, cell, cell),
                    ],
                  ),
                ],
              ),
              if (photos.length > 3)
                Padding(
                  padding: const EdgeInsets.only(top: _gap),
                  child: Wrap(
                    spacing: _gap,
                    runSpacing: _gap,
                    children: [
                      for (var i = 3; i < photos.length; i++)
                        tile(i, cell, cell),
                    ],
                  ),
                ),
            ],
          ),
        };
      },
    );
  }

  Widget _tile(BuildContext context, int i, double w, double h) => Semantics(
    button: true,
    image: true,
    label: 'Photo ${i + 1} of ${photos.length}. Tap to view',
    child: GestureDetector(
      onTap: () => Navigator.of(context).push(
        slideRoute<void>(PhotoViewer(userId: userId, photos: photos, start: i)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
        child: ListenableBuilder(
          listenable: ThumbnailEnhancements.instance,
          builder: (_, _) => Image(
            image: photoImage(photos[i]),
            width: w,
            height: h,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
          ),
        ),
      ),
    ),
  );
}

/// One photo at a time, swipe for the next.
class PhotoViewer extends StatefulWidget {
  const PhotoViewer({
    super.key,
    required this.userId,
    required this.photos,
    required this.start,
  });
  final int userId;
  final List<ChatMessage> photos;
  final int start;

  @override
  State<PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<PhotoViewer> {
  late final _pages = PageController(initialPage: widget.start);
  late int _at = widget.start;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A disappearing photo leaves an open viewer too.
    final here = photosWith(context.watch<ChatStore>(), widget.userId);
    final photos = widget.photos.where(here.contains).toList();
    if (photos.isEmpty) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: EmptyState(
              illustration: const MascotView(pose: MascotPose.waiting),
              title: 'This photo is gone',
              actionLabel: 'Close',
              onAction: () => Navigator.of(context).maybePop(),
            ),
          ),
        ),
      );
    }
    final at = _at.clamp(0, photos.length - 1);
    final m = photos[at];
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).maybePop(),
                constraints: const BoxConstraints.tightFor(
                  width: AppSizes.minTapTarget,
                  height: AppSizes.minTapTarget,
                ),
                icon: Icon(
                  AppIcons.close,
                  size: AppSizes.icon,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pages,
                itemCount: photos.length,
                onPageChanged: (i) => setState(() => _at = i),
                itemBuilder: (_, i) => InteractiveViewer(
                  child: Center(
                    child: Image(
                      image: photoImage(photos[i]),
                      width: double.infinity,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSizes.pagePadding),
              child: Text(
                '${m.outgoing ? 'You' : m.senderName} · ${formatDay(m.at)} '
                '${formatTime(m.at)} · ${at + 1} of ${photos.length}',
                style: text.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
