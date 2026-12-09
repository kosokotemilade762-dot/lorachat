import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../feedback/feedback_service.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/screen_header.dart';
import 'settings_screen.dart' show appVersion;

/// Settings → Help → Send feedback (DECISIONS #76).
class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  final _text = TextEditingController();
  final _contact = TextEditingController();
  FeedbackKind? _kind;
  bool _sending = false;

  static String _platform() => kIsWeb ? 'web' : defaultTargetPlatform.name;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    _contact.dispose();
    super.dispose();
  }

  bool get _ready => _kind != null && _text.text.trim().isNotEmpty && !_sending;

  String get _hint => switch (_kind) {
    FeedbackKind.like => 'What do you like about LoRaChat?',
    FeedbackKind.dislike => 'What bugs you or feels hard to use?',
    FeedbackKind.idea => 'What would you like added?',
    FeedbackKind.bug => 'What happened, and what did you expect?',
    null => 'Pick one above, then tell us about it',
  };

  Future<void> _send(String firmware) async {
    final feedback = context.read<FeedbackService>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => _sending = true);
    AppHaptics.send();
    final sent = await feedback.submit(
      kind: _kind!,
      text: _text.text,
      contact: _contact.text,
      app: appVersion,
      firmware: firmware,
      platform: _platform(),
    );
    if (!mounted) return;
    if (sent) AppHaptics.delivered();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          sent
              ? 'Thanks! Your feedback was sent.'
              : 'Thanks! Saved on your phone. It sends next time you have internet.',
        ),
      ),
    );
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final feedback = context.watch<FeedbackService>();
    final firmware = context.watch<NodeLink>().nodeInfo?.fwVersion ?? '';
    final kinds = [
      (FeedbackKind.like, 'I like', AppIcons.like),
      (FeedbackKind.dislike, 'I don\'t like', AppIcons.dislike),
      (FeedbackKind.idea, 'I want', AppIcons.idea),
      (FeedbackKind.bug, 'Something broke', AppIcons.bug),
    ];
    final sentWith = [
      'app $appVersion',
      if (firmware.isNotEmpty) 'firmware $firmware',
      _platform(),
    ].join(' · ');

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'Send feedback'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                children: [
                  Text(
                    'Tell the maker of LoRaChat what works, what doesn\'t and '
                    'what you\'d like next.',
                    style: text.bodyLarge?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  Wrap(
                    spacing: AppSizes.gap,
                    runSpacing: AppSizes.gap,
                    children: [
                      for (final (kind, label, icon) in kinds)
                        ChoiceChip(
                          avatar: Icon(
                            icon(active: _kind == kind),
                            size: AppSizes.iconDense,
                          ),
                          label: Text(label),
                          selected: _kind == kind,
                          showCheckmark: false,
                          materialTapTargetSize: MaterialTapTargetSize.padded,
                          onSelected: (_) {
                            AppHaptics.selection();
                            setState(() => _kind = kind);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  TextField(
                    controller: _text,
                    minLines: 4,
                    maxLines: 8,
                    maxLength: FeedbackService.maxText,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(hintText: _hint),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  TextField(
                    controller: _contact,
                    maxLength: FeedbackService.maxContact,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email or Instagram (optional)',
                      helperText: 'Only if you\'d like a reply',
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  Container(
                    padding: const EdgeInsets.all(AppSizes.gapLarge),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceRaised,
                      borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(AppIcons.info, size: AppSizes.icon),
                        const SizedBox(width: AppSizes.gapLarge),
                        Expanded(
                          child: Text(
                            'Sent with your note: $sentWith.\n'
                            'Never sent: your nickname, location, messages '
                            'or keys. It needs internet, so at a show it '
                            'waits on your phone and sends later.',
                            style: text.bodyMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (feedback.pendingCount > 0) ...[
                    const SizedBox(height: AppSizes.gapLarge),
                    Text(
                      feedback.pendingCount == 1
                          ? '1 note is waiting for internet.'
                          : '${feedback.pendingCount} notes are waiting for internet.',
                      style: text.bodyMedium?.copyWith(
                        color: AppColors.warning,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSizes.pagePadding),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _ready ? () => _send(firmware) : null,
                  icon: Icon(AppIcons.send, size: AppSizes.icon),
                  label: Text(_sending ? 'Sending…' : 'Send'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
