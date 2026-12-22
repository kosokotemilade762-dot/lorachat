import 'package:flutter/material.dart';

import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'bubble_style.dart';

/// A poll inside a bubble: tap a choice to vote, tap another to change it.
class PollBubbleContent extends StatelessWidget {
  const PollBubbleContent({
    super.key,
    required this.message,
    required this.myUserId,
    required this.nameOf,
    this.onVote,
    this.onClose,
  });
  final ChatMessage message;
  final int myUserId;
  final String Function(int userId) nameOf;

  /// Null while no board is connected.
  final void Function(int choice)? onVote;

  /// Only for the person who sent it.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final p = message.poll!;
    final text = Theme.of(context).textTheme;
    final style = BubbleStyle.of(context);
    final counts = p.counts;
    final total = counts.fold(0, (a, b) => a + b);
    final mine = p.votes[myUserId]?.$1;
    final ink = _ink(style);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.poll, size: AppSizes.iconDense, color: ink),
            const SizedBox(width: 6),
            Text(
              p.closed ? 'Poll · closed' : 'Poll',
              style: text.labelLarge?.copyWith(color: ink),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          p.question,
          style: text.titleMedium?.copyWith(color: style.text),
        ),
        const SizedBox(height: AppSizes.gap),
        for (var i = 0; i < p.choices.length; i++)
          _choice(context, p, i, i < counts.length ? counts[i] : 0, total, mine),
        const SizedBox(height: 4),
        Text(
          p.closed
              ? 'Final result, counted on ${message.outgoing ? 'your' : "${message.senderName}'s"} phone'
              : total == 0
              ? 'No votes heard yet'
              : '$total ${total == 1 ? 'vote' : 'votes'} this phone has heard',
          style: text.labelMedium?.copyWith(color: style.dim),
        ),
        if (!p.closed && onClose != null)
          TextButton(
            onPressed: onClose,
            style: TextButton.styleFrom(
              foregroundColor: ink,
              minimumSize: const Size(0, AppSizes.minTapTarget),
              padding: EdgeInsets.zero,
            ),
            child: const Text('Close poll'),
          ),
      ],
    );
  }

  /// The accent is too close to your own bubbles' color to read.
  Color _ink(BubbleStyle style) =>
      message.outgoing ? style.text : style.accent;

  Widget _choice(
    BuildContext context,
    PollState p,
    int i,
    int count,
    int total,
    int? mine,
  ) {
    final text = Theme.of(context).textTheme;
    final style = BubbleStyle.of(context);
    final picked = mine == i;
    final names = p.votersOf(i).map((u) => u == myUserId ? 'You' : nameOf(u));
    final enabled = !p.closed && onVote != null;
    return Semantics(
      button: enabled,
      selected: picked,
      label:
          '${p.choices[i]}, $count ${count == 1 ? 'vote' : 'votes'}'
          '${names.isEmpty ? '' : ': ${names.join(', ')}'}',
      excludeSemantics: true,
      onTap: enabled ? () => onVote!(i) : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
        onTap: enabled && !picked
            ? () {
                AppHaptics.selection();
                onVote!(i);
              }
            : null,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 5),
          constraints: const BoxConstraints(minHeight: AppSizes.minTapTarget),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                children: [
                  Icon(
                    picked ? AppIcons.selected : AppIcons.unselected,
                    size: AppSizes.iconDense,
                    color: _ink(style),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      p.choices[i],
                      style: text.bodyLarge?.copyWith(color: style.text),
                    ),
                  ),
                  const SizedBox(width: AppSizes.gap),
                  Text(
                    '$count',
                    style: text.labelLarge?.copyWith(color: style.text),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: total == 0 ? 0 : count / total),
                  duration: AppMotion.adaptive(context),
                  builder: (_, v, _) => LinearProgressIndicator(
                    value: v,
                    minHeight: 6,
                    color: style.accent,
                    backgroundColor: style.quote,
                  ),
                ),
              ),
              if (names.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    names.join(', '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.labelMedium?.copyWith(color: style.dim),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Ada turned on disappearing messages": a small line between bubbles.
class NoticeRow extends StatelessWidget {
  const NoticeRow({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(AppSizes.radius),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: AppColors.textPrimary,
        ),
      ),
    ),
  );
}
