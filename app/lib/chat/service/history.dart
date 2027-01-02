part of '../chat_service.dart';

/// Missed group messages (docs/design/missed-messages.md part C).
mixin _History on _ChatServiceCore {
  HistoryExchange? _exchange;

  /// Swaps missed group messages with phones linked over [phones].
  void syncHistory(PhoneMeshLink phones) {
    phones.history = _exchange = HistoryExchange(
      userId: store.me.userId,
      now: link.now,
      rooms: () => {
        if (!link.isDemo)
          for (final c in placeGroups) c.id: ?keys.room(c.title),
      },
      recent: (room) => store.recentOf(room, link.now()),
      send: phones.sendWhenIdle,
      onItem: _onMissed,
      nonce: _randomBytes,
      random: _rng,
    );
  }

  @override
  void _historyJoined(String room) => _exchange?.joined(room);
  @override
  void _disposeHistory() => _exchange?.dispose();

  /// Somebody passed on what was said while we were away. True if it was for
  /// one of [groups].
  Future<bool> _onMissed(HistItem i, int fromUser, Set<String> groups) async {
    final Frame f;
    final RoomMsgPayload p;
    try {
      f = Frame.decode(i.frame);
      if (f.type != FrameType.roomMsg) return false;
      p = RoomMsgPayload.decode(f.payload);
    } on FrameFormatException {
      return false;
    } on PayloadFormatException {
      return false;
    }
    for (final id in groups) {
      final conv = store.conversation(id);
      if (conv == null || conv.roomTag != p.roomTag) continue;
      final plain = await cipher.open(
        id,
        p.ciphertext,
        nonce: p.nonce,
        ad: f.associatedData(),
      );
      if (plain == null) continue;
      if (!identical(store.conversation(id), conv)) return false;
      try {
        _missed(conv, f, InnerPlaintext.decode(plain), i);
      } on PayloadFormatException {
        return false;
      }
      return true;
    }
    return false;
  }

  void _missed(Conversation conv, Frame f, InnerPlaintext inner, HistItem i) {
    final at = link.now().subtract(Duration(seconds: i.ageS));
    if (inner.sender == store.me.userId ||
        !_worthKeeping(conv, inner) ||
        store.recentOf(conv.id, link.now()).any((k) => k.msgId == f.msgId)) {
      return;
    }
    final hidden = store.isBlocked(inner.sender);
    final otherBoard = _fromOtherBoard(
      f,
      inner.sender,
      viaPhones: !i.fromBoard,
      bridged: false,
    );
    final ext = inner.ext;
    if (otherBoard && ext != null && ext is! PollBody) return;
    _keepRecent(conv, f, inner, at, fromBoard: i.fromBoard, passOn: !hidden);
    if (hidden) return;
    // Never a ROOM_ACK: its sender stopped waiting long ago.
    if (ext != null) {
      _onExt(conv, f, inner, null, at, otherBoard: otherBoard);
    } else if (!_haveRoom(conv, inner.sender, f.msgId)) {
      _addIncoming(conv, f, inner, null, at, otherBoard: otherBoard);
    }
  }

  /// A clock may be this far ahead of ours.
  static const _aheadBy = Duration(minutes: 5);

  /// Texts, polls and votes only. Never what disappears, and not what is
  /// only true for a moment: positions, SOS, pins, reactions, places.
  bool _worthKeeping(Conversation conv, InnerPlaintext inner) {
    if (conv.id == ChatService.meshRoomId ||
        conv.timer != DisappearTimer.off ||
        inner.timer != 0) {
      return false;
    }
    final sent = ChatService._sentAt(inner.sentAt);
    final now = link.now();
    if (sent == null ||
        sent.isBefore(now.subtract(historyFor)) ||
        sent.isAfter(now.add(_aheadBy))) {
      return false;
    }
    final ext = inner.ext;
    if (ext != null) {
      return ext is PollBody || ext is VoteBody || ext is PollCloseBody;
    }
    return inner.sos == null && inner.location == null && !inner.isReaction;
  }

  @override
  void _keepRecent(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    DateTime heardAt, {
    required bool fromBoard,
    bool passOn = true,
  }) {
    if (link.isDemo || !_worthKeeping(conv, inner)) return;
    final gone = store.isDeleted(conv.id, inner.sender, f.msgId);
    store.keepRecent(
      KeptFrame(
        room: conv.id,
        msgId: f.msgId,
        heardAt: heardAt,
        fromBoard: fromBoard,
        frame: passOn && !gone ? f.encode() : Uint8List(0),
      ),
      link.now(),
    );
  }

  @override
  void _keepOwn(_Route r, Conversation conv, BleSend s, Uint8List inner) {
    if (conv.kind != ConversationKind.room) return;
    _keepRecent(
      conv,
      Frame(
        type: s.type,
        ttl: s.ttl,
        src: r.nodeId,
        dst: s.dst,
        msgId: s.msgId,
        payload: s.payload,
      ),
      InnerPlaintext.decode(inner),
      link.now(),
      fromBoard: !r.phoneIds,
    );
  }
}
