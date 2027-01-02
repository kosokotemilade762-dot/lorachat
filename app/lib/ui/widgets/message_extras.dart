import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'bubble_style.dart';

/// Who a quoted message is from, as shown in a quote or "Replying to" bar.
String quotedSender(ChatMessage m) => m.outgoing ? 'You' : m.senderName;

/// The quoted message shown at the top of a reply bubble (PROTOCOL.md §3.6.1).
/// [quoted] is null when the original isn't on this phone (e.g. it arrived
/// before you joined the room).
class QuoteBlock extends StatelessWidget {
  const QuoteBlock({super.key, required this.quoted});
  final ChatMessage? quoted;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final q = quoted;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: BoxDecoration(
        color: BubbleStyle.of(context).quote,
        borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
        border: Border(
          left: BorderSide(color: BubbleStyle.of(context).accent, width: 3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            q == null ? 'Reply' : quotedSender(q),
            style: text.labelLarge?.copyWith(
              color: BubbleStyle.of(context).accent,
            ),
          ),
          Text(
            q == null ? 'Original message not on this phone' : q.preview,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: text.bodyMedium?.copyWith(
              color: BubbleStyle.of(context).dim,
              fontStyle: q == null ? FontStyle.italic : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// Reaction chips under a bubble: one per reaction kind, with a count when
/// more than one person picked it. Your own reaction is highlighted.
class ReactionChips extends StatelessWidget {
  const ReactionChips({
    super.key,
    required this.reactions,
    required this.myUserId,
    this.onTap,
  });
  final Map<int, int> reactions;
  final int myUserId;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (reactions.isEmpty) return const SizedBox.shrink();
    final counts = <int, int>{};
    for (final r in reactions.values) {
      counts[r] = (counts[r] ?? 0) + 1;
    }
    final mine = reactions[myUserId];
    final kinds = counts.keys.toList()..sort();
    final text = Theme.of(context).textTheme;
    final label = kinds
        .map((k) => '${counts[k]} ${Reactions.names[k]}')
        .join(', ');
    return Semantics(
      label: 'Reactions: $label',
      button: onTap != null,
      child: GestureDetector(
        onTap: onTap,
        child: Wrap(
          spacing: 4,
          children: [
            for (final k in kinds)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: k == mine
                      ? AppColors.reactionMine
                      : AppColors.reactionChip,
                  borderRadius: BorderRadius.circular(AppSizes.radius),
                  border: Border.all(
                    color: k == mine ? AppColors.accent : AppColors.outline,
                  ),
                ),
                child: Text(
                  counts[k]! > 1
                      ? '${Reactions.emoji[k]} ${counts[k]}'
                      : Reactions.emoji[k],
                  style: text.labelMedium,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Swipe a bubble to the right to reply to it. A reply arrow fades in behind
/// the bubble; crossing [AppMotion.swipeReplyDistance] gives a haptic tick,
/// and letting go past it calls [onReply]. The bubble springs back either way.
class SwipeToReply extends StatefulWidget {
  const SwipeToReply({super.key, required this.child, required this.onReply});
  final Widget child;
  final VoidCallback? onReply;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply>
    with SingleTickerProviderStateMixin {
  late final AnimationController _back = AnimationController.unbounded(
    vsync: this,
  )..addListener(() => setState(() => _dx = _back.value));
  double _dx = 0;
  bool _armed = false;

  static const _max = AppMotion.swipeReplyDistance * 1.4;

  void _update(DragUpdateDetails d) {
    _back.stop();
    setState(() => _dx = (_dx + d.delta.dx).clamp(0.0, _max));
    final armed = _dx >= AppMotion.swipeReplyDistance;
    if (armed && !_armed) AppHaptics.swipeReply();
    _armed = armed;
  }

  void _end([DragEndDetails? _]) {
    if (_armed) widget.onReply?.call();
    _armed = false;
    if (AppMotion.reduced(context)) {
      setState(() => _dx = 0);
      return;
    }
    _back.value = _dx;
    _back.animateWith(SpringSimulation(AppMotion.springSnappy, _dx, 0, 0));
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onReply == null) return widget.child;
    final progress = (_dx / AppMotion.swipeReplyDistance).clamp(0.0, 1.0);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _end,
      child: Listener(
        behavior: HitTestBehavior.translucent, // beside the bubble too
        // The system took the touch away (a call, a gesture): that also ends
        // the drag, but it isn't you letting go.
        onPointerCancel: (_) => _armed = false,
        child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          Opacity(
            opacity: progress,
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(
                AppIcons.reply,
                size: AppSizes.icon,
                color: _armed ? AppColors.accent : AppColors.textSecondary,
              ),
            ),
          ),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
      ),
    );
  }
}
