import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../link/node_link.dart';
import '../../net/internet_link.dart';
import '../../protocol/payloads.dart' show DisappearTimer;
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../conversation_labels.dart';
import '../routes.dart';
import '../widgets/avatar.dart';
import '../widgets/catch_up_bar.dart';
import '../widgets/composer.dart';
import 'chat_options_sheet.dart';
import 'poll_sheet.dart';
import 'send_options_sheet.dart';
import 'share_location_sheet.dart';
import 'room_invite_sheet.dart';
import 'thumbnail_sheet.dart';
import '../widgets/full_photo.dart';
import '../widgets/key_change_banner.dart';
import '../widgets/verified_badge.dart';
import 'contact_screen.dart';
import '../widgets/chat_backdrop.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';
import '../widgets/mascot_view.dart';
import '../widgets/message_actions.dart';
import '../widgets/message_bubble.dart';
import '../widgets/name_dialog.dart';
import '../widgets/phone_offer_card.dart';
import '../widgets/pin_bar.dart';
import '../widgets/poll_bubble.dart';
import '../widgets/status_bar.dart';

class ThreadScreen extends StatefulWidget {
  const ThreadScreen({
    super.key,
    required this.conversationId,
    this.highlightMsgId,
  });
  final String conversationId;

  /// Scroll to this message and highlight it for a moment (search, pins).
  final int? highlightMsgId;

  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  late final ChatStore _store = context.read<ChatStore>();

  /// The message the next send will quote (swipe or long-press → Reply).
  ChatMessage? _replyTo;

  /// Messages ticked for deleting (msg ids); null = not selecting.
  Set<int>? _selected;

  final _scroll = ScrollController();

  /// What you're typing. Kept here, because selecting messages hides the field.
  final _draft = TextEditingController();

  /// The chat on screen. A profile or another chat opened on top covers this
  /// one: new messages there are not read, and must not start to disappear.
  static _ThreadScreenState? _onScreen;
  bool _visible = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Flutter stops the tickers of a screen that's fully covered.
    _visible = TickerMode.valuesOf(context).enabled;
    if (_visible) {
      _onScreen = this;
      _store.openConversationId = widget.conversationId;
    } else {
      _leaveScreen();
    }
  }

  void _leaveScreen() {
    if (_onScreen != this) return;
    _onScreen = null;
    _store.openConversationId = null;
  }

  /// The message being scrolled to; its key finds it once it's built.
  int? _target;
  int? _highlighted;
  final _targetKey = GlobalKey();
  Timer? _highlightTimer;

  /// Scrolls to [msgId] and highlights it. The list builds lazily with rows of
  /// unknown height, so it steps towards older messages until the row exists.
  Future<void> _jumpTo(int msgId) async {
    final conv = _store.conversation(widget.conversationId);
    if (conv == null || !conv.messages.any((m) => m.msgId == msgId)) return;
    setState(() {
      _target = msgId;
      _highlighted = msgId;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    for (var step = 0; step <= conv.messages.length; step++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final row = _targetKey.currentContext;
      if (row != null && row.mounted) {
        await Scrollable.ensureVisible(
          row,
          alignment: 0.5,
          duration: AppMotion.fast,
        );
        break;
      }
      if (!_scroll.hasClients) continue;
      final p = _scroll.position;
      if (p.pixels >= p.maxScrollExtent) break;
      _scroll.jumpTo(
        (p.pixels + p.viewportDimension * 0.8).clamp(0.0, p.maxScrollExtent),
      );
      setState(() {}); // make sure another frame comes
    }
    _highlightTimer?.cancel();
    _highlightTimer = Timer(AppMotion.highlight, () {
      if (mounted) setState(() => _highlighted = null);
    });
  }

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
    _initialIds; // now, not when the first message arrives
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _store.markRead(widget.conversationId),
    );
    final id = widget.highlightMsgId;
    if (id != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpTo(id));
    }
  }

  @override
  void dispose() {
    _leaveScreen();
    _highlightTimer?.cancel();
    _draft.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final link = context.watch<NodeLink>();
    final conv = store.conversation(widget.conversationId);
    if (conv == null) return const SizedBox.shrink(); // just left this room
    final isRoom = conv.kind == ConversationKind.room;
    context.watch<InternetLink?>(); // comes and goes
    final service = context.read<ChatService>();
    final online = service.worksOnline(conv);
    // Whose phone brings messages to somebody without a board here.
    final through = conv.peerUserId == null
        ? null
        : service.through(conv.peerUserId!);
    if (conv.unread > 0 && store.foreground && _visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_visible) store.markRead(conv.id);
      });
    }
    final messages = store.visibleMessages(conv).reversed.toList();
    final selected = _selected;
    final peer = isRoom ? null : store.peer(conv.peerUserId!);

    final photo = store.backgroundPhoto(conv);
    final style = store.styleOf(conv);
    final bubble = style.bubble;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const StatusBar(),
            const PhoneOfferCard(),
            Expanded(
              child: GlassScaffoldBody(
                header: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (selected != null)
                      _selectionBar(context, conv, selected)
                    else
                      _topBar(context, conv, peer),
                    if (selected == null && conv.activePins.isNotEmpty)
                      PinBar(
                        pins: conv.activePins,
                        find: (id) => store.findMessage(conv.id, id),
                        onOpen: _jumpTo,
                        onUnpin: (id) => _pin(conv.id, id, false),
                      ),
                    if (selected == null &&
                        isRoom &&
                        conv.timer == DisappearTimer.off)
                      CatchUpBar(
                        service: context.read<ChatService>(),
                        room: conv.id,
                      ),
                    ?_keyBanner(context, store, peer),
                  ],
                ),
                // Only an SOS goes to everyone: nobody writes here.
                footer: selected != null || conv.id == ChatService.meshRoomId
                    ? null
                    : _composer(
                        context,
                        conv,
                        // While the board is gone, texts wait for it.
                        enabled:
                            link.state == LinkState.connected ||
                            link.boardGone ||
                            online,
                      ),
                builder: (context, padding) => ChatBackdrop(
                  style: style,
                  photo: photo,
                  child: messages.isEmpty
                      ? Center(
                          child: Padding(
                            padding: padding,
                            child: const EmptyState(
                              illustration: MascotView(
                                pose: MascotPose.waiting,
                              ),
                              title: "Nobody's said anything yet",
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: _scroll,
                          reverse: true,
                          padding:
                              padding +
                              const EdgeInsets.symmetric(
                                horizontal: AppSizes.pagePadding - 4,
                                vertical: AppSizes.gapLarge,
                              ),
                          itemCount: messages.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, i) =>
                              _message(context, conv, messages[i], bubble),
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Back, who you're talking to, invite and options.
  Widget _topBar(BuildContext context, Conversation conv, Peer? peer) {
    final text = Theme.of(context).textTheme;
    final isRoom = conv.kind == ConversationKind.room;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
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
          Expanded(
            child: Semantics(
              button: peer != null,
              hint: peer == null ? null : 'Opens their profile',
              child: InkWell(
                borderRadius: BorderRadius.circular(AppSizes.radius),
                onTap: peer == null ? null : () => _openProfile(peer.userId),
                child: Row(
                  children: [
                    ConversationAvatar(
                      conversation: conv,
                      size: AppSizes.avatarSmall,
                    ),
                    const SizedBox(width: AppSizes.gap),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          PersonName(
                            name: conv.name,
                            verified: peer?.verified ?? false,
                            style: text.titleLarge,
                          ),
                          Text(
                            conv.timer == DisappearTimer.off
                                ? through == null
                                      ? conversationSubtitle(conv)
                                      : 'Encrypted · through $through'
                                : 'Messages disappear after ${conv.timer.label}',
                            overflow: TextOverflow.ellipsis,
                            style: text.labelMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (isRoom && conv.id != ChatService.meshRoomId)
            IconButton(
              tooltip: 'Invite with a QR code',
              onPressed: () {
                final invite = context.read<ChatService>().inviteFor(conv.id);
                if (invite != null) {
                  showRoomInviteSheet(context, invite);
                }
              },
              constraints: const BoxConstraints.tightFor(
                width: AppSizes.minTapTarget,
                height: AppSizes.minTapTarget,
              ),
              icon: Icon(
                AppIcons.qrCode,
                size: AppSizes.icon,
                color: AppColors.textSecondary,
              ),
            ),
          IconButton(
            tooltip: 'Chat options',
            onPressed: () => _options(conv.id),
            constraints: const BoxConstraints.tightFor(
              width: AppSizes.minTapTarget,
              height: AppSizes.minTapTarget,
            ),
            icon: Icon(
              AppIcons.more,
              size: AppSizes.icon,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// Their key changed, or someone else announced a new key with their name.
  Widget? _keyBanner(BuildContext context, ChatStore store, Peer? peer) {
    if (peer == null) return null;
    if (store.hasKeyDoubt(peer.userId)) return keyDoubtBanner(context, peer);
    if (peer.keyChangedFrom != null) {
      return KeyChangeBanner(
        title: 'New key for "${peer.nickname}"',
        body: keyChangeExplanation(peer, store.peer(peer.keyChangedFrom!)),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.of(context)
                    .push(slideRoute<void>(ContactScreen(userId: peer.userId))),
            child: const Text('Verify'),
          ),
        ],
      );
    }
    final replacement = store.replacementFor(peer.userId);
    if (replacement == null) return null;
    return KeyChangeBanner(
      title: 'A new key uses this name',
      body:
          '"${replacement.nickname}" announced a different key. '
          'Messages here still go to the key you know.',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(
            context,
          ).push(slideRoute<void>(ContactScreen(userId: replacement.userId))),
          child: const Text('See new key'),
        ),
      ],
    );
  }

  Widget _composer(
    BuildContext context,
    Conversation conv, {
    required bool enabled,
  }) {
    final service = context.read<ChatService>();
    final isRoom = conv.kind == ConversationKind.room;
    return Composer(
      controller: _draft,
      enabled: enabled,
      disabledHint: context.read<NodeLink>().notReadyText,
      replyingTo: _replyTo,
      onCancelReply: () => setState(() => _replyTo = null),
      onLocation: () => showShareLocationSheet(context, conv.id),
      onAttach: isRoom ? null : () => showThumbnailSheet(context, conv.id),
      onPoll: isRoom
          ? () => showPollSheet(context, conv.id)
          : null,
      onSendOptions: (t) async {
        final how = await showSendOptions(context);
        if (how == null || !context.mounted) return false;
        unawaited(how.urgent ? AppHaptics.urgent() : AppHaptics.send());
        final quoted = _replyTo;
        final error = await service.sendText(
          conv.id,
          t,
          replyTo: quoted?.msgId,
          urgent: how.urgent,
          effect: how.effect,
        );
        if (!context.mounted) return error == null;
        if (error != null) {
          _toast(context, error);
        } else {
          if (how.urgent) _toast(context, 'Sent as urgent');
          _replied(quoted);
        }
        return error == null;
      },
      onSend: (t) async {
        final quoted = _replyTo;
        final error = await service.sendText(
          conv.id,
          t,
          replyTo: quoted?.msgId,
        );
        if (error != null && context.mounted) {
          _toast(context, error);
        } else if (mounted) {
          _replied(quoted);
        }
        return error == null;
      },
    );
  }

  /// One message or notice in the list.
  Widget _message(
    BuildContext context,
    Conversation conv,
    ChatMessage m,
    int? bubble,
  ) {
    if (m.notice) {
      return _row(
        m,
        NoticeRow(key: ValueKey(m.msgId), text: m.text),
        _selected,
      );
    }
    final service = context.read<ChatService>();
    final connected =
        context.read<NodeLink>().state == LinkState.connected ||
        service.worksOnline(conv);
    final isRoom = conv.kind == ConversationKind.room;
    final canAct =
        m.status != DeliveryStatus.failed && conv.id != ChatService.meshRoomId;
    final view = MessageBubble(
      key: ValueKey(m.msgId),
      message: m,
      status: m.status,
      showSender: isRoom,
      bubbleColor: bubble == null ? null : Color(bubble),
      animateIn: !m.outgoing && !_initialIds.contains(m.msgId),
      // Live shares and SOS keep sending by themselves.
      onRetry: m.location == null || m.location!.kind == LocationKind.pin
          ? () => service.retry(conv.id, m.msgId)
          : null,
      onEffectSeen: () => _store.setEffectSeen(conv.id, m),
      nameOf: (id) => _store.peer(id)?.displayName ?? 'Someone',
      onVote: connected ? (c) => _run(service.vote(conv.id, m.msgId, c)) : null,
      onClosePoll: connected
          ? () => _run(service.closePoll(conv.id, m.msgId))
          : null,
      onLoadImage: m.image == null ? null : () => _loadImage(conv.id, m.msgId),
      photo: m.image?.photo == null
          ? null
          : PhotoActions(
              near: service.isNear(conv.peerUserId!),
              read: () => _store.loadPhoto(conv.id, m),
              get: () => service.getPhoto(conv.id, m.msgId),
            ),
      hasQuote: m.replyTo != null,
      quoted: m.replyTo == null
          ? null
          : _store.findMessage(conv.id, m.replyTo!),
      myUserId: _store.me.userId,
      onSenderTap: isRoom && !m.outgoing
          ? () => _openProfile(m.senderUserId)
          : null,
      onReply: canAct ? () => setState(() => _replyTo = m) : null,
      onLongPress: _selected == null
          ? (rect) => _openActions(conv.id, m, rect)
          : null,
    );
    return _row(m, view, _selected);
  }

  Future<void> _loadImage(String convId, int msgId) async {
    AppHaptics.selection();
    final error = await context.read<ChatService>().loadImage(convId, msgId);
    if (error != null && mounted) _toast(context, error);
  }

  void _openProfile(int userId) {
    if (_store.peer(userId) == null) {
      _toast(context, 'Your board has not heard this person announce yet');
      return;
    }
    Navigator.of(context).push(slideRoute<void>(ContactScreen(userId: userId)));
  }

  /// Shows what went wrong, if anything.
  Future<void> _run(Future<String?> action) async {
    final error = await action;
    if (error != null && mounted) _toast(context, error);
  }

  Future<void> _pin(String convId, int msgId, bool on) {
    AppHaptics.selection();
    return _run(context.read<ChatService>().pinMessage(convId, msgId, on));
  }

  /// The reply went out; one you picked meanwhile stays.
  void _replied(ChatMessage? quoted) {
    if (_replyTo == quoted) setState(() => _replyTo = null);
  }

  static void _toast(BuildContext context, String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  /// Long-press: react, reply or copy.
  Future<void> _openActions(String convId, ChatMessage m, Rect rect) async {
    final service = context.read<ChatService>();
    final conv = _store.conversation(convId);
    final connected =
        context.read<NodeLink>().state == LinkState.connected ||
        conv != null && service.worksOnline(conv);
    final public = convId == ChatService.meshRoomId;
    final action = await showMessageActions(
      context,
      anchor: rect,
      outgoing: m.outgoing,
      current: m.reactions[_store.me.userId],
      canReact: !public && connected && m.status != DeliveryStatus.failed,
      canReply: !public && m.status != DeliveryStatus.failed,
      canCopy: !m.concealed,
      pinned: public || m.status == DeliveryStatus.failed
          ? null
          : _isPinned(convId, m.msgId),
    );
    if (!mounted) return;
    switch (action) {
      case ReactAction(:final reaction):
        final error = await service.react(convId, m.msgId, reaction);
        if (error != null && mounted) _toast(context, error);
      case ReplyAction():
        setState(() => _replyTo = m);
      case CopyAction():
        await Clipboard.setData(ClipboardData(text: m.text));
        if (mounted) _toast(context, 'Copied');
      case PinAction():
        await _pin(convId, m.msgId, !_isPinned(convId, m.msgId));
      case DeleteAction():
        await _delete(convId, [m]);
      case PickMoreAction():
        setState(() => _selected = {m.msgId});
      case null:
        break;
    }
  }

  bool _isPinned(String convId, int msgId) =>
      _store.conversation(convId)?.activePins.any((p) => p.msgId == msgId) ??
      false;

  Future<void> _options(String convId) async {
    final nav = Navigator.of(context);
    if (await showChatOptions(context, convId)) nav.maybePop();
  }

  /// Deletes from this phone only, after asking.
  Future<void> _delete(String convId, List<ChatMessage> messages) async {
    if (messages.isEmpty) return;
    final service = context.read<ChatService>();
    final one = messages.length == 1;
    if (one) {
      final why = service.cantDelete(messages.single);
      if (why != null) {
        _toast(context, why);
        return;
      }
    }
    final yes = await askYesNo(
      context,
      title: one
          ? 'Delete this message?'
          : 'Delete ${messages.length} messages?',
      body: 'Only from this phone. Others still have ${one ? 'it' : 'them'}.',
      yes: 'Delete',
      danger: true,
    );
    if (!yes || !mounted) return;
    AppHaptics.selection();
    final n = service.deleteForMe(convId, messages);
    setState(() {
      _selected = null;
      if (messages.contains(_replyTo)) _replyTo = null;
    });
    if (n < messages.length) {
      _toast(context, 'Kept ${messages.length - n} that are still active');
    }
  }

  void _toggleSelected(int msgId) {
    final s = _selected;
    if (s == null) return;
    AppHaptics.selection();
    setState(() => s.contains(msgId) ? s.remove(msgId) : s.add(msgId));
  }

  Widget _selectionBar(
    BuildContext context,
    Conversation conv,
    Set<int> selected,
  ) => Padding(
    padding: const EdgeInsets.all(4),
    child: Row(
      children: [
        IconButton(
          tooltip: 'Cancel',
          onPressed: () => setState(() => _selected = null),
          constraints: const BoxConstraints.tightFor(
            width: AppSizes.minTapTarget,
            height: AppSizes.minTapTarget,
          ),
          icon: Icon(
            AppIcons.close,
            size: AppSizes.icon,
            color: AppColors.textPrimary,
          ),
        ),
        Expanded(
          child: Text(
            '${selected.length} selected',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        IconButton(
          tooltip: 'Delete selected',
          onPressed: selected.isEmpty
              ? null
              : () => _delete(
                  conv.id,
                  conv.messages
                      .where((m) => selected.contains(m.msgId))
                      .toList(),
                ),
          constraints: const BoxConstraints.tightFor(
            width: AppSizes.minTapTarget,
            height: AppSizes.minTapTarget,
          ),
          icon: Icon(
            AppIcons.delete,
            size: AppSizes.icon,
            color: selected.isEmpty ? AppColors.outline : AppColors.error,
          ),
        ),
      ],
    ),
  );

  /// A bubble with its highlight and, while selecting, its tick.
  Widget _row(ChatMessage m, Widget bubble, Set<int>? selected) {
    final marked = AnimatedContainer(
      key: m.msgId == _target ? _targetKey : null,
      duration: AppMotion.adaptive(context),
      decoration: BoxDecoration(
        color: m.msgId == _highlighted
            ? AppColors.highlight
            : AppColors.transparent,
        borderRadius: BorderRadius.circular(AppSizes.radius),
      ),
      child: bubble,
    );
    if (selected == null) return marked;
    final on = selected.contains(m.msgId);
    return Semantics(
      button: true,
      selected: on,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _toggleSelected(m.msgId),
        child: Row(
          children: [
            SizedBox.square(
              dimension: AppSizes.minTapTarget,
              child: Icon(
                on ? AppIcons.selected : AppIcons.unselected,
                size: AppSizes.icon,
                color: on ? AppColors.accent : AppColors.textSecondary,
              ),
            ),
            Expanded(child: IgnorePointer(child: marked)),
          ],
        ),
      ),
    );
  }
}
