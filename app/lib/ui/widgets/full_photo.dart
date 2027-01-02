import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';

/// What a chat screen lets you do with the full photo behind a picture.
class PhotoActions {
  const PhotoActions({
    required this.near,
    required this.read,
    required this.get,
  });

  /// The other phone is linked right now.
  final bool near;

  /// The photo from the database, once it is complete.
  final Future<Uint8List?> Function() read;

  /// Fetch it (again).
  final VoidCallback get;
}

/// Where a photo from [name] is, or null if there is nothing to say.
String? photoLine(SharedPhoto p, String name, {required bool near}) {
  if (near && p.paused) return 'Loading stopped';
  final part = p.received == 0 ? '' : ' · ${p.received * 100 ~/ p.pieces}%';
  return switch (p.state) {
    PhotoState.complete || PhotoState.offered => null,
    PhotoState.failed => 'The photo arrived broken',
    PhotoState.waiting || PhotoState.loading =>
      near ? 'Loading photo$part' : 'Waiting for $name to be close$part',
  };
}

/// Shows a saved photo; [preview] until it is read.
class SavedPhotoView extends StatefulWidget {
  const SavedPhotoView({
    super.key,
    required this.read,
    required this.preview,
    this.fit = BoxFit.cover,
    this.cacheWidth,
  });
  final Future<Uint8List?> Function() read;
  final Widget preview;
  final BoxFit fit;
  final int? cacheWidth;

  @override
  State<SavedPhotoView> createState() => _SavedPhotoViewState();
}

class _SavedPhotoViewState extends State<SavedPhotoView> {
  late final Future<Uint8List?> _bytes = widget.read();

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (context, snap) => switch (snap.data) {
      null => widget.preview,
      final bytes => Image.memory(
        bytes,
        fit: widget.fit,
        gaplessPlayback: true,
        cacheWidth: widget.cacheWidth,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => widget.preview,
      ),
    },
  );
}

/// One photo on the whole screen; pinch to zoom.
class FullPhotoScreen extends StatelessWidget {
  const FullPhotoScreen({super.key, required this.read});
  final Future<Uint8List?> Function() read;

  @override
  Widget build(BuildContext context) => Scaffold(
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
            child: InteractiveViewer(
              maxScale: 5,
              child: Center(
                child: Semantics(
                  image: true,
                  label: 'Photo',
                  child: SavedPhotoView(
                    read: read,
                    fit: BoxFit.contain,
                    preview: Icon(
                      AppIcons.image,
                      size: AppSizes.minTapTarget,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
