import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../settings/app_settings.dart';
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
      builder: (_) =>
          _ChatOptions(conversationId: conversationId, page: context),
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
  final link = context.read<NodeLink>();
  final now = link.now();
  if (c.isMuted(now)) {
    AppHaptics.selection();
    store.setMuted(c.id, null);
    return;
  }
  final choice = await showGlassSheet<Duration>(
    context: context,
    builder: (sheet) {
      final text = Theme.of(sheet).textTheme;
      Widget option(String label, Duration mute) => ListTile(
        minTileHeight: 56,
        title: Text(label, style: text.bodyLarge),
        onTap: () => Navigator.of(sheet).pop(mute),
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
                'Mute ${c.name}. An SOS still gets through.',
                style: text.titleMedium,
              ),
            ),
            option('For 1 hour', muteHour),
            option('For 8 hours', muteHour * 8),
            option('Until I turn it back on', Duration.zero),
            const SizedBox(height: AppSizes.gap),
          ],
        ),
      );
    },
  );
  if (choice == null) return;
  AppHaptics.selection();
  // Counted from the tap, not from when the sheet opened.
  store.setMuted(
    c.id,
    choice == Duration.zero
        ? Conversation.mutedForever
        : link.now().add(choice),
  );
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

  void _togglePin(BuildContext context, Conversation c) {
    final store = context.read<ChatStore>();
    final nav = Navigator.of(context);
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
  }

  /// Clears a room, or deletes a chat, on this phone only.
  Future<void> _delete(BuildContext context, Conversation c) async {
    final service = context.read<ChatService>();
    final nav = Navigator.of(context);
    final isRoom = c.kind == ConversationKind.room;
    final messenger = ScaffoldMessenger.maybeOf(page);
    final yes = await askYesNo(
      context,
      title: isRoom ? 'Clear ${c.name}?' : 'Delete your chat with ${c.name}?',
      body: isRoom
          ? 'The messages go away on this phone only. Others still '
                'have them. You stay in the room.'
          : 'It goes away on this phone only. ${c.name} still '
                'has it.',
      yes: isRoom ? 'Clear' : 'Delete',
      danger: true,
    );
    if (!yes) return;
    AppHaptics.selection();
    final kept = service.deleteChat(c.id);
    nav.pop(!isRoom && kept == 0);
    if (kept > 0) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'Kept $kept that ${kept == 1 ? 'is' : 'are'} still '
            'active: an SOS or your live location',
          ),
        ),
      );
    }
  }

  Future<void> _leave(BuildContext context, Conversation c) async {
    final service = context.read<ChatService>();
    final store = context.read<ChatStore>();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(page);
    void say(String s) => messenger?.showSnackBar(SnackBar(content: Text(s)));
    final why = service.cantLeave(c.id);
    if (why != null) {
      nav.pop(false);
      say(why);
      return;
    }
    final yes = await askYesNo(
      context,
      title: 'Leave ${c.name}?',
      body:
          "This deletes the room's messages from this phone and "
          'forgets its key. You can join again with the password.',
      yes: 'Leave',
      no: 'Stay',
      danger: true,
    );
    if (!yes) return;
    try {
      await service.leaveRoom(c.id);
    } catch (_) {
      if (context.mounted) nav.pop(false);
      say("Couldn't leave ${c.name}. Try again.");
      return;
    }
    if (context.mounted) {
      nav.pop(store.conversation(c.id) == null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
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
              child: Text(c.name, style: text.titleLarge),
            ),
            item(
              c.pinned ? AppIcons.unpin : AppIcons.pin,
              c.pinned ? 'Unpin from the top' : 'Pin to the top',
              () => _togglePin(context, c),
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
            if (canLeave && context.read<AppSettings>().canUseInternet)
              SwitchListTile(
                secondary: Icon(
                  AppIcons.broadcast,
                  size: AppSizes.icon,
                  color: AppColors.textSecondary,
                ),
                title: Text('Radio only', style: text.bodyLarge),
                subtitle: Text(
                  'Your phone keeps this group off the internet. Others in it '
                  'may still pass messages on.',
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                value: c.radioOnly,
                onChanged: (v) {
                  store.setRadioOnly(c.id, v);
                  AppHaptics.selection();
                },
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
                (p) => Navigator.of(
                  p,
                ).push(slideRoute<void>(ChatStyleScreen(conversationId: c.id))),
              ),
              detail: c.style == null ? null : 'This chat has its own',
            ),
            item(
              AppIcons.delete,
              isRoom ? 'Clear messages' : 'Delete chat',
              () => _delete(context, c),
              danger: true,
            ),
            if (canLeave)
              item(
                AppIcons.leave,
                'Leave room',
                () => _leave(context, c),
                danger: true,
              ),
            const SizedBox(height: AppSizes.gap),
          ],
        ),
      ),
    );
  }
}

/// The shortest mute.
const muteHour = Conversation.muteStep;
