import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../protocol/payloads.dart' show DisappearTimer;
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/name_dialog.dart';
import 'chat_style_screen.dart';
import 'folders_sheet.dart';
import 'group_sos_sheet.dart';
import 'my_profile_screen.dart' show pickRoomAvatar;
import 'send_options_sheet.dart';

/// Everything you can do with one chat (DECISIONS #89): opened with a
/// long-press in the inbox, or the "Chat options" button in the chat.
/// Returns true when the chat was deleted (so an open thread closes).
Future<bool> showChatOptions(
  BuildContext context,
  String conversationId,
) async =>
    await showGlassSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ChatOptions(
        conversationId: conversationId,
        page: context,
      ),
    ) ??
    false;

/// "Muted", "Muted until 21:40", or null.
String? muteLabel(Conversation c, DateTime now) {
  if (!c.isMuted(now)) return null;
  final until = c.mutedUntil!;
  return until.year >= Conversation.mutedForever.year - 1
      ? 'Muted'
      : 'Muted until ${formatTime(until.toLocal())}';
}

/// Asks how long to mute [c] for (or unmutes it at once).
Future<void> toggleMute(BuildContext context, Conversation c) async {
  final store = context.read<ChatStore>();
  final now = context.read<NodeLink>().now();
  if (c.isMuted(now)) {
    AppHaptics.selection();
    store.setMuted(c.id, null);
    return;
  }
  final choice = await showGlassSheet<DateTime>(
    context: context,
    builder: (sheet) {
      final text = Theme.of(sheet).textTheme;
      Widget option(String label, DateTime until) => ListTile(
        minTileHeight: 56,
        title: Text(label, style: text.bodyLarge),
        onTap: () => Navigator.of(sheet).pop(until),
      );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pagePadding,
              ),
              child: Text(
                'Mute ${c.title}. An SOS still gets through.',
                style: text.titleMedium,
              ),
            ),
            option('For 1 hour', now.add(muteHour)),
            option('For 8 hours', now.add(muteHour * 8)),
            option('Until I turn it back on', Conversation.mutedForever),
            const SizedBox(height: AppSizes.gap),
          ],
        ),
      );
    },
  );
  if (choice == null) return;
  AppHaptics.selection();
  store.setMuted(c.id, choice);
}

Future<void> _pickTimer(BuildContext context, Conversation c) async {
  final service = context.read<ChatService>();
  final messenger = ScaffoldMessenger.maybeOf(context);
  final t = await showTimerSheet(context, c.timer);
  if (t == null || t == c.timer) return;
  AppHaptics.selection();
  final error = await service.setTimer(c.id, t);
  if (error != null) messenger?.showSnackBar(SnackBar(content: Text(error)));
}

class _ChatOptions extends StatelessWidget {
  const _ChatOptions({required this.conversationId, required this.page});
  final String conversationId;

  /// The screen under the sheet: follow-up sheets open on it.
  final BuildContext page;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final service = context.read<ChatService>();
    final now = context.read<NodeLink>().now();
    final text = Theme.of(context).textTheme;
    final c = store.conversation(conversationId);
    if (c == null) return const SizedBox.shrink();
    final nav = Navigator.of(context);
    final isRoom = c.kind == ConversationKind.room;
    final canLeave = isRoom && c.id != ChatService.meshRoomId;

    /// Closes this sheet, then runs [next] on the screen below.
    void then(void Function(BuildContext page) next) {
      nav.pop();
      if (page.mounted) next(page);
    }

    Widget item(
      IconData icon,
      String label,
      VoidCallback onTap, {
      String? detail,
      bool danger = false,
    }) => ListTile(
      minTileHeight: 56,
      leading: Icon(
        icon,
        size: AppSizes.icon,
        color: danger ? AppColors.error : AppColors.textSecondary,
      ),
      title: Text(
        label,
        style: text.bodyLarge?.copyWith(color: danger ? AppColors.error : null),
      ),
      subtitle: detail == null
          ? null
          : Text(
              detail,
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
      onTap: onTap,
    );

    final inFolders = store.folders
        .where((f) => f.chats.contains(c.id))
        .map((f) => f.name)
        .join(', ');
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pagePadding,
                0,
                AppSizes.pagePadding,
                AppSizes.gap,
              ),
              child: Text(c.title, style: text.titleLarge),
            ),
            item(
              c.pinned ? AppIcons.unpin : AppIcons.pin,
              c.pinned ? 'Unpin from the top' : 'Pin to the top',
              () {
                AppHaptics.selection();
                final ok = store.setPinned(c.id, !c.pinned);
                final messenger = ScaffoldMessenger.maybeOf(page);
                nav.pop();
                if (!ok) {
                  messenger?.showSnackBar(
                    const SnackBar(
                      content: Text(
                        'You can pin ${ChatStore.maxPinnedChats} chats. '
                        'Unpin one first.',
                      ),
                    ),
                  );
                }
              },
            ),
            item(
              c.isMuted(now) ? AppIcons.notification : AppIcons.mute,
              c.isMuted(now) ? 'Unmute' : 'Mute',
              () => then((p) => toggleMute(p, c)),
              detail: muteLabel(c, now),
            ),
            item(
              AppIcons.folder,
              'Folders',
              () => then((p) => showFoldersSheet(p, conversationId: c.id)),
              detail: inFolders.isEmpty ? null : inFolders,
            ),
            if (canLeave)
              item(
                AppIcons.sos,
                'SOS to this group',
                () => then((p) => startGroupSos(p, c)),
                detail: 'Only its members get it',
              ),
            if (c.id != ChatService.meshRoomId)
              item(
                AppIcons.disappearing,
                'Disappearing messages',
                () => then((p) => _pickTimer(p, c)),
                detail: c.timer == DisappearTimer.off
                    ? 'Off'
                    : '${c.timer.label} after reading',
              ),
            if (isRoom)
              item(
                AppIcons.face,
                'Group picture',
                () => then((p) => pickRoomAvatar(p, c)),
                detail: 'Only on your phone',
              ),
            item(
              AppIcons.chatStyle,
              'Chat style',
              () => then(
                (p) => Navigator.of(p).push(
                  slideRoute<void>(ChatStyleScreen(conversationId: c.id)),
                ),
              ),
              detail: c.style == null ? null : 'This chat has its own',
            ),
            item(
              AppIcons.delete,
              isRoom ? 'Clear messages' : 'Delete chat',
              () async {
                final yes = await askYesNo(
                  context,
                  title: isRoom
                      ? 'Clear ${c.title}?'
                      : 'Delete your chat with ${c.title}?',
                  body: isRoom
                      ? 'The messages go away on this phone only. Others still '
                            'have them. You stay in the room.'
                      : 'It goes away on this phone only. ${c.title} still '
                            'has it.',
                  yes: isRoom ? 'Clear' : 'Delete',
                  danger: true,
                );
                if (!yes) return;
                AppHaptics.selection();
                nav.pop(!isRoom);
                service.deleteChat(c.id);
              },
              danger: true,
            ),
            if (canLeave)
              item(AppIcons.leave, 'Leave room', () async {
                final yes = await askYesNo(
                  context,
                  title: 'Leave ${c.title}?',
                  body:
                      "This deletes the room's messages from this phone and "
                      'forgets its key. You can join again with the password.',
                  yes: 'Leave',
                  no: 'Stay',
                  danger: true,
                );
                if (!yes) return;
                nav.pop(true);
                await service.leaveRoom(c.id);
              }, danger: true),
            const SizedBox(height: AppSizes.gap),
          ],
        ),
      ),
    );
  }
}

/// The shortest mute.
const muteHour = Conversation.muteStep;
