part of '../chat_service.dart';

/// Missed group messages (docs/design/missed-messages.md part C).
mixin _History on _ChatServiceCore {
  HistoryExchange? _exchange;

  /// Nothing older than 6 hours stays on the phone, also in a quiet group.
  Timer? _sweep;

  /// Swaps missed group messages, and photos, with phones linked over
  /// [phones].
  void syncHistory(PhoneMeshLink phones) {
    _syncPhotos(phones);
    _sweep?.cancel();
    _sweep = Timer.periodic(
      const Duration(minutes: 30),
      (_) => store.forgetOldRecent(link.now()),
    );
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
  void _disposeHistory() {
    _exchange?.dispose();
    _sweep?.cancel();
    for (final (_, _, t) in _missedCount.values) {
      t.cancel();
    }
  }

  /// Somebody passed on what was said while we were away, in one of
  /// [groups]. Null if it isn't new, or not for passing on.
  Future<KeptFrame?> _onMissed(HistItem i, int fromUser, Set<String> groups) async {
    final Frame f;
    final RoomMsgPayload p;
    try {
      f = Frame.decode(i.frame);
      if (f.type != FrameType.roomMsg) return null;
      p = RoomMsgPayload.decode(f.payload);
    } on FrameFormatException {
      return null;
    } on PayloadFormatException {
      return null;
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
      if (!identical(store.conversation(id), conv)) return null;
      try {
        return _missed(conv, f, InnerPlaintext.decode(plain), i, fromUser);
      } on PayloadFormatException {
        return null;
      }
    }
    return null;
  }

  /// A sync is over when nothing came for this long.
  static const _syncQuiet = Duration(seconds: 5);

  /// Room -> how many came in during this sync.
  final Map<String, (Conversation, int, Timer)> _missedCount = {};

  @override
  void _countMissed(Conversation conv, {Duration quiet = _syncQuiet}) {
    final (of, n, timer) = _missedCount[conv.id] ?? (conv, 0, null);
    timer?.cancel();
    _missedCount[conv.id] = (
      conv,
      // Another group of that name took its place: start over.
      identical(of, conv) ? n + 1 : 1,
      Timer(quiet, () {
        final (_, count, _) = _missedCount.remove(conv.id)!;
        if (conv.unread == 0) return; // read meanwhile
        if (!identical(store.conversation(conv.id), conv)) return;
        // Some may have been read before the rest came.
        store.notifyMissed(conv.id, min(count, conv.unread));
      }),
    );
  }

  KeptFrame? _missed(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    HistItem i,
    int fromUser,
  ) {
    final at = link.now().subtract(Duration(seconds: i.ageS));
    if (inner.sender == store.me.userId ||
        !_worthKeeping(conv, inner) ||
        store.recentOf(conv.id, link.now()).any((k) => k.msgId == f.msgId)) {
      return null;
    }
    final hidden = store.isBlocked(inner.sender);
    final otherBoard = _fromOtherBoard(
      f,
      inner.sender,
      viaPhones: !i.fromBoard,
      bridged: false,
    );
    final ext = inner.ext;
    if (otherBoard && ext != null && ext is! PollBody) return null;
    _keepRecent(conv, f, inner, at, fromBoard: i.fromBoard, passOn: !hidden);
    if (hidden) return null;
    // Never a ROOM_ACK: its sender stopped waiting long ago.
    final from = store.peer(fromUser)?.displayName ?? 'someone';
    final before = conv.messages.length;
    if (ext != null) {
      _onExt(
        conv,
        f,
        inner,
        null,
        at,
        otherBoard: otherBoard,
        missedFrom: from,
      );
    } else if (!_haveRoom(conv, inner.sender, f.msgId)) {
      _addIncoming(
        conv,
        f,
        inner,
        null,
        at,
        otherBoard: otherBoard,
        missedFrom: from,
      );
    } else {
      _replaceCopy(conv, f, inner, null, at, otherBoard, from);
    }
    if (conv.messages.length > before) _countMissed(conv); // not a vote
    return store
        .recentOf(conv.id, link.now())
        .where((k) => k.msgId == f.msgId && k.canPassOn)
        .firstOrNull;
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
