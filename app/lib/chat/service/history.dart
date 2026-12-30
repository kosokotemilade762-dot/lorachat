part of '../chat_service.dart';

/// Missed group messages (docs/design/missed-messages.md part C).
mixin _History on _ChatServiceCore {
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
