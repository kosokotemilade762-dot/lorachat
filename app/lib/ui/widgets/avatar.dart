import 'package:flutter/material.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';
import '../conversation_labels.dart';

/// The round picture of a chat, used by every list and header.
class ConversationAvatar extends StatelessWidget {
  const ConversationAvatar({
    super.key,
    required this.conversation,
    this.size = AppSizes.avatar,
  });
  final Conversation conversation;
  final double size;

  @override
  Widget build(BuildContext context) => _IconAvatar(
    icon: conversationIcon(conversation),
    size: size,
  );
}

class _IconAvatar extends StatelessWidget {
  const _IconAvatar({required this.icon, required this.size});
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: AppColors.surfaceRaised,
    ),
    child: Icon(icon, size: size / 2, color: AppColors.accent),
  );
}

/// The unread count of a chat: accent, or grey when the chat is muted.
class UnreadBadge extends StatelessWidget {
  const UnreadBadge({super.key, required this.count, this.muted = false});
  final int count;
  final bool muted;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: muted ? AppColors.badgeMuted : AppColors.accent,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      count > 99 ? '99+' : '$count',
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: muted ? AppColors.textPrimary : AppColors.textOnAccent,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// How many unread messages a folder's chats hold (muted ones don't count).
int unreadIn(ChatStore store, ChatFolder f, DateTime now) => store
    .activeConversations
    .where((c) => f.chats.contains(c.id) && !c.isMuted(now))
    .fold(0, (n, c) => n + c.unread);

