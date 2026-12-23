import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/chat_look.dart';

/// What's behind the messages of a chat: plain, a built-in color or
/// gradient, or your photo under a dim layer (DECISIONS #90).
class ChatBackdrop extends StatelessWidget {
  const ChatBackdrop({
    super.key,
    required this.style,
    required this.photo,
    required this.child,
  });
  final ChatStyle style;
  final Uint8List? photo;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final picture = photo;
    final built = ChatBackground.byId(style.background);
    return Stack(
      fit: StackFit.expand,
      children: [
        // The message list repaints a lot; the picture doesn't have to.
        RepaintBoundary(
          child: picture != null
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.memory(
                      picture,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) =>
                          ColoredBox(color: AppColors.background),
                    ),
                    ColoredBox(
                      color: AppColors.background.withValues(alpha: style.dim),
                    ),
                  ],
                )
              : built != null
              ? DecoratedBox(decoration: BoxDecoration(gradient: built.gradient))
              : ColoredBox(color: AppColors.background),
        ),
        child,
      ],
    );
  }
}
