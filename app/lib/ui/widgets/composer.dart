import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/models.dart';
import '../../protocol/payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'message_extras.dart';

/// Rejects edits that would exceed [maxBytes] UTF-8 bytes (LoRa packet budget).
/// A draft that is too long already (a reply has less room) can get shorter.
class Utf8LengthLimitingFormatter extends TextInputFormatter {
  Utf8LengthLimitingFormatter(this.maxBytes);
  final int maxBytes;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final n = utf8.encode(newValue.text).length;
    return n <= maxBytes || n < utf8.encode(oldValue.text).length
        ? newValue
        : oldValue;
  }
}

/// Text field + send button. Shows a byte counter near the 140-byte limit.
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.enabled,
    this.disabledHint = 'Connect a board to send',
    required this.onSend,
    this.replyingTo,
    this.onCancelReply,
    this.onLocation,
    this.onAttach,
    this.onPoll,
    required this.onSendOptions,
    this.canBeUrgent = true,
    this.controller,
  });

  /// Urgent is among the send options (not in #mesh). It drops the reply, so it
  /// has the full room.
  final bool canBeUrgent;

  /// Holds the draft; the chat keeps it while the composer is hidden.
  final TextEditingController? controller;
  final bool enabled;
  final String disabledHint;

  /// Long-press on Send: pick an effect or Urgent. True if it was sent.
  final Future<bool> Function(String text) onSendOptions;

  /// The poll button (private rooms only).
  final VoidCallback? onPoll;

  /// The pin button: share your location in this chat (Phase 6c).
  final VoidCallback? onLocation;

  /// The thumbnail button (DMs only, DECISIONS #67).
  final VoidCallback? onAttach;

  /// The message being replied to; shows a "Replying to" bar above the field.
  final ChatMessage? replyingTo;
  final VoidCallback? onCancelReply;

  /// Returns true if the text was accepted (the field is then cleared).
  final Future<bool> Function(String text) onSend;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  late final _controller = widget.controller ?? TextEditingController();
  final _focus = FocusNode();
  int _bytes = 0;

  @override
  void didUpdateWidget(Composer old) {
    super.didUpdateWidget(old);
    // Picking a message to reply to puts the cursor in the field.
    if (widget.replyingTo != null && widget.replyingTo != old.replyingTo) {
      _focus.requestFocus();
    }
  }

  @override
  void initState() {
    super.initState();
    _bytes = _length;
    _controller.addListener(_count);
  }

  /// Of what would be sent.
  int get _length => utf8.encode(_controller.text.trim()).length;

  void _count() {
    final n = _length;
    if (n != _bytes) setState(() => _bytes = n);
  }

  /// Empties the field after a send, unless you've typed on meanwhile.
  void _sent(String text) {
    if (mounted && _controller.text.trim() == text) _controller.clear();
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.removeListener(_count);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  /// Bytes that fit: a reply leaves a little less room.
  int get _most => widget.replyingTo == null ? maxTextBytes : maxReplyBytes;

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || !widget.enabled) return;
    AppHaptics.send();
    if (await widget.onSend(text)) _sent(text);
  }

  Future<void> _sendOptions() async {
    final text = _controller.text.trim();
    if (text.isEmpty || !widget.enabled) return;
    AppHaptics.longPress();
    if (await widget.onSendOptions(text)) _sent(text);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final canSend = widget.enabled && _bytes > 0 && _bytes <= _most;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSize(
              duration: AppMotion.adaptive(context),
              curve: AppMotion.standard,
              alignment: Alignment.bottomCenter,
              child: widget.replyingTo == null
                  ? const SizedBox(width: double.infinity)
                  : _replyBar(context, widget.replyingTo!),
            ),
            _inputRow(context, text, canSend),
          ],
        ),
      ),
    );
  }

  Widget _replyBar(BuildContext context, ChatMessage m) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(
            AppIcons.reply,
            size: AppSizes.iconDense,
            color: AppColors.accent,
          ),
          const SizedBox(width: AppSizes.gap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Replying to ${quotedSender(m)}',
                  style: text.labelLarge?.copyWith(color: AppColors.accent),
                ),
                Text(
                  m.preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Cancel reply',
            onPressed: widget.onCancelReply,
            icon: Icon(
              AppIcons.close,
              size: AppSizes.iconDense,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _inputRow(BuildContext context, TextTheme text, bool canSend) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (widget.onLocation != null)
          IconButton(
            tooltip: 'Share location',
            onPressed: widget.enabled ? widget.onLocation : null,
            constraints: const BoxConstraints.tightFor(
              width: AppSizes.minTapTarget,
              height: AppSizes.minTapTarget + 4,
            ),
            icon: Icon(
              AppIcons.location,
              size: AppSizes.icon,
              color: widget.enabled
                  ? AppColors.textPrimary
                  : AppColors.textSecondary,
            ),
          ),
        if (widget.onAttach != null)
          IconButton(
            tooltip: 'Send a thumbnail',
            onPressed: widget.enabled ? widget.onAttach : null,
            constraints: const BoxConstraints.tightFor(
              width: AppSizes.minTapTarget,
              height: AppSizes.minTapTarget + 4,
            ),
            icon: Icon(
              AppIcons.image,
              size: AppSizes.icon,
              color: widget.enabled
                  ? AppColors.textPrimary
                  : AppColors.textSecondary,
            ),
          ),
        if (widget.onPoll != null)
          IconButton(
            tooltip: 'Send a poll',
            onPressed: widget.enabled ? widget.onPoll : null,
            constraints: const BoxConstraints.tightFor(
              width: AppSizes.minTapTarget,
              height: AppSizes.minTapTarget + 4,
            ),
            icon: Icon(
              AppIcons.poll,
              size: AppSizes.icon,
              color: widget.enabled
                  ? AppColors.textPrimary
                  : AppColors.textSecondary,
            ),
          ),
        Expanded(
          child: TextField(
            controller: _controller,
            focusNode: _focus,
            enabled: widget.enabled,
            minLines: 1,
            maxLines: 4,
            style: text.bodyLarge,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            inputFormatters: [Utf8LengthLimitingFormatter(_most)],
            decoration: InputDecoration(
              hintText: widget.enabled ? 'Message' : widget.disabledHint,
              counterText: '',
              suffixText: _bytes > _most - 40
                  ? '$_bytes/$_most'
                  : null,
              suffixStyle: text.labelMedium?.copyWith(
                color: _bytes >= _most
                    ? AppColors.warning
                    : AppColors.textSecondary,
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSizes.gap),
        AnimatedOpacity(
          opacity: canSend ? 1 : 0.4,
          duration: AppMotion.fast,
          child: Semantics(
            button: true,
            label: 'Send',
            hint: 'Long-press for effects and urgent',
            onLongPressHint: 'Effects and urgent',
            child: Material(
              color: AppColors.accent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: canSend ? _send : null,
                onLongPress:
                    canSend ||
                        widget.canBeUrgent &&
                            widget.enabled &&
                            _bytes > 0 &&
                            _bytes <= maxTextBytes
                    ? _sendOptions
                    : null,
                child: SizedBox.square(
                  dimension: AppSizes.minTapTarget + 4,
                  child: Icon(
                    AppIcons.send,
                    size: AppSizes.icon,
                    color: AppColors.textOnAccent,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
