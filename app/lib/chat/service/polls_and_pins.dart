part of '../chat_service.dart';

/// Extended messages: polls, pinned messages and disappearing messages.
mixin _PollsAndPins on _ChatServiceCore {
  /// Sends an EXTENDED body to a chat. In rooms it goes out twice, 20 s
  /// apart (once without [repeat]); in DMs it's ACKed and retried. Null: it's
  /// on its way. A board that doesn't take it only counts as an error with
  /// [sayIfRefused]. [onLost]: the board took it, but it didn't go out.
  @override
  Future<String?> _sendExt(
    String conversationId,
    ExtBody ext, {
    int? sentAt,
    int? msgId,
    bool sos = false,
    bool repeat = true,
    bool sayIfRefused = false,
    void Function()? onLost,
  }) async {
    final (conv, peer, ready, error) = _ready(conversationId, sos: sos);
    // The timer's own change may go online, or it could never be turned off.
    final route =
        ready ??
        (ext is TimerBody && conv != null ? _netRoute(conv, timed: true) : null);
    if (route == null) return error;
    final inner = InnerPlaintext.extended(
      sender: store.me.userId,
      sentAt: sentAt ?? _nowS(),
      ext: ext,
    );
    if (route.net && !_mayGo(conv!, inner)) return ChatService.needsRadio;
    final refused = await _queue(
      msgId ?? randomId(),
      conv!,
      peer,
      route,
      inner.encode(),
      repeat: repeat,
      onResult: onLost == null
          ? null
          : (step, {phones}) {
              if (step == SendStep.failed) onLost();
            },
    );
    // Online there is no second try by itself.
    return sayIfRefused || route.net ? refused : null;
  }

  /// Asks [userId], who shares live in [conversationId], for more frequent
  /// positions for a while.
  Future<String?> askToFind(String conversationId, int userId) =>
      _sendExt(conversationId, FindReqBody(userId));

  /// For ProfileService: an EXTENDED body straight to one person.
  /// [onDelivered] runs once their phone confirmed it.
  @override
  Future<String?> sendExtTo(
    Peer peer,
    ExtBody ext, {
    void Function()? onDelivered,
  }) async {
    final id = randomId();
    if (onDelivered != null) _onDelivered[id] = onDelivered;
    final error = await _sendExt(store.ensureDirect(peer).id, ext, msgId: id);
    if (error != null) _onDelivered.remove(id);
    return error;
  }

  /// Sets the chat's disappearing timer for everyone in it.
  Future<String?> setTimer(String conversationId, DisappearTimer t) async {
    final at = _nowS();
    final id = randomId();
    final error = await _sendExt(
      conversationId,
      TimerBody(t.index),
      sentAt: at,
      msgId: id,
    );
    if (error != null) return error;
    if (store.setTimer(conversationId, t, at, now: _nowS())) {
      _timerNotice(conversationId, t, store.me.userId, 'You', id, link.now());
    }
    return null;
  }

  void _timerNotice(
    String conversationId,
    DisappearTimer t,
    int userId,
    String who,
    int msgId,
    DateTime at,
  ) => store.addNotice(
    conversationId,
    ChatMessage(
      msgId: msgId,
      text: t == DisappearTimer.off
          ? '$who turned off disappearing messages'
          : '$who set messages to disappear ${t.label} after they\'re read',
      outgoing: userId == store.me.userId,
      at: at,
      senderUserId: userId,
      senderName: who,
      status: DeliveryStatus.delivered,
      notice: true,
    ),
  );

  /// Pins or unpins a message for everyone in the chat.
  Future<String?> pinMessage(String conversationId, int msgId, bool on) async {
    final c = store.conversation(conversationId);
    if (c == null || store.findMessage(conversationId, msgId) == null) {
      return 'Message not found';
    }
    if (on && c.activePins.length >= Conversation.maxPins) {
      return 'A chat can have ${Conversation.maxPins} pins. Unpin one first.';
    }
    final at = _nowS();
    final error = await _sendExt(
      conversationId,
      PinBody(ref: msgId, on: on),
      sentAt: at,
    );
    if (error != null) return error;
    store.setPin(
      conversationId,
      MessagePin(msgId: msgId, at: at, on: on, by: store.me.userId),
      now: _nowS(),
    );
    return null;
  }

  DateTime? _lastPollAt;

  @override
  Future<String?> sendPoll(
    String conversationId,
    String question,
    List<String> choices, {
    bool again = false,
  }) async {
    final c = store.conversation(conversationId);
    if (c?.kind != ConversationKind.room ||
        conversationId == ChatService.meshRoomId) {
      return 'Polls work in group chats';
    }
    final now = link.now();
    final last = _lastPollAt;
    if (!again &&
        last != null &&
        now.difference(last) < ChatService.pollEvery) {
      final wait = ChatService.pollEvery - now.difference(last);
      return 'You can send another poll in ${wait.inMinutes + 1} min';
    }
    final Uint8List inner;
    try {
      inner = InnerPlaintext.extended(
        sender: store.me.userId,
        sentAt: _nowS(),
        ext: PollBody(question: question, choices: choices),
      ).encode();
    } on PayloadFormatException {
      return 'Fill in the question and at least two choices';
    }
    final (conv, _, route, error) = _ready(conversationId);
    if (error != null) return error;
    if (route!.phoneIds && inner.length > ChatService.maxRoomInner) {
      return 'Too long for Bluetooth mode: shorten the question or choices';
    }
    _lastPollAt = now;
    final msgId = randomId();
    store.addMessage(
      conversationId,
      ChatMessage(
        msgId: msgId,
        text: '${PollState.previewPrefix} $question',
        outgoing: true,
        at: now,
        senderUserId: store.me.userId,
        senderName: store.me.nickname,
        poll: PollState(question: question, choices: choices),
        timer: conv!.timer,
        readAt: now,
      ),
    );
    if (conv.timer != DisappearTimer.off) _watchExpiry();
    await _queue(msgId, conv, null, route, inner, repeat: true);
    return null;
  }

  Future<String?> vote(String conversationId, int pollId, int choice) async {
    final p = store.findMessage(conversationId, pollId)?.poll;
    if (p == null) return 'Poll not found';
    if (p.closed) return 'This poll is closed';
    final at = _nowS();
    final error = await _sendExt(
      conversationId,
      VoteBody(poll: pollId, choice: choice),
      sentAt: at,
    );
    if (error != null) return error;
    store.addVote(
      conversationId,
      pollId,
      store.me.userId,
      choice,
      at,
      now: _nowS(),
    );
    return null;
  }

  Future<String?> closePoll(String conversationId, int pollId) async {
    final m = store.findMessage(conversationId, pollId);
    final p = m?.poll;
    if (m == null || p == null || !m.outgoing) return 'Poll not found';
    final counts = p.counts;
    final error = await _sendExt(
      conversationId,
      PollCloseBody(poll: pollId, counts: counts),
    );
    if (error != null) return error;
    store.closePoll(conversationId, pollId, store.me.userId, counts);
    return null;
  }

  /// Votes and closes heard before their poll, by "conversation|poll".
  final Map<String, List<(int, int, ExtBody)>> _early = {};

  void _keepEarly(String conv, int poll, int sender, int sentAt, ExtBody e) {
    final list = _early.putIfAbsent('$conv|$poll', () => []);
    if (list.length < 64) list.add((sender, sentAt, e));
    if (_early.length > 32) _early.remove(_early.keys.first);
  }

  /// An EXTENDED body someone sent to [conv] (already decrypted, and not from
  /// a blocked person unless it's an SOS).
  @override
  void _onExt(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at, {
    bool otherBoard = false,
    String? missedFrom,
  }) {
    final ext = inner.ext!;
    final isRoom = conv.kind == ConversationKind.room;
    if (ext is FindReqBody) {
      // An old one is from someone who found them, or gave up.
      if (ext.toUser == store.me.userId &&
          !(ChatService._sentAt(inner.sentAt)?.isBefore(
                link.now().subtract(ChatMessage.delayedAfter),
              ) ??
              true)) {
        onFindRequest?.call(conv.id, inner.sender);
      }
      return;
    }
    final peer = store.peer(inner.sender);
    switch (ext) {
      case FindReqBody():
        break; // above
      case PinBody():
        store.setPin(
          conv.id,
          MessagePin(
            msgId: ext.ref,
            at: inner.sentAt,
            on: ext.on,
            by: inner.sender,
          ),
          now: _nowS(),
        );
      case TimerBody():
        final t = DisappearTimer.of(ext.timer);
        if (store.setTimer(conv.id, t, inner.sentAt, now: _nowS())) {
          _timerNotice(
            conv.id,
            t,
            inner.sender,
            peer?.displayName ?? 'Someone',
            f.msgId,
            at,
          );
        }
      case PollBody() when isRoom:
        final already =
            store.isDeleted(conv.id, inner.sender, f.msgId) ||
            conv.messages.any(
              (m) => m.msgId == f.msgId && m.senderUserId == inner.sender,
            );
        if (already) return;
        final base = _incoming(f, inner, rssi, at);
        store.addMessage(
          conv.id,
          ChatMessage(
            msgId: f.msgId,
            text: '${PollState.previewPrefix} ${ext.question}',
            outgoing: false,
            at: at,
            senderUserId: inner.sender,
            senderName: base.senderName,
            status: DeliveryStatus.delivered,
            rssi: rssi,
            sentAt: base.sentAt,
            poll: PollState(question: ext.question, choices: ext.choices),
            timer: conv.timer,
            otherBoard: otherBoard,
            missedFrom: missedFrom,
          ),
        );
        if (conv.timer != DisappearTimer.off) _watchExpiry();
        final early = _early.remove('${conv.id}|${f.msgId}');
        for (final (who, votedAt, e)
            in early ?? const <(int, int, ExtBody)>[]) {
          _onPollUpdate(conv.id, who, votedAt, e);
        }
      case VoteBody() || PollCloseBody() when isRoom:
        _onPollUpdate(conv.id, inner.sender, inner.sentAt, ext);
      case PlaceBody() when isRoom:
        _onPlace(conv, f, inner, ext, at);
      case PlacesReqBody() when isRoom:
        _onPlacesReq(conv, ext, inner.sentAt);
      case HistReqBody() when isRoom:
        _onHistReq(conv, ext, inner.sender, inner.sentAt);
      case HistMsgBody() when isRoom:
        _onHistMsg(conv, ext, inner.sender);
      case SosSeenBody() when isRoom:
        if (ext.toUser == store.me.userId) {
          store.addSosSeen(conv.id, ext.sosId, inner.sender);
        }
      case PhotoInfoBody() when !isRoom:
        _onPhotoInfo(conv, ext, inner.sender);
      case ProfileReqBody() when !isRoom && peer != null:
        onProfileRequest?.call(peer, ext);
      case ProfileBody() when !isRoom && peer != null:
        onProfile?.call(peer, ext);
      default:
        break; // right body, wrong kind of chat
    }
  }

  void _onPollUpdate(String conv, int sender, int sentAt, ExtBody e) {
    final (poll, known) = switch (e) {
      VoteBody() => (
        e.poll,
        store.addVote(
          conv,
          e.poll,
          sender,
          e.choice,
          sentAt,
          now: _nowS(),
        ),
      ),
      PollCloseBody() => (
        e.poll,
        store.closePoll(conv, e.poll, sender, e.counts),
      ),
      _ => (0, true),
    };
    if (!known) _keepEarly(conv, poll, sender, sentAt, e);
  }

  static const _expiryEvery = Duration(seconds: 5);

  /// Runs only while some message has a timer.
  @override
  void _watchExpiry() {
    _expiryTimer ??= Timer.periodic(_expiryEvery, (_) => removeExpired());
    removeExpired();
  }

  /// Deletes messages whose time is up (also right after a restart).
  void removeExpired() {
    store.expiredMessages(link.now()).forEach((conv, gone) {
      deleteForMe(conv, gone);
      store.notifyExpired(conv);
    });
    if (!store.hasTimedMessages) {
      _expiryTimer?.cancel();
      _expiryTimer = null;
    }
  }
}
