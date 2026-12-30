part of '../chat_store.dart';

/// Marks on the map, kept with their group (PROTOCOL.md §3.6.5).
mixin _StoredPlaces on _ChatStoreCore {
  /// What the map shows, newest first. Not the ones from people you blocked.
  List<GroupPlace> get places => _placesWhere((p) => p.here);

  /// Removed lately: anyone in the group can put them back.
  List<GroupPlace> get removedPlaces => _placesWhere((p) => !p.here);

  List<GroupPlace> _placesWhere(bool Function(Place p) test) => [
    for (final c in _conversations.values)
      for (final p in c.places.values)
        if (test(p) && !isBlocked(p.by)) GroupPlace(c.id, c.title, p),
  ]..sort((a, b) => newestPlaceFirst(a.place, b.place));

  GroupPlace? place(String conversationId, int id) {
    final c = _conversations[conversationId];
    final p = c?.places[id];
    return p == null ? null : GroupPlace(c!.id, c.title, p);
  }

  /// Keeps [p] if it's newer than what we have. False: nothing changed.
  bool applyPlace(String conversationId, Place p) {
    final c = _conversations[conversationId];
    if (c == null) return false;
    final old = c.places[p.id];
    if (old != null && !p.beats(old)) return false;
    c.places[p.id] = p;
    _keepNewest(c, (x) => x.here, maxPlaces);
    _keepNewest(c, (x) => !x.here, maxRemovedPlaces);
    if (old == null && !c.places.containsKey(p.id)) return false;
    _saveConversation(c);
    return c.places.containsKey(p.id);
  }

  void announceMeetUp(String conversationId, ChatMessage line) => _events.add(
    ChatEvent(ChatEventKind.meetUp, conversationId, message: line),
  );

  void _keepNewest(Conversation c, bool Function(Place p) test, int most) {
    final all = c.places.values.where(test).toList();
    if (all.length <= most) return;
    all.sort(newestPlaceFirst);
    for (final p in all.skip(most)) {
      c.places.remove(p.id);
    }
  }
}
