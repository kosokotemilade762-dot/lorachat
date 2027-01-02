import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../chat/models.dart';
import '../../protocol/payloads.dart' show DisappearTimer, MessageEffect;
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import 'bubble_style.dart';
import 'delivery_status_indicator.dart';
import 'location_bubble.dart';
import 'thumbnail_bubble.dart';
import 'message_effects.dart';
import 'message_extras.dart';
import 'full_photo.dart';
import 'person_avatar.dart';
import 'poll_bubble.dart';

/// One chat bubble. Outgoing bubbles reflect [DeliveryStatus] (UI_GUIDELINES.md §1):
///   queued      ~60% opacity, arrow shrunk
///   transmitted one outward ripple
///   delivered   check with spring background (DeliveryStatusIndicator)
///   failed      horizontal shake, error color, "Tap to retry"
/// [status] is passed separately from [message] because messages are mutable:
/// the widget compares old/new status to know when to animate.
class MessageBubble extends StatefulWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.status,
    this.showSender = false,
    this.animateIn = false,
    this.onRetry,
    this.onLoadImage,
    this.photo,
    this.hasQuote = false,
    this.quoted,
    this.myUserId = 0,
    this.onLongPress,
    this.onReply,
    this.bubbleColor,
    this.onEffectSeen,
    this.nameOf,
    this.onVote,
    this.onClosePoll,
    this.onSenderTap,
  });

  final ChatMessage message;
  final DeliveryStatus status;
  final bool showSender;

  /// Incoming messages that arrive while the thread is open slide up + fade in.
  final bool animateIn;
  final VoidCallback? onRetry;

  /// Thumbnails: tap to load / try again.
  final VoidCallback? onLoadImage;

  /// The full photo behind a picture, if there is one.
  final PhotoActions? photo;

  /// True for replies: [quoted] is the original, or null if it isn't on this phone.
  final bool hasQuote;
  final ChatMessage? quoted;

  /// Your user id, to highlight your own reaction.
  final int myUserId;

  /// Long-press opens the reaction/reply menu; gets the bubble's screen rect.
  final void Function(Rect bubble)? onLongPress;

  /// Swipe right (or the menu) to reply.
  final VoidCallback? onReply;

  /// The effect played, or a hidden message was opened (DECISIONS #91).
  final VoidCallback? onEffectSeen;

  // Polls.
  final String Function(int userId)? nameOf;
  final void Function(int choice)? onVote;
  final VoidCallback? onClosePoll;

  /// Rooms: tap the sender's picture or name to open their profile.
  final VoidCallback? onSenderTap;

  /// Your own bubbles in this chat (Chat style); null = the theme's.
  final Color? bubbleColor;

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble>
    with TickerProviderStateMixin {
  late final AnimationController _ripple = AnimationController(
    vsync: this,
    duration: AppMotion.ripple,
  );
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: AppMotion.shake,
  );

  /// Goes up with every tap on Replay.
  int _replay = 0;

  /// The message itself: text (blurred while hidden), photo, place or poll.
  Widget _body(BuildContext context) {
    final m = widget.message;
    if (m.image != null) {
      return ThumbnailBubbleContent(
        message: m,
        onLoad: m.outgoing ? null : widget.onLoadImage,
        photo: widget.photo,
      );
    }
    if (m.location != null) return LocationBubbleContent(message: m);
    if (m.poll != null) {
      return PollBubbleContent(
        message: m,
        myUserId: widget.myUserId,
        nameOf: widget.nameOf ?? (_) => 'Someone',
        onVote: widget.onVote,
        onClose: m.outgoing ? widget.onClosePoll : null,
      );
    }
    final body = Text(
      m.text,
      style: Theme.of(
        context,
      ).textTheme.bodyLarge?.copyWith(color: BubbleStyle.of(context).text),
    );
    if (!m.concealed) return body;
    return HiddenText(
      onReveal: () {
        AppHaptics.effect(m.effect);
        widget.onEffectSeen?.call();
      },
      child: body,
    );
  }

  /// Small extras after the time: the disappearing clock and Replay.
  List<Widget> _tail(BuildContext context) {
    final m = widget.message;
    final style = BubbleStyle.of(context);
    final ink = m.outgoing ? style.text : style.accent;
    final canReplay =
        m.effect != MessageEffect.none && m.effect != MessageEffect.hidden;
    return [
      if (m.timer != DisappearTimer.off) ...[
        const SizedBox(width: 4),
        Icon(
          AppIcons.disappearing,
          size: AppSizes.iconTiny,
          color: style.dim,
          semanticLabel: 'Disappears ${m.timer.label} after reading',
        ),
      ],
      if (canReplay)
        Semantics(
          button: true,
          label: 'Replay ${m.effect.label}',
          excludeSemantics: true,
          onTap: () => setState(() => _replay++),
          child: InkResponse(
            radius: AppSizes.minTapTarget / 2,
            onTap: () => setState(() => _replay++),
            child: Container(
              constraints: const BoxConstraints(
                minHeight: AppSizes.minTapTarget,
                minWidth: AppSizes.minTapTarget,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    AppIcons.effect,
                    size: AppSizes.iconTiny,
                    color: ink,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    'Replay',
                    style: Theme.of(
                      context,
                    ).textTheme.labelMedium?.copyWith(color: ink),
                  ),
                ],
              ),
            ),
          ),
        ),
    ];
  }

  @override
  void didUpdateWidget(MessageBubble old) {
    super.didUpdateWidget(old);
    if (old.status == widget.status || AppMotion.reduced(context)) return;
    if (widget.status == DeliveryStatus.transmitted) _ripple.forward(from: 0);
    if (widget.status == DeliveryStatus.failed) _shake.forward(from: 0);
  }

  @override
  void dispose() {
    _ripple.dispose();
    _shake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final content = Builder(
      builder: (context) =>
          m.outgoing ? _outgoing(context) : _incoming(context),
    );
    final custom = widget.bubbleColor;
    // A failed message keeps its red bubble.
    Widget bubble =
        m.outgoing && custom != null && widget.status != DeliveryStatus.failed
        ? BubbleStyle.custom(custom, child: content)
        : BubbleStyle.standard(outgoing: m.outgoing, child: content);
    if (widget.onLongPress != null) {
      final inner =
          bubble; // the closure below must not capture `bubble` itself
      bubble = Builder(
        builder: (bubbleContext) => GestureDetector(
          onLongPress: () {
            final box = bubbleContext.findRenderObject() as RenderBox?;
            if (box == null || !box.hasSize) return;
            widget.onLongPress!(box.localToGlobal(Offset.zero) & box.size);
          },
          child: inner,
        ),
      );
    }
    if (m.effect != MessageEffect.none) {
      bubble = BubbleEffect(
        effect: m.effect,
        play: !m.effectSeen,
        replay: _replay,
        outgoing: m.outgoing,
        onPlayed: widget.onEffectSeen,
        child: bubble,
      );
    }
    final column = Column(
      crossAxisAlignment: m.outgoing
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        bubble,
        if (m.reactions.isNotEmpty)
          Transform.translate(
            offset: const Offset(0, -4),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: ReactionChips(
                reactions: m.reactions,
                myUserId: widget.myUserId,
              ),
            ),
          ),
      ],
    );
    final Widget aligned = SwipeToReply(
      onReply: widget.onReply,
      child: Align(
        alignment: m.outgoing ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.8,
          ),
          child: column,
        ),
      ),
    );
    if (!widget.animateIn) return aligned;
    if (AppMotion.reduced(context)) {
      return aligned.animate().fadeIn(duration: AppMotion.fast);
    }
    return aligned
        .animate()
        .fadeIn(duration: AppMotion.normal, curve: AppMotion.standard)
        .slideY(
          begin: 0.35,
          end: 0,
          duration: AppMotion.normal,
          curve: AppMotion.standard,
        );
  }

  Widget _incoming(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final m = widget.message;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      decoration: BoxDecoration(
        color: BubbleStyle.of(context).fill,
        borderRadius: _radius(outgoing: false),
        border: m.urgent
            ? Border.all(color: AppColors.warning, width: 1.5)
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (m.urgent) const _UrgentLabel(),
          if (widget.showSender)
            Semantics(
              button: widget.onSenderTap != null,
              hint: 'Opens their profile',
              child: InkWell(
                borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
                onTap: widget.onSenderTap,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PersonAvatar(
                        userId: m.senderUserId,
                        size: AppSizes.avatarTiny,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          m.senderName,
                          style: text.labelLarge?.copyWith(
                            color: BubbleStyle.of(context).accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (m.missedFrom != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                m.copied
                    ? 'Passed on by ${m.missedFrom}'
                    : m.missedFrom == ChatMessage.fromNet
                    ? 'Missed · from the internet'
                    : "Missed · from ${m.missedFrom}'s phone",
                style: text.labelMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          if (m.otherBoard)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                "Not from ${m.senderName}'s own board: may be someone else",
                style: text.labelMedium?.copyWith(color: AppColors.warning),
              ),
            ),
          if (widget.hasQuote)
            QuoteBlock(quoted: widget.quoted),
          _body(context),
          const SizedBox(height: 4),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                m.rssi == null
                    ? formatMessageTimes(m)
                    : '${formatMessageTimes(m)} · ${m.rssi} dBm',
                style: text.labelMedium?.copyWith(
                  color: m.delayed
                      ? AppColors.warning
                      : AppColors.textSecondary,
                ),
              ),
              ..._tail(context),
            ],
          ),
        ],
      ),
    );
  }

  Widget _outgoing(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final m = widget.message;
    final s = widget.status;
    final failed = s == DeliveryStatus.failed;
    final duration = AppMotion.adaptive(context);

    Widget body = AnimatedContainer(
      duration: duration,
      curve: AppMotion.standard,
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
      decoration: BoxDecoration(
        color: failed ? AppColors.bubbleFailed : BubbleStyle.of(context).fill,
        borderRadius: _radius(outgoing: true),
        border: Border.all(
          color: failed
              ? AppColors.error
              : m.urgent
              ? AppColors.warning
              : AppColors.transparent,
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (m.urgent) const _UrgentLabel(),
          if (widget.hasQuote)
            QuoteBlock(quoted: widget.quoted),
          _body(context),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (failed) ...[
                Text(
                  'Tap to retry',
                  style: text.labelLarge?.copyWith(
                    color: AppColors.error,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(width: AppSizes.gap),
              ] else
                // Wraps: "carried by 2 phones" is long for a narrow bubble.
                Flexible(
                  child: Text(
                    formatOutgoingTimes(m),
                    style: text.labelMedium?.copyWith(
                      color: BubbleStyle.of(context).text,
                    ),
                  ),
                ),
              ..._tail(context),
              const SizedBox(width: 4),
              DeliveryStatusIndicator(status: s),
            ],
          ),
        ],
      ),
    );

    body = AnimatedOpacity(
      opacity: s == DeliveryStatus.queued ? 0.6 : 1.0,
      duration: duration,
      child: body,
    );

    // Ripple ring behind the bubble, plus the shake offset.
    body = AnimatedBuilder(
      animation: Listenable.merge([_ripple, _shake]),
      builder: (context, child) {
        final t = _shake.value;
        final dx = _shake.isAnimating
            ? sin(t * pi * 6) * AppMotion.shakeDistance * (1 - t)
            : 0.0;
        return Transform.translate(
          offset: Offset(dx, 0),
          child: CustomPaint(
            painter: _RipplePainter(
              _ripple.value,
              _ripple.isAnimating,
              _radius(outgoing: true),
            ),
            child: child,
          ),
        );
      },
      child: body,
    );

    if (failed && widget.onRetry != null) {
      body = Semantics(
        button: true,
        label: 'Not delivered. Tap to retry',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onRetry,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: AppSizes.minTapTarget),
            child: body,
          ),
        ),
      );
    }
    return body;
  }

  static BorderRadius _radius({required bool outgoing}) => BorderRadius.only(
    topLeft: const Radius.circular(AppSizes.radius),
    topRight: const Radius.circular(AppSizes.radius),
    bottomLeft: Radius.circular(outgoing ? AppSizes.radius : 4),
    bottomRight: Radius.circular(outgoing ? 4 : AppSizes.radius),
  );
}

class _RipplePainter extends CustomPainter {
  _RipplePainter(this.t, this.active, this.radius);
  final double t;
  final bool active;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (!active || t <= 0 || t >= 1) return;
    final eased = AppMotion.rippleCurve.transform(t);
    final rrect = radius.toRRect(Offset.zero & size).inflate(4 + eased * 14);
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5 * (1 - eased) + 0.5
        ..color = AppColors.ripple.withValues(alpha: 0.7 * (1 - eased)),
    );
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.t != t || old.active != active;
}

/// "Urgent" tag on an urgent message (fix 10).
class _UrgentLabel extends StatelessWidget {
  const _UrgentLabel();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            AppIcons.warning,
            size: AppSizes.iconDense,
            color: AppColors.warning,
          ),
          const SizedBox(width: 4),
          Text(
            'Urgent',
            style: text.labelLarge?.copyWith(color: AppColors.warning),
          ),
        ],
      ),
    );
  }
}
