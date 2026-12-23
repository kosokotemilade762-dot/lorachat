import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_search.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../conversation_labels.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/avatar.dart';
import '../widgets/person_avatar.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';
import '../widgets/mascot_view.dart';
import 'chat_options_sheet.dart';
import 'contact_screen.dart';
import 'folders_sheet.dart';
import 'new_message_sheet.dart';
import 'thread_screen.dart';

/// The inbox: search, folder tabs, pinned chats, then everything else
/// (DECISIONS #89).
class ChatsScreen extends StatefulWidget {
  const ChatsScreen({super.key, required this.onPairBoard});
  final VoidCallback onPairBoard;

  @override
  State<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends State<ChatsScreen> {
  final _search = TextEditingController();
  String _query = '';

  /// The folder tab that's open; null = All.
  String? _folderId;

  @override
  void initState() {
    super.initState();
    _search.addListener(() {
      if (_search.text != _query) setState(() => _query = _search.text);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _openFolder(String? id) {
    AppHaptics.selection();
    setState(() => _folderId = id);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final link = context.watch<NodeLink>();
    final all = store.activeConversations;
    final noBoard =
        link.board == null &&
        (link.state == LinkState.idle || link.state == LinkState.scanning);

    if (all.isEmpty && noBoard) {
      return Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.searching),
          title: "Let's find your radio",
          actionLabel: 'Pair board',
          onAction: widget.onPairBoard,
        ),
      );
    }
    if (all.isEmpty) {
      return Center(
        child: EmptyState(
          illustration: const MascotView(pose: MascotPose.waiting),
          title: "Nobody's said anything yet",
          actionLabel: 'New message',
          onAction: () => showNewMessageSheet(context),
        ),
      );
    }

    final searching = _query.trim().isNotEmpty;
    // The open folder may have been deleted meanwhile.
    final folder = store.folder(_folderId);
    return GlassScaffoldBody(
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Header(onNew: () => showNewMessageSheet(context)),
          _SearchField(controller: _search),
          if (!searching && store.folders.isNotEmpty)
            _FolderTabs(
              folders: store.folders,
              selected: folder?.id,
              onSelect: _openFolder,
            ),
        ],
      ),
      builder: (context, padding) => searching
          ? _SearchResults(query: _query, padding: padding)
          : _Inbox(folder: folder, padding: padding),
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
          tooltip: 'Folders',
          onPressed: () => showFoldersSheet(context),
          constraints: const BoxConstraints.tightFor(
            width: AppSizes.minTapTarget,
            height: AppSizes.minTapTarget,
          ),
          icon: Icon(
            AppIcons.folder,
            size: AppSizes.icon,
            color: AppColors.textPrimary,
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

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller});
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSizes.pagePadding,
      4,
      AppSizes.pagePadding,
      AppSizes.gap,
    ),
    child: TextField(
      controller: controller,
      textInputAction: TextInputAction.search,
      style: Theme.of(context).textTheme.bodyLarge,
      decoration: InputDecoration(
        hintText: 'Search messages, people, rooms',
        prefixIcon: Icon(
          AppIcons.search,
          size: AppSizes.iconDense,
          color: AppColors.textSecondary,
        ),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                onPressed: () {
                  controller.clear();
                  FocusScope.of(context).unfocus();
                },
                icon: Icon(
                  AppIcons.close,
                  size: AppSizes.iconDense,
                  color: AppColors.textSecondary,
                ),
              ),
      ),
    ),
  );
}

class _FolderTabs extends StatelessWidget {
  const _FolderTabs({
    required this.folders,
    required this.selected,
    required this.onSelect,
  });
  final List<ChatFolder> folders;
  final String? selected;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final now = context.read<NodeLink>().now();
    final text = Theme.of(context).textTheme;
    Widget tab(String label, String? id, int unread) {
      final on = id == selected;
      return Semantics(
        button: true,
        selected: on,
        child: Material(
          color: on ? AppColors.accentMuted : AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(AppSizes.radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => onSelect(id),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.gapLarge,
              ),
              child: Row(
                children: [
                  Text(
                    label,
                    style: text.labelLarge?.copyWith(
                      color: on ? AppColors.onAccentMuted : null,
                    ),
                  ),
                  if (unread > 0) ...[
                    const SizedBox(width: 6),
                    UnreadBadge(count: unread),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: AppSizes.minTapTarget + AppSizes.gap,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(
          AppSizes.pagePadding,
          0,
          AppSizes.pagePadding,
          AppSizes.gap,
        ),
        children: [
          tab('All', null, 0),
          for (final f in folders) ...[
            const SizedBox(width: AppSizes.gap),
            tab(f.name, f.id, unreadIn(store, f, now)),
          ],
        ],
      ),
    );
  }
}

class _Inbox extends StatelessWidget {
  const _Inbox({required this.folder, required this.padding});
  final EdgeInsets padding;
  final ChatFolder? folder;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final f = folder;
    bool shown(Conversation c) => f == null || f.chats.contains(c.id);
    final pinned = store.pinnedConversations.where(shown).toList();
    final rest = store.activeConversations
        .where((c) => !c.pinned && shown(c))
        .toList();
    if (f != null && pinned.isEmpty && rest.isEmpty) {
      return Center(
        child: EmptyState(
          compact: true,
          illustration: const MascotView(pose: MascotPose.waiting, size: 96),
          title:
              'Nothing in ${f.name} yet. Hold a chat, tap Folders, and tick '
              'this one.',
        ),
      );
    }
    return ListView.separated(
      padding:
          padding + const EdgeInsets.symmetric(horizontal: AppSizes.gap),
      itemCount: rest.length + 1,
      separatorBuilder: (_, _) => const SizedBox(height: 4),
      itemBuilder: (context, i) => i == 0
          ? (pinned.isEmpty
                ? const SizedBox.shrink()
                : _PinnedGrid(conversations: pinned))
          : _ConversationTile(conversation: rest[i - 1]),
    );
  }
}

/// Pinned chats as big round pictures, three to a row. Tap opens one, a
/// long-press picks it up to move it, and letting go in place opens its
/// options.
class _PinnedGrid extends StatelessWidget {
  const _PinnedGrid({required this.conversations});
  final List<Conversation> conversations;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth / 3;
      return Padding(
        padding: const EdgeInsets.only(top: AppSizes.gap),
        child: Wrap(
          children: [
            for (final c in conversations)
              SizedBox(
                width: width,
                child: _PinnedChat(key: ValueKey(c.id), conversation: c),
              ),
          ],
        ),
      );
    },
  );
}

class _PinnedChat extends StatefulWidget {
  const _PinnedChat({super.key, required this.conversation});
  final Conversation conversation;

  @override
  State<_PinnedChat> createState() => _PinnedChatState();
}

class _PinnedChatState extends State<_PinnedChat> {
  double _moved = 0;

  @override
  Widget build(BuildContext context) {
    final c = widget.conversation;
    final store = context.read<ChatStore>();
    final now = context.read<NodeLink>().now();
    final text = Theme.of(context).textTheme;
    final face = Stack(
      clipBehavior: Clip.none,
      children: [
        ConversationAvatar(conversation: c, size: AppSizes.avatarPinned),
        if (c.unread > 0)
          Positioned(
            right: -6,
            top: -2,
            child: UnreadBadge(count: c.unread, muted: c.isMuted(now)),
          ),
      ],
    );
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != c.id,
      onAcceptWithDetails: (d) {
        AppHaptics.selection();
        store.movePin(d.data, c.id);
      },
      builder: (context, incoming, _) => LongPressDraggable<String>(
        data: c.id,
        // AppHaptics below does it, and respects the haptics switch.
        hapticFeedbackOnStart: false,
        onDragStarted: () {
          _moved = 0;
          AppHaptics.longPress();
        },
        onDragUpdate: (d) => _moved += d.delta.distance,
        onDraggableCanceled: (_, _) {
          if (_moved < AppSizes.gapLarge && mounted) {
            showChatOptions(this.context, c.id);
          }
        },
        feedback: Material(type: MaterialType.transparency, child: face),
        childWhenDragging: Opacity(opacity: 0.3, child: _cell(face, text, c)),
        child: Semantics(
          button: true,
          label:
              '${c.title}, pinned'
              '${c.unread > 0 ? ', ${c.unread} unread' : ''}',
          excludeSemantics: true,
          onTap: _open,
          onLongPress: () => showChatOptions(context, c.id),
          child: InkWell(
            onTap: _open,
            borderRadius: BorderRadius.circular(AppSizes.radius),
            child: AppMotion.reduced(context)
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      color: incoming.isEmpty
                          ? AppColors.transparent
                          : AppColors.highlight,
                      borderRadius: BorderRadius.circular(AppSizes.radius),
                    ),
                    child: _cell(face, text, c),
                  )
                : AnimatedScale(
                    scale: incoming.isEmpty ? 1 : 1.08,
                    duration: AppMotion.fast,
                    child: _cell(face, text, c),
                  ),
          ),
        ),
      ),
    );
  }

  void _open() => Navigator.of(context).push(
    slideRoute<void>(ThreadScreen(conversationId: widget.conversation.id)),
  );

  Widget _cell(Widget face, TextTheme text, Conversation c) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSizes.gap, horizontal: 4),
    child: Column(
      children: [
        face,
        const SizedBox(height: 6),
        Text(
          c.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.labelLarge,
        ),
      ],
    ),
  );
}

/// What a chat's last message looks like in a list.
String previewOf(ChatStore store, Conversation c) {
  final last = store.lastVisible(c);
  if (last == null) return conversationSubtitle(c);
  if (last.outgoing) return 'You: ${last.preview}';
  return c.kind == ConversationKind.room
      ? '${last.senderName}: ${last.preview}'
      : last.preview;
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({required this.conversation});
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final store = context.watch<ChatStore>();
    final last = store.lastVisible(c); // null for a freshly joined, empty room
    final text = Theme.of(context).textTheme;
    final reduced = AppMotion.reduced(context);
    final muted = c.isMuted(context.read<NodeLink>().now());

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
          onLongPress: () {
            AppHaptics.longPress();
            showChatOptions(context, c.id);
          },
          minTileHeight: 72,
          contentPadding: const EdgeInsets.symmetric(horizontal: AppSizes.gap),
          leading: ConversationAvatar(conversation: c),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  c.title,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleMedium,
                ),
              ),
              if (muted) ...[
                const SizedBox(width: 6),
                Icon(
                  AppIcons.mute,
                  size: AppSizes.iconDense,
                  color: AppColors.textSecondary,
                  semanticLabel: 'Muted',
                ),
              ],
            ],
          ),
          subtitle: Text(
            previewOf(store, c),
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
              if (c.unread > 0) UnreadBadge(count: c.unread, muted: muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// People, rooms and messages that match, in separate groups.
class _SearchResults extends StatelessWidget {
  const _SearchResults({required this.query, required this.padding});
  final EdgeInsets padding;
  final String query;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final text = Theme.of(context).textTheme;
    final r = ChatSearch.run(store, query);
    if (r.isEmpty) {
      return Center(
        child: EmptyState(
          compact: true,
          illustration: const MascotView(pose: MascotPose.lost, size: 96),
          title: 'Nothing found for "${query.trim()}"',
        ),
      );
    }
    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(AppSizes.gap, 12, AppSizes.gap, 4),
      child: Text(
        s,
        style: text.labelLarge?.copyWith(color: AppColors.textSecondary),
      ),
    );
    final small = text.bodyMedium?.copyWith(color: AppColors.textSecondary);
    void go(Widget screen) {
      FocusScope.of(context).unfocus();
      Navigator.of(context).push(slideRoute<void>(screen));
    }

    final rows = <Widget>[
      if (r.people.isNotEmpty) heading('People'),
      for (final p in r.people)
        ListTile(
          minTileHeight: 60,
          leading: PersonAvatar(userId: p.userId, size: 40),
          title: Text(p.displayName, style: text.titleMedium),
          subtitle: p.alias == null
              ? null
              : Text('Goes by ${p.nickname}', style: small),
          onTap: () => go(ContactScreen(userId: p.userId)),
        ),
      if (r.rooms.isNotEmpty) heading('Rooms'),
      for (final c in r.rooms)
        ListTile(
          minTileHeight: 60,
          leading: ConversationAvatar(conversation: c, size: 40),
          title: Text(c.title, style: text.titleMedium),
          onTap: () => go(ThreadScreen(conversationId: c.id)),
        ),
      if (r.messages.isNotEmpty) heading('Messages'),
      for (final (c, m) in r.messages)
        ListTile(
          minTileHeight: 64,
          leading: ConversationAvatar(conversation: c, size: 40),
          title: Text(
            c.title,
            overflow: TextOverflow.ellipsis,
            style: text.titleMedium,
          ),
          subtitle: Text(
            '${m.outgoing ? 'You: ' : c.kind == ConversationKind.room ? '${m.senderName}: ' : ''}'
            '${ChatSearch.searchableText(m)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: small,
          ),
          trailing: Text(formatTime(m.at), style: text.labelMedium),
          onTap: () => go(
            ThreadScreen(conversationId: c.id, highlightMsgId: m.msgId),
          ),
        ),
    ];
    return ListView.builder(
      padding:
          padding + const EdgeInsets.symmetric(horizontal: AppSizes.gap),
      itemCount: rows.length,
      itemBuilder: (_, i) => rows[i],
    );
  }
}
