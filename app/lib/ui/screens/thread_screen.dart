import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../conversation_labels.dart';
import '../routes.dart';
import '../widgets/composer.dart';
import '../widgets/key_change_banner.dart';
import '../widgets/verified_badge.dart';
import 'contact_screen.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/message_bubble.dart';
import '../widgets/status_bar.dart';

class ThreadScreen extends StatefulWidget {
  const ThreadScreen({super.key, required this.conversationId});
  final String conversationId;

  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  late final ChatStore _store = context.read<ChatStore>();

  /// Messages present when the screen opened don't animate in; new ones do.
  late final Set<int> _initialIds =
      _store
          .conversation(widget.conversationId)
          ?.messages
          .map((m) => m.msgId)
          .toSet() ??
      {};

  @override
  void initState() {
    super.initState();
    _store.openConversationId = widget.conversationId;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _store.markRead(widget.conversationId),
    );
  }

  @override
  void dispose() {
    if (_store.openConversationId == widget.conversationId) {
      _store.openConversationId = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final link = context.watch<NodeLink>();
    final service = context.read<ChatService>();
    final conv = store.conversation(widget.conversationId);
    if (conv == null) return const SizedBox.shrink(); // just left this room
    final text = Theme.of(context).textTheme;
    final isRoom = conv.kind == ConversationKind.room;
    if (conv.unread > 0) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => store.markRead(conv.id),
      );
    }
    final messages = conv.messages.reversed.toList();
    final peer = isRoom ? null : store.peer(conv.peerUserId!);
    final replacement = peer == null ? null : store.replacementFor(peer.userId);

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const StatusBar(),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, AppSizes.pagePadding, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                    constraints: const BoxConstraints.tightFor(
                      width: AppSizes.minTapTarget,
                      height: AppSizes.minTapTarget,
                    ),
                    icon: Icon(
                      AppIcons.back,
                      size: AppSizes.icon,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  Icon(
                    conversationIcon(conv),
                    size: AppSizes.icon,
                    color: AppColors.accent,
                  ),
                  const SizedBox(width: AppSizes.gap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        PersonName(
                          name: conv.title,
                          verified: peer?.verified ?? false,
                          style: text.titleLarge,
                        ),
                        Text(
                          conversationSubtitle(conv),
                          overflow: TextOverflow.ellipsis,
                          style: text.labelMedium?.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isRoom && conv.id != ChatService.meshRoomId)
                    IconButton(
                      tooltip: 'Leave room',
                      onPressed: () =>
                          _confirmLeave(context, conv.id, conv.title),
                      constraints: const BoxConstraints.tightFor(
                        width: AppSizes.minTapTarget,
                        height: AppSizes.minTapTarget,
                      ),
                      icon: Icon(
                        AppIcons.leave,
                        size: AppSizes.icon,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  if (peer != null)
                    IconButton(
                      tooltip: 'Contact details',
                      onPressed: () => Navigator.of(context).push(
                        slideRoute<void>(ContactScreen(userId: peer.userId)),
                      ),
                      constraints: const BoxConstraints.tightFor(
                        width: AppSizes.minTapTarget,
                        height: AppSizes.minTapTarget,
                      ),
                      icon: Icon(
                        AppIcons.fingerprint,
                        size: AppSizes.icon,
                        color: AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            const Divider(),
            if (peer?.keyChangedFrom != null)
              KeyChangeBanner(
                title: 'New key for "${peer!.nickname}"',
                body: keyChangeExplanation(
                  peer,
                  store.peer(peer.keyChangedFrom!),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      slideRoute<void>(ContactScreen(userId: peer.userId)),
                    ),
                    child: const Text('Verify'),
                  ),
                ],
              )
            else if (replacement != null)
              KeyChangeBanner(
                title: 'A new key uses this name',
                body:
                    '"${replacement.nickname}" announced a different key. '
                    'Messages here still go to the key you know.',
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      slideRoute<void>(
                        ContactScreen(userId: replacement.userId),
                      ),
                    ),
                    child: const Text('See new key'),
                  ),
                ],
              ),
            Expanded(
              child: messages.isEmpty
                  ? const Center(
                      child: EmptyState(
                        illustration: MascotView(pose: MascotPose.waiting),
                        title: "Nobody's said anything yet",
                      ),
                    )
                  : ListView.separated(
                      reverse: true,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSizes.pagePadding - 4,
                        vertical: AppSizes.gapLarge,
                      ),
                      itemCount: messages.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final m = messages[i];
                        return MessageBubble(
                          key: ValueKey(m.msgId),
                          message: m,
                          status: m.status,
                          showSender: isRoom,
                          animateIn:
                              !m.outgoing && !_initialIds.contains(m.msgId),
                          onRetry: () => service.retry(conv.id, m.msgId),
                        );
                      },
                    ),
            ),
            Composer(
              enabled: link.state == LinkState.connected,
              onSend: (t) async {
                final error = await service.sendText(conv.id, t);
                if (error != null && context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(error)));
                }
                return error == null;
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmLeave(
    BuildContext context,
    String id,
    String name,
  ) async {
    final service = context.read<ChatService>();
    final nav = Navigator.of(context);
    final leave = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppColors.surfaceRaised,
        title: Text('Leave $name?'),
        content: const Text(
          'This deletes the room\'s messages from this phone and forgets its key. '
          'You can join again with the password.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(d).pop(false),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.of(d).pop(true),
            child: const Text(
              'Leave',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
    if (leave != true) return;
    nav.pop();
    await service.leaveRoom(id);
  }
}
