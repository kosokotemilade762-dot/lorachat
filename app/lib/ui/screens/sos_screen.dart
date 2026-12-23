import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../location/location_service.dart';
import '../../protocol/payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../routes.dart';
import '../widgets/composer.dart';
import '../widgets/location_marks.dart';
import '../widgets/screen_header.dart';
import 'thread_screen.dart';

/// Your SOS while it's on: what's been sent, an optional note, and
/// "I'm safe" to cancel it.
class SosScreen extends StatefulWidget {
  const SosScreen({super.key, this.groupId});

  /// The room of a private SOS; null = your SOS to everyone nearby.
  final String? groupId;

  @override
  State<SosScreen> createState() => _SosScreenState();
}

class _SosScreenState extends State<SosScreen> {
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _note.text =
        context.read<LocationService>().sosIn(widget.groupId)?.text ?? '';
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _safe() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Cancel your SOS?"),
        content: Text(
          widget.groupId == null
              ? "Your board tells everyone nearby that you're safe now."
              : "Your board tells the group that you're safe now.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(false),
            child: const Text('Keep it on'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text("I'm safe"),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    AppHaptics.selection();
    final loc = context.read<LocationService>();
    await loc.cancelSos(groupId: widget.groupId);
    // Not sent yet: stay, and say so.
    if (mounted && loc.safeProblem(widget.groupId) == null) {
      Navigator.of(context).maybePop();
    }
  }

  /// Who tapped "I see it" on a private SOS.
  Widget _seenBy(ChatStore store, int? bubbleId) {
    final seen = bubbleId == null
        ? const <int>{}
        : store.findMessage(widget.groupId!, bubbleId)?.location?.seenBy ??
              const <int>{};
    final names = [
      for (final u in seen) store.peer(u)?.displayName ?? 'Someone',
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        names.isEmpty ? AppIcons.timer : AppIcons.selected,
        size: AppSizes.icon,
        color: names.isEmpty ? AppColors.textSecondary : AppColors.success,
      ),
      title: Text(
        names.isEmpty
            ? 'Nobody has said they saw it yet'
            : 'Seen by ${names.join(', ')}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final loc = context.watch<LocationService>();
    final store = context.watch<ChatStore>();
    final group = widget.groupId;
    final s = loc.sosIn(group);
    final fix = loc.fix;
    final room = group == null ? null : store.conversation(group)?.title;

    if (s == null) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              const ScreenHeader(title: 'SOS'),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSizes.pagePadding),
                    child: Text(
                      !loc.safeWaiting(group)
                          ? "Your SOS is off and your board sent \"I'm safe\"."
                          : loc.safeProblem(group) == null
                          ? "Your SOS is off. Sending \"I'm safe\"…"
                          : "Your SOS is off, but nobody knows you're safe yet: "
                                '${loc.safeProblem(group)}. It keeps trying by '
                                'itself.',
                      textAlign: TextAlign.center,
                      style: text.titleMedium,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final status = s.lastError != null
        ? (s.sent == 0
              ? 'Nobody has been alerted yet: ${s.lastError}. It keeps trying '
                    'by itself.'
              : 'The last repeat was not sent: ${s.lastError}. It keeps trying '
                    'by itself.')
        : s.sent == 0
        ? 'Sending…'
        : 'Sent to ${room ?? 'everyone nearby'} ${s.sent}× · repeats every minute';
    final position = fix == null
        ? 'Waiting for GPS: sending without your position for now'
        : loc.usingDemoPosition
        ? 'With your demo position'
        : 'With your position (±${fix.accuracyM.round()} m)';

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'SOS'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                children: [
                  Center(
                    child: SosPulse(
                      child: Container(
                        width: AppSizes.sosButton,
                        height: AppSizes.sosButton,
                        decoration: const BoxDecoration(
                          color: AppColors.sos,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          AppIcons.sos,
                          size: AppSizes.icon * 1.6,
                          color: AppColors.onSos,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge + AppSizes.gap),
                  Text(
                    room == null ? 'Your SOS is on' : 'Your SOS to $room is on',
                    textAlign: TextAlign.center,
                    style: text.headlineSmall?.copyWith(color: AppColors.sosText),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Text(
                    status,
                    textAlign: TextAlign.center,
                    style: text.bodyLarge?.copyWith(
                      color: s.lastError != null
                          ? AppColors.warning
                          : AppColors.textPrimary,
                    ),
                  ),
                  Text(
                    position,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge + AppSizes.gap),
                  Text(
                    'What kind of help do you need?',
                    style: text.titleMedium,
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Wrap(
                    spacing: AppSizes.gap,
                    runSpacing: AppSizes.gap,
                    children: [
                      for (final t in SosType.values.skip(1))
                        ChoiceChip(
                          selected: s.type == t,
                          showCheckmark: false,
                          materialTapTargetSize: MaterialTapTargetSize.padded,
                          avatar: Icon(
                            AppIcons.sosType(t),
                            size: AppSizes.iconDense,
                            color: AppColors.sos,
                          ),
                          label: Text(t.label),
                          onSelected: (_) {
                            AppHaptics.selection();
                            loc.setSosType(
                              s.type == t ? SosType.none : t,
                              groupId: group,
                            );
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  TextField(
                    controller: _note,
                    maxLines: 2,
                    inputFormatters: [
                      Utf8LengthLimitingFormatter(
                        maxSosNoteBytes - SosType.maxTagBytes,
                      ),
                    ],
                    decoration: const InputDecoration(
                      labelText: "What's wrong? (optional)",
                      hintText: 'twisted ankle by gate C',
                    ),
                    onSubmitted: (v) =>
                        loc.setSosNote(v.trim(), groupId: group),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () {
                        AppHaptics.selection();
                        FocusScope.of(context).unfocus();
                        loc.setSosNote(_note.text.trim(), groupId: group);
                      },
                      child: ValueListenableBuilder(
                        valueListenable: _note,
                        builder: (_, v, _) => Text(
                          v.text.trim().isEmpty
                              ? 'Send without a note'
                              : 'Send note',
                        ),
                      ),
                    ),
                  ),
                  if (group != null) _seenBy(store, s.bubbleId),
                  const SizedBox(height: AppSizes.gap),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      slideRoute<void>(
                        ThreadScreen(
                          conversationId: group ?? ChatService.meshRoomId,
                        ),
                      ),
                    ),
                    icon: Icon(AppIcons.chats(), size: AppSizes.icon),
                    label: Text('See replies in ${room ?? '#mesh'}'),
                  ),
                ],
              ),
            ),
            // Always in reach, whatever the list is scrolled to.
            Padding(
              padding: const EdgeInsets.all(AppSizes.pagePadding),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.success,
                  foregroundColor: AppColors.textOnAccent,
                  minimumSize: const Size.fromHeight(
                    AppSizes.minTapTarget + 8,
                  ),
                ),
                onPressed: _safe,
                child: const Text("I'm safe: cancel SOS"),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
