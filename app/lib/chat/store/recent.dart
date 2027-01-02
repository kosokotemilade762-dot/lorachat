part of '../chat_store.dart';

/// Sealed group messages of the last 6 hours, for members who missed them.
/// Deleting a message or leaving the group ([_ChatStoreCore]) deletes them.
mixin _RecentFrames on _ChatStoreCore {
  /// What there is of [room], oldest first, also what isn't passed on.
  List<KeptFrame> recentOf(String room, DateTime now) =>
      (_recent[room]?.values.where((k) => !k.isOld(now)).toList() ?? [])
        ..sort((a, b) => a.heardAt.compareTo(b.heardAt));

  /// Keeps the first copy of a message.
  void keepRecent(KeptFrame k, DateTime now) {
    if (k.isOld(now) || !_conversations.containsKey(k.room)) return;
    forgetOldRecent(now);
    final room = _recent[k.room] ??= {};
    if (room.containsKey(k.msgId)) return;
    _persist(() => repo.saveRecent(k));
    _addRecent(k); // may push out the oldest
  }

  void forgetOldRecent(DateTime now) {
    var gone = false;
    for (final room in _recent.values) {
      room.removeWhere((_, k) {
        final old = k.isOld(now);
        gone = gone || old;
        return old;
      });
    }
    if (gone) _persist(() => repo.forgetRecentBefore(now.subtract(historyFor)));
  }
}
