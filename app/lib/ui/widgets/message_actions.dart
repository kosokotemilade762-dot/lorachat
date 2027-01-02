import 'dart:math' show max;

import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'glass.dart';

/// What the user picked in the long-press menu.
sealed class MessageAction {
  const MessageAction();
}

class ReactAction extends MessageAction {
  const ReactAction(this.reaction);
  final int reaction; // 1–6
}

class ReplyAction extends MessageAction {
  const ReplyAction();
}

class CopyAction extends MessageAction {
  const CopyAction();
}

/// Pin or unpin it for the chat.
class PinAction extends MessageAction {
  const PinAction();
}

/// Delete from this phone only.
class DeleteAction extends MessageAction {
  const DeleteAction();
}

/// Start picking several messages.
class PickMoreAction extends MessageAction {
  const PickMoreAction();
}

typedef _Item = (IconData, String, MessageAction);

/// Long-press menu: the six reactions in a pill above the message (like
/// iMessage tapbacks) plus Reply, Copy, Pin, Delete and Select. [anchor] is the bubble's rect on
/// screen. [current] is your current reaction, highlighted.
Future<MessageAction?> showMessageActions(
  BuildContext context, {
  required Rect anchor,
  required bool outgoing,
  int? current,
  bool canReact = true,
  bool canReply = true,
  bool canCopy = true,

  /// Whether it's pinned now, or null when it can't be.
  bool? pinned,
}) {
  AppHaptics.longPress();
  return showGeneralDialog<MessageAction>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: AppColors.scrim,
    transitionDuration: AppMotion.adaptive(context),
    pageBuilder: (dialogContext, _, _) => _MessageActionsLayout(
      anchor: anchor,
      outgoing: outgoing,
      current: current,
      canReact: canReact,
      items: [
        if (canReply) (AppIcons.reply, 'Reply', const ReplyAction()),
        if (canCopy) (AppIcons.copy, 'Copy', const CopyAction()),
        if (pinned != null)
          pinned
              ? (AppIcons.unpin, 'Unpin', const PinAction())
              : (AppIcons.pin, 'Pin', const PinAction()),
        (AppIcons.delete, 'Delete', const DeleteAction()),
        (AppIcons.select, 'Select', const PickMoreAction()),
      ],
    ),
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.emphasized,
        reverseCurve: AppMotion.exit,
      );
      if (AppMotion.reduced(context)) {
        return FadeTransition(opacity: animation, child: child);
      }
      return FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween(begin: 0.9, end: 1.0).animate(curved),
          alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
          child: child,
        ),
      );
    },
  );
}

class _MessageActionsLayout extends StatelessWidget {
  const _MessageActionsLayout({
    required this.anchor,
    required this.outgoing,
    required this.current,
    required this.canReact,
    required this.items,
  });
  final Rect anchor;
  final bool outgoing;
  final int? current;
  final bool canReact;
  final List<_Item> items;

  static const _barHeight = 56.0;
  double get _menuHeight => items.length * AppSizes.minTapTarget + 8;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final top = pad.top + 8;
    final bottom = size.height - pad.bottom - 8;
    // Reaction bar above the bubble if there's room, else below it. A long
    // message can reach past both edges of the screen: then at the top.
    final barAbove = anchor.top - _barHeight - 8 > pad.top;
    final double barTop = (barAbove ? anchor.top - _barHeight - 8 : anchor.bottom + 8)
        .clamp(top, max(top, bottom - _barHeight))
        .toDouble();
    final barFits =
        barAbove || anchor.bottom + 8 + _barHeight + 8 + _menuHeight <= bottom;
    final bar = barFits || !canReact ? barTop : top;
    // Menu below the bubble (or the bar) if there's room, else above.
    final below = (barAbove ? anchor.bottom : bar + _barHeight) + 8;
    final above = (barAbove ? bar : anchor.top) - _menuHeight - 8;
    final double menuTop = below + _menuHeight <= bottom
        ? below
        : above >= top
        ? above
        // Neither: next to the bar, over the bubble.
        : canReact
        ? bar + _barHeight + 8
        : max(top, bottom - _menuHeight);
    final side = AppSizes.pagePadding;
    Widget place(double top, Widget child) => Positioned(
      top: top,
      left: outgoing ? null : side,
      right: outgoing ? side : null,
      child: child,
    );
    return Stack(
      children: [
        if (canReact) place(bar, _ReactionBar(current: current)),
        place(menuTop, _Menu(items: items)),
      ],
    );
  }
}

class _ReactionBar extends StatelessWidget {
  const _ReactionBar({required this.current});
  final int? current;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return GlassSurface(
      borderRadius: BorderRadius.circular(AppSizes.radiusSheet),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var r = 1; r < Reactions.emoji.length; r++)
              Semantics(
                button: true,
                selected: r == current,
                label: r == current
                    ? 'Remove ${Reactions.names[r]}'
                    : Reactions.names[r],
                child: InkResponse(
                  onTap: () {
                    AppHaptics.selection();
                    Navigator.of(context).pop(ReactAction(r));
                  },
                  radius: AppSizes.minTapTarget / 2,
                  child: Container(
                    width: AppSizes.minTapTarget,
                    height: AppSizes.minTapTarget,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: r == current
                          ? AppColors.reactionMine
                          : AppColors.transparent,
                    ),
                    child: ExcludeSemantics(
                      child: Text(Reactions.emoji[r], style: text.titleLarge),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu({required this.items});
  final List<_Item> items;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget item(IconData icon, String label, MessageAction action) => InkWell(
      onTap: () => Navigator.of(context).pop(action),
      child: SizedBox(
        height: AppSizes.minTapTarget,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSizes.gapLarge),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: AppSizes.iconDense,
                color: AppColors.textPrimary,
              ),
              const SizedBox(width: AppSizes.gap + 4),
              Text(label, style: text.bodyLarge),
            ],
          ),
        ),
      ),
    );
    return GlassSurface(
      borderRadius: BorderRadius.circular(AppSizes.radius),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: IntrinsicWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (icon, label, action) in items)
                item(icon, label, action),
            ],
          ),
        ),
      ),
    );
  }
}
