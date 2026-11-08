import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../conversation_labels.dart';
import '../format.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import 'new_message_sheet.dart';
import 'thread_screen.dart';

class ChatsScreen extends StatelessWidget {
  const ChatsScreen({super.key, required this.onPairBoard});
  final VoidCallback onPairBoard;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final link = context.watch<NodeLink>();
    final conversations = store.activeConversations;
    final noBoard =
        link.board == null &&
        (link.state == LinkState.idle || link.state == LinkState.scanning);

    if (conversations.isEmpty && noBoard) {
      return Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.searching),
          title: "Let's find your radio",
          actionLabel: 'Pair board',
          onAction: onPairBoard,
        ),
      );
    }
    if (conversations.isEmpty) {
      return Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.waiting),
          title: "Nobody's said anything yet",
          actionLabel: 'New message',
          onAction: () => showNewMessageSheet(context),
        ),
      );
    }

    return Column(
      children: [
        _Header(onNew: () => showNewMessageSheet(context)),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: AppSizes.gap),
            itemCount: conversations.length,
            separatorBuilder: (_, _) => const SizedBox(height: 4),
            itemBuilder: (context, i) =>
                _ConversationTile(conversation: conversations[i]),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onNew});
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSizes.pagePadding,
      12,
      AppSizes.gap,
      4,
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            'Chats',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
        ),
        IconButton(
          tooltip: 'New message',
          onPressed: onNew,
          iconSize: AppSizes.icon,
          constraints: const BoxConstraints.tightFor(
            width: AppSizes.minTapTarget,
            height: AppSizes.minTapTarget,
          ),
          icon: Icon(AppIcons.newMessage, color: AppColors.textPrimary),
        ),
      ],
    ),
  );
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({required this.conversation});
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final last = c.last; // null for a freshly joined, empty room
    final text = Theme.of(context).textTheme;
    final reduced = AppMotion.reduced(context);
    final preview = last == null
        ? conversationSubtitle(c)
        : last.outgoing
        ? 'You: ${last.text}'
        : (c.kind == ConversationKind.room
              ? '${last.senderName}: ${last.text}'
              : last.text);

    return OpenContainer(
      transitionType: reduced
          ? ContainerTransitionType.fade
          : ContainerTransitionType.fadeThrough,
      transitionDuration: reduced ? AppMotion.fast : AppMotion.slow,
      closedElevation: 0,
      openElevation: 0,
      closedColor: AppColors.background,
      openColor: AppColors.background,
      middleColor: AppColors.background,
      closedShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSizes.radius),
      ),
      openBuilder: (context, _) => ThreadScreen(conversationId: c.id),
      // Own Material so the row's ink ripple shows inside OpenContainer's ColoredBox.
      closedBuilder: (context, open) => Material(
        type: MaterialType.transparency,
        child: ListTile(
          onTap: open,
          minTileHeight: 72,
          contentPadding: const EdgeInsets.symmetric(horizontal: AppSizes.gap),
          leading: CircleAvatar(
            radius: 24,
            backgroundColor: AppColors.surfaceRaised,
            child: Icon(
              conversationIcon(c),
              size: AppSizes.icon,
              color: AppColors.accent,
            ),
          ),
          title: Text(c.title, style: text.titleMedium),
          subtitle: Text(
            preview,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                last == null ? '' : formatTime(last.at),
                style: text.labelMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
              if (c.unread > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${c.unread}',
                    style: text.labelMedium?.copyWith(
                      color: AppColors.textOnAccent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
