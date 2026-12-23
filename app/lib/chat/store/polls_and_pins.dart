part of '../chat_store.dart';

/// Polls, pinned messages, effects and disappearing messages.
mixin _PollsAndPins on _ChatStoreCore {
  /// The effect played, or a hidden message was tapped open.
  void setEffectSeen(String conversationId, ChatMessage m) {
    if (m.effectSeen) return;
    m.effectSeen = true;
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
  }

  /// True while any message here has a disappearing timer.
  bool get hasTimedMessages => _conversations.values.any(
    (c) => c.messages.any((m) => m.timer != DisappearTimer.off),
  );

  /// Messages whose time is up, by conversation.
  Map<String, List<ChatMessage>> expiredMessages(DateTime now) => {
    for (final c in _conversations.values)
      if (c.messages.where((m) => _expired(m, now)).toList() case final gone
          when gone.isNotEmpty)
        c.id: gone,
  };

  static bool _expired(ChatMessage m, DateTime now) {
    final e = m.expiresAt;
    return e != null && !e.isAfter(now);
  }

  void notifyExpired(String conversationId) =>
      _events.add(ChatEvent(ChatEventKind.expired, conversationId));

  /// The chat's disappearing setting. False if a newer change is known.
  bool setTimer(String conversationId, DisappearTimer t, int sentAt) {
    final c = _conversations[conversationId];
    if (c == null || sentAt < c.timerSetAt) return false;
    if (sentAt == c.timerSetAt && t == c.timer) return false; // a repeat
    final changed = t != c.timer;
    c
      ..timer = t
      ..timerSetAt = sentAt;
    _saveConversation(c);
    return changed;
  }

  void setPin(String conversationId, MessagePin p) {
    final c = _conversations[conversationId];
    if (c == null) return;
    final old = c.pins[p.msgId];
    if (old != null && (p.at < old.at || (p.at == old.at && p.on == old.on))) {
      return;
    }
    c.pins[p.msgId] = p;
    // Unpinned ones are only kept to outvote late "pin" frames.
    if (c.pins.length > 40) {
      final oldest = c.pins.values.where((x) => !x.on).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      if (oldest.isNotEmpty) c.pins.remove(oldest.first.msgId);
    }
    _saveConversation(c);
  }

  /// Counts a vote. False when the poll isn't on this phone (yet).
  bool addVote(
    String conversationId,
    int pollId,
    int userId,
    int choice,
    int sentAt,
  ) {
    final m = findMessage(conversationId, pollId);
    final p = m?.poll;
    if (m == null || p == null) return false;
    if (p.closed || choice >= p.choices.length) return true;
    final old = p.votes[userId];
    if (old != null &&
        (sentAt < old.$2 || (sentAt == old.$2 && choice == old.$1))) {
      return true;
    }
    p.votes[userId] = (choice, sentAt);
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
    return true;
  }

  /// Only the poll's sender can close it. False when it isn't here (yet).
  bool closePoll(String conversationId, int pollId, int by, List<int> counts) {
    final m = findMessage(conversationId, pollId);
    final p = m?.poll;
    if (m == null || p == null) return false;
    if (p.closed || m.senderUserId != by) return true;
    p.finalCounts = counts.take(p.choices.length).toList();
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
    return true;
  }
}
