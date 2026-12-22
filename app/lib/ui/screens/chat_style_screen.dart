import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../media/thumbnail_encoder_native.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../../theme/chat_look.dart';
import '../widgets/chat_backdrop.dart';
import '../widgets/message_bubble.dart';
import '../widgets/screen_header.dart';

/// Background and bubble color, with a live preview (DECISIONS #90). For one
/// chat, or for every chat when [conversationId] is null. Nothing is sent.
class ChatStyleScreen extends StatefulWidget {
  const ChatStyleScreen({super.key, this.conversationId});
  final String? conversationId;

  @override
  State<ChatStyleScreen> createState() => _ChatStyleScreenState();
}

class _ChatStyleScreenState extends State<ChatStyleScreen> {
  late final ChatStore _store = context.read<ChatStore>();
  late ChatStyle _style;
  Uint8List? _photo;
  bool _loading = false;

  /// Longest side and quality of a saved background: sharp on a phone, and
  /// a few hundred KB.
  static const _photoSide = 1280;
  static const _photoQuality = 72;

  Conversation? get _chat => widget.conversationId == null
      ? null
      : _store.conversation(widget.conversationId!);

  @override
  void initState() {
    super.initState();
    final c = _chat;
    _style = c == null ? _store.mainStyle : _store.styleOf(c);
    _photo = c == null
        ? _store.blob(ChatStore.backgroundKey(null))
        : _store.backgroundPhoto(c);
  }

  void _change(ChatStyle s) {
    AppHaptics.selection();
    setState(() => _style = s);
  }

  Future<void> _pick() async {
    final encoder = platformThumbnailEncoder();
    if (encoder == null) {
      _toast('Choosing a photo works in the phone app');
      return;
    }
    setState(() => _loading = true);
    try {
      final source = await pickPhoto();
      if (source == null) return;
      final small = await encoder.encodeWebp(
        source,
        maxSide: _photoSide,
        quality: _photoQuality,
      );
      if (!mounted) return;
      if (small == null) {
        _toast("Couldn't use that photo");
        return;
      }
      _photo = small;
      _change(_style.copyWith(photo: true, background: () => null));
    } on PlatformException {
      if (mounted) _toast("Couldn't open that photo");
    } on MissingPluginException {
      if (mounted) _toast("This device can't pick photos");
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  void _save() {
    AppHaptics.selection();
    _store.setStyle(widget.conversationId, _style, photo: _photo);
    Navigator.of(context).pop();
  }

  void _reset() {
    AppHaptics.selection();
    _store.setStyle(widget.conversationId, null);
    Navigator.of(context).pop();
  }

  static ChatMessage _sample(int id, String text, {required bool outgoing}) =>
      ChatMessage(
        msgId: id,
        text: text,
        outgoing: outgoing,
        at: DateTime(2026, 7, 4, 21, 40 + id),
        senderUserId: id,
        senderName: outgoing ? 'You' : 'Ada',
        status: DeliveryStatus.delivered,
      );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final chat = _chat;
    final bubble = _style.bubble;
    final color = bubble == null ? null : Color(bubble);

    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(0, AppSizes.gapLarge, 0, AppSizes.gap),
      child: Text(
        s,
        style: text.labelLarge?.copyWith(color: AppColors.textSecondary),
      ),
    );
    Widget swatch({
      required String name,
      required bool selected,
      required VoidCallback onTap,
      Gradient? gradient,
      Color? fill,
      Widget? child,
    }) => Semantics(
      button: true,
      selected: selected,
      label: name,
      excludeSemantics: true,
      child: InkResponse(
        onTap: onTap,
        radius: AppSizes.minTapTarget / 2 + 4,
        child: Container(
          width: AppSizes.minTapTarget + 8,
          height: AppSizes.minTapTarget + 8,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: fill,
            gradient: gradient,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? AppColors.accent : AppColors.outline,
              width: selected ? 4 : 1,
            ),
          ),
          child: child,
        ),
      ),
    );

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            ScreenHeader(
              title: 'Chat style',
              subtitle: chat == null ? 'For every chat' : 'Only ${chat.title}',
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSizes.radius),
                    child: SizedBox(
                      height: 220,
                      child: ChatBackdrop(
                        style: _style,
                        photo: _style.photo ? _photo : null,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(AppSizes.gapLarge),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              MessageBubble(
                                message: _sample(
                                  1,
                                  'Where are you?',
                                  outgoing: false,
                                ),
                                status: DeliveryStatus.delivered,
                              ),
                              const SizedBox(height: AppSizes.gap),
                              MessageBubble(
                                message: _sample(
                                  2,
                                  'Left of the stage',
                                  outgoing: true,
                                ),
                                status: DeliveryStatus.delivered,
                                bubbleColor: color,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  heading('Background'),
                  Wrap(
                    spacing: AppSizes.gap,
                    runSpacing: AppSizes.gap,
                    children: [
                      swatch(
                        name: 'Plain',
                        selected: !_style.photo && _style.background == null,
                        fill: AppColors.background,
                        onTap: () => _change(
                          _style.copyWith(photo: false, background: () => null),
                        ),
                      ),
                      for (final b in ChatBackground.all)
                        swatch(
                          name: b.name,
                          selected: !_style.photo && _style.background == b.id,
                          gradient: b.gradient,
                          onTap: () => _change(
                            _style.copyWith(
                              photo: false,
                              background: () => b.id,
                            ),
                          ),
                        ),
                      swatch(
                        name: 'Your photo',
                        selected: _style.photo,
                        fill: AppColors.surfaceRaised,
                        onTap: _loading ? () {} : _pick,
                        child: _loading
                            ? const SizedBox.square(
                                dimension: AppSizes.iconDense,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(AppIcons.image, size: AppSizes.icon),
                      ),
                    ],
                  ),
                  if (_style.photo) ...[
                    heading('Dim the photo'),
                    Slider(
                      value: _style.dim,
                      max: 0.9,
                      label: '${(_style.dim * 100).round()}%',
                      onChanged: (v) =>
                          setState(() => _style = _style.copyWith(dim: v)),
                    ),
                  ],
                  heading('Your bubbles'),
                  Wrap(
                    spacing: AppSizes.gap,
                    runSpacing: AppSizes.gap,
                    children: [
                      swatch(
                        name: 'Standard',
                        selected: bubble == null,
                        fill: AppColors.bubbleOutgoing,
                        onTap: () =>
                            _change(_style.copyWith(bubble: () => null)),
                      ),
                      for (final (name, c) in chatBubbleColors)
                        swatch(
                          name: name,
                          selected: bubble == c.toARGB32(),
                          fill: c,
                          onTap: () => _change(
                            _style.copyWith(bubble: () => c.toARGB32()),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSizes.gapLarge * 1.5),
                  FilledButton(onPressed: _save, child: const Text('Save')),
                  TextButton(
                    onPressed: _reset,
                    child: Text(
                      chat == null ? 'Reset' : 'Use the main style again',
                    ),
                  ),
                  Text(
                    'Only you see this. Nothing is sent.',
                    textAlign: TextAlign.center,
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
