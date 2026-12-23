import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../protocol/payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/composer.dart' show Utf8LengthLimitingFormatter;
import '../widgets/glass.dart';

/// Writes a poll for a group chat: a question and 2 to 4 choices.
Future<void> showPollSheet(BuildContext context, String conversationId) =>
    showGlassSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PollSheet(conversationId: conversationId),
    );

class _PollSheet extends StatefulWidget {
  const _PollSheet({required this.conversationId});
  final String conversationId;

  @override
  State<_PollSheet> createState() => _PollSheetState();
}

class _PollSheetState extends State<_PollSheet> {
  final _question = TextEditingController();
  final _choices = [TextEditingController(), TextEditingController()];
  String? _error;
  bool _sending = false;

  @override
  void dispose() {
    _question.dispose();
    for (final c in _choices) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _filled => [
    for (final c in _choices)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  bool get _ready =>
      _question.text.trim().isNotEmpty && _filled.length >= minPollChoices;

  Future<void> _send() async {
    if (_filled.toSet().length != _filled.length) {
      setState(() => _error = 'Two choices are the same');
      return;
    }
    setState(() => _sending = true);
    AppHaptics.send();
    final error = await context.read<ChatService>().sendPoll(
      widget.conversationId,
      _question.text.trim(),
      _filled,
    );
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _error = error;
        _sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: AppSizes.pagePadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('New poll', style: text.titleLarge),
              const SizedBox(height: AppSizes.gap),
              TextField(
                controller: _question,
                autofocus: true,
                inputFormatters: [
                  Utf8LengthLimitingFormatter(maxPollQuestionBytes),
                ],
                decoration: const InputDecoration(
                  labelText: 'Question',
                  hintText: 'Where do we meet after?',
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
              for (var i = 0; i < _choices.length; i++) ...[
                const SizedBox(height: AppSizes.gap),
                TextField(
                  controller: _choices[i],
                  inputFormatters: [
                    Utf8LengthLimitingFormatter(maxPollChoiceBytes),
                  ],
                  decoration: InputDecoration(labelText: 'Choice ${i + 1}'),
                  onChanged: (_) => setState(() => _error = null),
                ),
              ],
              if (_choices.length < maxPollChoices)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () =>
                        setState(() => _choices.add(TextEditingController())),
                    icon: Icon(AppIcons.newMessage, size: AppSizes.iconDense),
                    label: const Text('Add a choice'),
                  ),
                ),
              const SizedBox(height: AppSizes.gap),
              Text(
                _error ??
                    'Everyone sees who voted for what. One poll per 5 minutes.',
                style: text.bodyMedium?.copyWith(
                  color: _error == null
                      ? AppColors.textSecondary
                      : AppColors.error,
                ),
              ),
              const SizedBox(height: AppSizes.gap),
              FilledButton(
                onPressed: _ready && !_sending ? _send : null,
                child: const Text('Send poll'),
              ),
              const SizedBox(height: AppSizes.gapLarge),
            ],
          ),
        ),
      ),
    );
  }
}
