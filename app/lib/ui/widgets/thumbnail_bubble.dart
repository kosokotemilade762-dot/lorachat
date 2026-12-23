import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../media/image_enhancer.dart';
import '../../media/thumbnail_enhancements.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import 'bubble_style.dart';

/// What a thumbnail message shows inside its bubble (DECISIONS #67):
/// - theirs, not loaded: a tile with "Tap to load" (nothing is sent until
///   you tap, so thumbnails never use airtime on their own);
/// - loading: a progress ring of chunks received;
/// - done: the picture;
/// - incomplete: what's missing, and "Tap to try again".
/// Always called a "thumbnail", never a photo: it's 64 pixels across.
///
/// A received thumbnail that's complete also gets "Enhance" (DECISIONS #87):
/// it's upscaled on the phone, offline, and can be switched back to the
/// original. The caption says when what you see is AI-enhanced.
class ThumbnailBubbleContent extends StatelessWidget {
  const ThumbnailBubbleContent({
    super.key,
    required this.message,
    this.onLoad,
    this.enhancements,
  });
  final ChatMessage message;

  /// Where enhance results live; the app-wide one if null (tests pass their own).
  final ThumbnailEnhancements? enhancements;

  /// Ask the sender for the chunks (tap on "load" or "try again").
  final VoidCallback? onLoad;

  /// The thumbnail is drawn this wide (or this tall, if it's portrait).
  static const displaySide = 168.0;

  @override
  Widget build(BuildContext context) {
    final enh = enhancements ?? ThumbnailEnhancements.instance;
    return ListenableBuilder(
      listenable: enh,
      builder: (context, _) => _content(context, enh),
    );
  }

  Widget _content(BuildContext context, ThumbnailEnhancements enh) {
    final img = message.image!;
    final canEnhance =
        !message.outgoing &&
        img.state == ImageState.complete &&
        img.bytes != null;
    final enhancement = canEnhance ? enh.of(message) : null;
    final shown =
        enhancement != null &&
            enhancement.status == EnhanceStatus.done &&
            enhancement.showEnhanced
        ? enhancement.result
        : null;
    final aspect = img.width / img.height;
    final w = aspect >= 1 ? displaySide : displaySide * aspect;
    final h = aspect >= 1 ? displaySide / aspect : displaySide;
    final text = Theme.of(context).textTheme;

    final tile = ClipRRect(
      borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
      child: SizedBox(
        width: w,
        height: h,
        child: AnimatedSwitcher(
          duration: AppMotion.adaptive(context),
          // Fill the tile (the default layout would centre a 64-px image).
          layoutBuilder: (current, previous) =>
              Stack(fit: StackFit.expand, children: [...previous, ?current]),
          child: KeyedSubtree(
            key: ValueKey((img.state, shown != null)),
            child: _tile(context, img, shown),
          ),
        ),
      ),
    );

    final tappable =
        !message.outgoing &&
        onLoad != null &&
        (img.state == ImageState.offered || img.state == ImageState.incomplete);
    return Column(
      crossAxisAlignment: message.outgoing
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tappable)
          Semantics(
            button: true,
            label: img.state == ImageState.offered
                ? 'Thumbnail. Tap to load'
                : 'Thumbnail incomplete. Tap to try again',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onLoad,
              child: tile,
            ),
          )
        else
          Semantics(image: true, label: _semanticLabel(img), child: tile),
        const SizedBox(height: 4),
        Text(
          'Thumbnail · ${formatBytes(img.size)}${_enhancedTag(shown)}',
          style: text.labelMedium?.copyWith(color: BubbleStyle.of(context).text),
        ),
        if (canEnhance) _enhanceAction(context, enh, enhancement),
      ],
    );
  }

  String _enhancedTag(EnhancedImage? shown) => switch (shown?.method) {
    EnhanceMethod.ai => ' · AI enhanced',
    EnhanceMethod.classic => ' · Enhanced',
    null => '',
  };

  /// "Enhance" / "Enhancing…" / "Show original" / "Show enhanced".
  Widget _enhanceAction(
    BuildContext context,
    ThumbnailEnhancements enh,
    ThumbnailEnhancement? e,
  ) {
    final text = Theme.of(context).textTheme;
    final String label;
    VoidCallback? onTap;
    switch (e?.status) {
      case null:
        label = 'Enhance';
        onTap = () => enh.enhance(message);
      case EnhanceStatus.working:
        label = 'Enhancing…';
      case EnhanceStatus.failed:
        label = 'Couldn\'t enhance · Try again';
        onTap = () => enh.enhance(message);
      case EnhanceStatus.done:
        label = e!.showEnhanced ? 'Show original' : 'Show enhanced';
        onTap = () => enh.toggle(message);
    }
    final action = onTap;
    final style = text.labelLarge?.copyWith(
      color: action == null
          ? BubbleStyle.of(context).text
          : BubbleStyle.of(context).accent,
    );
    if (action == null) {
      return Semantics(liveRegion: true, child: Text(label, style: style));
    }
    void run() {
      AppHaptics.selection();
      action();
    }

    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: run,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: run,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppSizes.minTapTarget,
            minWidth: AppSizes.minTapTarget,
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            heightFactor: 1,
            child: Text(label, style: style),
          ),
        ),
      ),
    );
  }

  String _semanticLabel(SharedImage img) => switch (img.state) {
    ImageState.complete => 'Thumbnail',
    ImageState.loading => 'Thumbnail loading, ${img.received} of ${img.chunks}',
    ImageState.failed => 'Thumbnail could not be opened',
    _ => 'Thumbnail',
  };

  Widget _tile(BuildContext context, SharedImage img, EnhancedImage? shown) {
    if (shown != null) {
      return Image.memory(
        shown.png,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.high,
      );
    }
    final bytes = img.bytes;
    if (img.state == ImageState.complete && bytes != null) {
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        // Smooth scaling: a 64-px image shown at ~2.5x.
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => _placeholder(
          context,
          icon: AppIcons.imageIncomplete,
          line: 'Can\'t show this thumbnail',
        ),
      );
    }
    return switch (img.state) {
      ImageState.loading => _placeholder(
        context,
        center: _ProgressRing(img: img),
        line: 'Loading ${img.received}/${img.chunks}',
      ),
      ImageState.incomplete => _placeholder(
        context,
        icon: AppIcons.imageIncomplete,
        line: 'Incomplete (${img.received}/${img.chunks})',
        action: 'Tap to try again',
        warn: true,
      ),
      ImageState.failed => _placeholder(
        context,
        icon: AppIcons.imageIncomplete,
        line: 'Couldn\'t open it',
        warn: true,
      ),
      _ => _placeholder(
        context,
        icon: AppIcons.image,
        line: 'Thumbnail',
        action: 'Tap to load',
      ),
    };
  }

  Widget _placeholder(
    BuildContext context, {
    IconData? icon,
    Widget? center,
    required String line,
    String? action,
    bool warn = false,
  }) {
    final text = Theme.of(context).textTheme;
    final color = warn ? AppColors.warning : AppColors.textPrimary;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.surfaceRaised, AppColors.surface],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            center ?? Icon(icon, size: AppSizes.icon + 8, color: color),
            const SizedBox(height: 6),
            Text(line, style: text.labelMedium?.copyWith(color: color)),
            if (action != null)
              Text(
                action,
                style: text.labelLarge?.copyWith(color: AppColors.accent),
              ),
          ],
        ),
      ),
    );
  }
}

/// Progress of a thumbnail that's loading: one ring, filling as chunks
/// arrive. Moves smoothly between values (a short fade with reduce motion).
class _ProgressRing extends StatelessWidget {
  const _ProgressRing({required this.img});
  final SharedImage img;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: img.progress),
      duration: AppMotion.adaptive(context),
      curve: AppMotion.standard,
      builder: (context, v, _) => SizedBox.square(
        dimension: AppSizes.icon + 12,
        child: CircularProgressIndicator(
          value: v,
          strokeWidth: 3,
          color: AppColors.accent,
          backgroundColor: AppColors.outline,
        ),
      ),
    );
  }
}
